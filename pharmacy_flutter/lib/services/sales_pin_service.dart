import 'package:drift/drift.dart';

import '../core/errors/exceptions.dart';
import '../core/utils/password_hasher.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import '../data/database/database.dart';
import 'authorization_service.dart';

/// Sales-PIN administration and verification (Feature D).
///
/// A sales PIN is a per-user 4-digit credential, completely separate
/// from the login password. Only its bcrypt hash is stored
/// (`users.sales_pin_hash`, Schema V5); the plaintext PIN never
/// touches the database, the audit log, or any log output.
///
/// Verification identifies the AUTHORIZING user: the caller presents
/// only a pharmacy id and a PIN, and the service returns the active
/// user whose hash matches. SaleService.createSale and
/// PrescriptionService.dispensePrescription derive their `soldById`
/// from that user, so a sale is always attributed to the person who
/// entered the PIN — never to whoever happens to be signed in.
///
/// Brute-force guard: because a 4-digit space is small, consecutive
/// failures are counted per pharmacy (`pharmacies.pin_failed_attempts`)
/// and [maxFailedAttempts] failures lock verification for
/// [lockoutDuration] (`pharmacies.pin_locked_until`). While locked,
/// verification is rejected BEFORE any hash is checked, so even the
/// correct PIN cannot be used. Every counter read/write happens
/// inside a single database transaction, so concurrent attempts are
/// serialized by the database and cannot slip past the limit.
class SalesPinService {
  final AppDatabase _db;
  final IAuthDao _authDao;
  final IAuditDao _auditDao;
  final PasswordHasher _hasher;
  final AuthorizationService _authz;
  final DateTime Function() _clock;

  SalesPinService(
    this._db,
    this._authDao,
    this._auditDao, [
    this._hasher = const BcryptPasswordHasher(),
    DateTime Function()? clock,
  ]) : _authz = AuthorizationService(_authDao),
       _clock = clock ?? DateTime.now;

  /// Consecutive failures that trigger a pharmacy-wide lockout.
  static const int maxFailedAttempts = 5;

  /// How long verification stays locked once the limit is reached.
  static const Duration lockoutDuration = Duration(minutes: 15);

  static final RegExp _pinFormat = RegExp(r'^\d{4}$');

  // ---------------------------------------------------------------------
  // Administration
  // ---------------------------------------------------------------------

  /// Sets (or replaces) the sales PIN of [targetUserId].
  ///
  /// The actor must be the target user themself, or hold
  /// [Permission.manageUsers] (Admin). Audited as `user.sales_pin_set`
  /// with NO payload: credential material never enters the audit log.
  Future<void> setSalesPin({
    required String actorId,
    required String targetUserId,
    required String pin,
  }) async {
    if (!_pinFormat.hasMatch(pin)) {
      throw const ValidationException('A sales PIN must be exactly 4 digits.');
    }
    final target = await _loadTargetForActor(actorId, targetUserId);
    final pinHash = _hasher.hash(pin);
    await _db.transaction(() async {
      await _authDao.updateUser(
        UsersCompanion(
          id: Value(targetUserId),
          salesPinHash: Value(pinHash),
          updatedAt: Value(nowMs()),
        ),
      );
      await _writeAudit(
        actorId: actorId,
        pharmacyId: target.pharmacyId,
        action: 'user.sales_pin_set',
        entityId: targetUserId,
      );
    });
  }

  /// Removes the sales PIN of [targetUserId]; the user can no longer
  /// authorize sales until a new PIN is set. Same authorization rules
  /// as [setSalesPin]. Audited as `user.sales_pin_removed`, no payload.
  Future<void> removeSalesPin({
    required String actorId,
    required String targetUserId,
  }) async {
    final target = await _loadTargetForActor(actorId, targetUserId);
    await _db.transaction(() async {
      await _authDao.updateUser(
        UsersCompanion(
          id: Value(targetUserId),
          salesPinHash: const Value(null),
          updatedAt: Value(nowMs()),
        ),
      );
      await _writeAudit(
        actorId: actorId,
        pharmacyId: target.pharmacyId,
        action: 'user.sales_pin_removed',
        entityId: targetUserId,
      );
    });
  }

  /// Whether [userId] currently has a sales PIN. Exposes only the
  /// boolean — the hash itself never leaves the data layer.
  Future<bool> userHasSalesPin(String userId) async {
    final user = await _authDao.getUserById(userId);
    return user?.salesPinHash != null;
  }

  // ---------------------------------------------------------------------
  // Verification
  // ---------------------------------------------------------------------

  /// Verifies [pin] for [pharmacyId] and returns the authorizing
  /// user (active, with a PIN, whose hash matches).
  ///
  /// Throws [PinLockedException] while the pharmacy is locked, and a
  /// generic [PinAuthorizationException] for every other failure —
  /// wrong PIN, no matching user, inactive user, or unknown pharmacy
  /// are indistinguishable by design.
  Future<User> verifySalesPin({
    required String pharmacyId,
    required String pin,
  }) async {
    final outcome = await _db.transaction(
      () => _verifyInTransaction(pharmacyId: pharmacyId, pin: pin),
    );
    final user = outcome.user;
    if (user != null) return user;
    final lockedUntilMs = outcome.lockedUntilMs;
    if (lockedUntilMs != null) {
      throw PinLockedException(
        DateTime.fromMillisecondsSinceEpoch(lockedUntilMs),
      );
    }
    throw const PinAuthorizationException();
  }

  /// The transactional core of [verifySalesPin]. Never throws for an
  /// authorization failure: throwing inside the transaction would
  /// roll back the failure-counter write (and the lockout audit row)
  /// that the failure is supposed to record, so the outcome is
  /// returned and the caller throws after the commit.
  Future<({User? user, int? lockedUntilMs})> _verifyInTransaction({
    required String pharmacyId,
    required String pin,
  }) async {
    final pharmacy = await (_db.select(
      _db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).getSingleOrNull();
    if (pharmacy == null) {
      return (user: null, lockedUntilMs: null);
    }

    final now = _clock().millisecondsSinceEpoch;
    final lockedUntil = pharmacy.pinLockedUntil;
    if (lockedUntil != null && lockedUntil > now) {
      // Locked: reject WITHOUT checking any hash.
      return (user: null, lockedUntilMs: lockedUntil);
    }

    final candidates =
        await (_db.select(_db.users)..where(
              (t) =>
                  t.pharmacyId.equals(pharmacyId) &
                  t.isActive.equals(true) &
                  t.salesPinHash.isNotNull(),
            ))
            .get();

    User? matched;
    for (final candidate in candidates) {
      if (_hasher.verify(pin, candidate.salesPinHash!)) {
        matched = candidate;
        break;
      }
    }

    if (matched != null) {
      if (pharmacy.pinFailedAttempts != 0 || pharmacy.pinLockedUntil != null) {
        await _writePinState(
          pharmacyId: pharmacyId,
          failedAttempts: 0,
          lockedUntil: null,
        );
      }
      return (user: matched, lockedUntilMs: null);
    }

    final attempts = pharmacy.pinFailedAttempts + 1;
    if (attempts >= maxFailedAttempts) {
      final until = now + lockoutDuration.inMilliseconds;
      await _writePinState(
        pharmacyId: pharmacyId,
        failedAttempts: attempts,
        lockedUntil: until,
      );
      // Lockout audit: no actor (the attempt names no user) and no
      // payload — the PIN that failed is never recorded anywhere.
      await _auditDao.insert(
        AuditLogsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(pharmacyId),
          action: const Value('pharmacy.sales_pin_lockout'),
          entityType: const Value('pharmacy'),
          entityId: Value(pharmacyId),
          createdAt: Value(nowMs()),
        ),
      );
    } else {
      await _writePinState(
        pharmacyId: pharmacyId,
        failedAttempts: attempts,
        lockedUntil: pharmacy.pinLockedUntil,
      );
    }
    return (user: null, lockedUntilMs: null);
  }

  // ---------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------

  /// Authorization shared by [setSalesPin] and [removeSalesPin]: the
  /// actor must be the target user themself, or an active user with
  /// [Permission.manageUsers]. The target must belong to the actor's
  /// pharmacy; a user outside it is indistinguishable from a missing
  /// user.
  Future<User> _loadTargetForActor(String actorId, String targetUserId) async {
    final actor = await _authDao.getUserById(actorId);
    if (actor == null) {
      throw const AuthorizationException('The acting user is unknown.');
    }
    if (actorId != targetUserId) {
      await _authz.requirePermission(actorId, Permission.manageUsers);
    }
    final target = await _authDao.getUserById(targetUserId);
    if (target == null || target.pharmacyId != actor.pharmacyId) {
      throw const NotFoundException('User not found.');
    }
    return target;
  }

  Future<void> _writePinState({
    required String pharmacyId,
    required int failedAttempts,
    required int? lockedUntil,
  }) {
    return (_db.update(
      _db.pharmacies,
    )..where((t) => t.id.equals(pharmacyId))).write(
      PharmaciesCompanion(
        pinFailedAttempts: Value(failedAttempts),
        pinLockedUntil: Value(lockedUntil),
        updatedAt: Value(nowMs()),
      ),
    );
  }

  Future<void> _writeAudit({
    required String actorId,
    required String pharmacyId,
    required String action,
    required String entityId,
  }) {
    return _auditDao.insert(
      AuditLogsCompanion(
        id: Value(UuidGenerator.v4()),
        pharmacyId: Value(pharmacyId),
        actorId: Value(actorId),
        action: Value(action),
        entityType: const Value('user'),
        entityId: Value(entityId),
        createdAt: Value(nowMs()),
      ),
    );
  }
}
