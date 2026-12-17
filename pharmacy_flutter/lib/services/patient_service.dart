import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../core/errors/exceptions.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/daos/auth_dao.dart';
import '../data/daos/patient_dao.dart';
import '../data/daos/prescription_dao.dart';
import '../data/daos/sale_dao.dart';
import '../data/database/database.dart';
import 'authorization_service.dart';

/// Editable patient fields.
///
/// [dateOfBirthMs] is the patient's date of birth as epoch
/// milliseconds (the `patients.date_of_birth` storage format); the UI
/// collects it with a date picker at UTC midnight. [sex] accepts
/// 'male' / 'female' / 'other' case-insensitively and is stored
/// lowercase.
class PatientInput {
  final String firstName;
  final String? lastName;
  final int? dateOfBirthMs;
  final String? sex;
  final String? phone;
  final String? address;
  final String? notes;

  const PatientInput({
    required this.firstName,
    this.lastName,
    this.dateOfBirthMs,
    this.sex,
    this.phone,
    this.address,
    this.notes,
  });
}

/// A patient's recorded history (Completion Phase A).
///
/// [prescriptions] and [sales] are two INDEPENDENT lists, each read
/// through its own stored relationship (`prescriptions.patient_id`
/// and `sales.patient_id`). The schema has no prescription → sale
/// link (there is deliberately no `sales.prescriptionId`), so the two
/// lists are returned side by side and must never be presented as if
/// a prescription and a sale were the same event.
class PatientHistory {
  final Patient patient;
  final List<PrescriptionWithDetails> prescriptions;
  final List<SaleWithDetails> sales;

  const PatientHistory({
    required this.patient,
    required this.prescriptions,
    required this.sales,
  });
}

/// Patient management (Completion Phase A).
///
/// Every mutation resolves its actor through [AuthorizationService]
/// and requires [Permission.managePatients] — granted to BOTH Admin
/// and Pharmacist by the Phase A policy (full operational patient
/// management) — so the rules hold even if a caller bypasses the UI.
/// Reads require a resolved, active actor.
///
/// Pharmacy isolation: the pharmacy scope ALWAYS comes from the
/// resolved actor, never from caller input, and a patient belonging
/// to another pharmacy is indistinguishable from a missing one
/// ([NotFoundException]).
///
/// Mutations and their audit rows are written in ONE database
/// transaction: a failed operation leaves neither a partial mutation
/// nor a misleading success audit record.
///
/// Audit sensitive-data policy: audit rows never carry the VALUES of
/// phone, address, or notes. Creation records only patientNumber +
/// firstName/lastName; an update records old→new values only for
/// firstName/lastName/sex/dateOfBirth and lists the NAMES of changed
/// contact fields in `changedFields`. That is enough to answer "who
/// changed what, when" without turning the audit log into a second
/// copy of the patient register.
class PatientService {
  final AppDatabase _db;
  final IPatientDao _patientDao;
  final IPrescriptionDao _prescriptionDao;
  final ISaleDao _saleDao;
  final IAuditDao _auditDao;
  final AuthorizationService _authz;

  PatientService(
    this._db,
    IAuthDao authDao,
    this._patientDao,
    this._prescriptionDao,
    this._saleDao,
    this._auditDao,
  ) : _authz = AuthorizationService(authDao);

  // ---------------------------------------------------------------------
  // Reads
  // ---------------------------------------------------------------------

  /// Patients of the actor's pharmacy, optionally searched (name /
  /// patient number / phone, via the DAO) and optionally restricted
  /// to active patients.
  Future<List<Patient>> listPatients(
    String actorId, {
    String? search,
    bool activeOnly = false,
  }) async {
    final actor = await _authz.resolveActor(actorId);
    final all = await _patientDao.getAll(
      actor.user.pharmacyId,
      searchQuery: search,
    );
    if (!activeOnly) return all;
    return all.where((p) => p.isActive).toList();
  }

  /// One patient of the actor's pharmacy. Another pharmacy's patient
  /// is [NotFoundException], exactly like a missing id.
  Future<Patient> getPatient(String actorId, String patientId) async {
    final actor = await _authz.resolveActor(actorId);
    return _loadPatient(actor.user.pharmacyId, patientId);
  }

  /// The patient's prescriptions and patient-linked sales, each
  /// newest first, read through their own stored relationships. The
  /// two lists are NOT linked to each other (see [PatientHistory]).
  Future<PatientHistory> getPatientHistory(
    String actorId,
    String patientId,
  ) async {
    final actor = await _authz.resolveActor(actorId);
    final pharmacyId = actor.user.pharmacyId;
    final patient = await _loadPatient(pharmacyId, patientId);
    final prescriptions = await _prescriptionDao.getByPatientId(
      pharmacyId,
      patientId,
    );
    final sales = await _saleDao.getByPatientId(pharmacyId, patientId);
    return PatientHistory(
      patient: patient,
      prescriptions: prescriptions,
      sales: sales,
    );
  }

  // ---------------------------------------------------------------------
  // Mutations
  // ---------------------------------------------------------------------

  Future<Patient> createPatient(String actorId, PatientInput input) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.managePatients,
    );
    final pharmacyId = actor.user.pharmacyId;
    final valid = _validateInput(input);

    final newId = UuidGenerator.v4();
    final ts = nowMs();

    // The generated patient number must be unique per pharmacy. The
    // number space (epoch-microseconds + random suffix) makes a
    // collision vanishingly unlikely, but a collision must never
    // surface as a raw database error: retry with a fresh number.
    for (var attempt = 1; attempt <= 3; attempt++) {
      final patientNumber = _generatePatientNumber();
      try {
        return await _db.transaction(() async {
          final created = await _patientDao.insert(
            PatientsCompanion(
              id: Value(newId),
              pharmacyId: Value(pharmacyId),
              patientNumber: Value(patientNumber),
              firstName: Value(valid.firstName),
              lastName: Value(valid.lastName),
              dateOfBirth: Value(valid.dateOfBirthMs),
              sex: Value(valid.sex),
              phone: Value(valid.phone),
              address: Value(valid.address),
              notes: Value(valid.notes),
              isActive: const Value(true),
              createdAt: Value(ts),
              updatedAt: Value(ts),
            ),
          );
          await _writeAudit(
            actorId: actorId,
            pharmacyId: pharmacyId,
            action: 'patient.created',
            entityId: newId,
            newValues: {
              'patientNumber': patientNumber,
              'firstName': valid.firstName,
              'lastName': valid.lastName,
            },
          );
          return created;
        });
      } catch (e) {
        if (attempt < 3 && _isUniqueViolation(e)) continue;
        rethrow;
      }
    }
    // Unreachable: the loop either returns or rethrows by attempt 3.
    throw StateError('patient number generation exhausted');
  }

  Future<Patient> updatePatient(
    String actorId,
    String patientId,
    PatientInput input,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.managePatients,
    );
    final pharmacyId = actor.user.pharmacyId;
    final existing = await _loadPatient(pharmacyId, patientId);
    final valid = _validateInput(input);

    // Changed-fields audit: values for the non-sensitive fields,
    // field NAMES ONLY for phone/address/notes (see class doc).
    final oldValues = <String, Object?>{};
    final newValues = <String, Object?>{};
    void track(String field, Object? oldV, Object? newV) {
      if (oldV != newV) {
        oldValues[field] = oldV;
        newValues[field] = newV;
      }
    }

    track('firstName', existing.firstName, valid.firstName);
    track('lastName', existing.lastName, valid.lastName);
    track('sex', existing.sex, valid.sex);
    track('dateOfBirth', existing.dateOfBirth, valid.dateOfBirthMs);
    final changedFields = <String>[
      if (existing.phone != valid.phone) 'phone',
      if (existing.address != valid.address) 'address',
      if (existing.notes != valid.notes) 'notes',
    ];
    if (changedFields.isNotEmpty) {
      newValues['changedFields'] = changedFields;
    }

    await _db.transaction(() async {
      final updated = existing
          .toCompanion(false)
          .copyWith(
            firstName: Value(valid.firstName),
            lastName: Value(valid.lastName),
            dateOfBirth: Value(valid.dateOfBirthMs),
            sex: Value(valid.sex),
            phone: Value(valid.phone),
            address: Value(valid.address),
            notes: Value(valid.notes),
            updatedAt: Value(nowMs()),
          );
      await _patientDao.updatePatient(updated);
      await _writeAudit(
        actorId: actorId,
        pharmacyId: pharmacyId,
        action: 'patient.updated',
        entityId: patientId,
        oldValues: oldValues,
        newValues: newValues,
      );
    });

    return (await _patientDao.getById(patientId))!;
  }

  /// Activates or deactivates a patient. Setting the state the
  /// patient already has is a no-op success (no write, no audit) so
  /// retries and double-taps stay harmless. Patients are never
  /// hard-deleted: deactivation keeps every prescription and sale
  /// that references the patient intact.
  Future<Patient> setPatientActive(
    String actorId,
    String patientId,
    bool active,
  ) async {
    final actor = await _authz.requirePermission(
      actorId,
      Permission.managePatients,
    );
    final pharmacyId = actor.user.pharmacyId;
    final existing = await _loadPatient(pharmacyId, patientId);

    if (existing.isActive == active) return existing;

    await _db.transaction(() async {
      final updated = existing
          .toCompanion(false)
          .copyWith(isActive: Value(active), updatedAt: Value(nowMs()));
      await _patientDao.updatePatient(updated);
      await _writeAudit(
        actorId: actorId,
        pharmacyId: pharmacyId,
        action: active ? 'patient.activated' : 'patient.deactivated',
        entityId: patientId,
        oldValues: {'isActive': existing.isActive},
        newValues: {'isActive': active},
      );
    });

    return (await _patientDao.getById(patientId))!;
  }

  // ---------------------------------------------------------------------
  // Internals
  // ---------------------------------------------------------------------

  /// Loads a patient and enforces pharmacy scoping: a record outside
  /// the actor's pharmacy is indistinguishable from a missing one.
  Future<Patient> _loadPatient(String pharmacyId, String patientId) async {
    final found = await _patientDao.getById(patientId);
    if (found == null || found.pharmacyId != pharmacyId) {
      throw const NotFoundException('Patient not found.');
    }
    return found;
  }

  static final RegExp _phonePattern = RegExp(r'^[0-9+\s\-()]+$');

  /// Unambiguous alphabet for the random suffix (no 0/O, 1/I/L).
  static const String _suffixAlphabet = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
  static final Random _random = Random.secure();

  /// 'P' + epoch-microseconds in base36 (upper case) + a 4-character
  /// random suffix, e.g. `PM3K8Z2QX7KD`. Replaces the old
  /// collision-prone epoch-fragment scheme the prescriptions dialog
  /// used before Phase A.
  String _generatePatientNumber() {
    final stamp = DateTime.now().microsecondsSinceEpoch
        .toRadixString(36)
        .toUpperCase();
    final suffix = List.generate(
      4,
      (_) => _suffixAlphabet[_random.nextInt(_suffixAlphabet.length)],
    ).join();
    return 'P$stamp$suffix';
  }

  bool _isUniqueViolation(Object e) =>
      e.toString().contains('UNIQUE constraint failed');

  _ValidPatient _validateInput(PatientInput input) {
    final firstName = input.firstName.trim();
    if (firstName.isEmpty) {
      throw const ValidationException('Patient first name cannot be empty.');
    }
    final dob = input.dateOfBirthMs;
    if (dob != null) {
      if (dob <= 0) {
        throw const ValidationException('Date of birth is not valid.');
      }
      if (dob > nowMs()) {
        throw const ValidationException(
          'Date of birth cannot be in the future.',
        );
      }
    }
    var sex = _blankToNull(input.sex)?.toLowerCase();
    if (sex != null && sex != 'male' && sex != 'female' && sex != 'other') {
      throw const ValidationException(
        "Sex must be 'male', 'female' or 'other'.",
      );
    }
    final phone = _blankToNull(input.phone);
    if (phone != null &&
        (phone.length < 6 ||
            phone.length > 20 ||
            !_phonePattern.hasMatch(phone))) {
      throw const ValidationException('Patient phone number is not valid.');
    }
    return _ValidPatient(
      firstName: firstName,
      lastName: _blankToNull(input.lastName),
      dateOfBirthMs: dob,
      sex: sex,
      phone: phone,
      address: _blankToNull(input.address),
      notes: _blankToNull(input.notes),
    );
  }

  String? _blankToNull(String? value) {
    final clean = value?.trim();
    return (clean == null || clean.isEmpty) ? null : clean;
  }

  Future<void> _writeAudit({
    required String actorId,
    required String pharmacyId,
    required String action,
    required String entityId,
    Map<String, Object?>? oldValues,
    Map<String, Object?>? newValues,
  }) {
    return _auditDao.insert(
      AuditLogsCompanion(
        id: Value(UuidGenerator.v4()),
        pharmacyId: Value(pharmacyId),
        actorId: Value(actorId),
        action: Value(action),
        entityType: const Value('patient'),
        entityId: Value(entityId),
        oldValues: Value(oldValues == null ? null : jsonEncode(oldValues)),
        newValues: Value(newValues == null ? null : jsonEncode(newValues)),
        createdAt: Value(nowMs()),
      ),
    );
  }
}

/// Patient input after validation and normalization.
class _ValidPatient {
  final String firstName;
  final String? lastName;
  final int? dateOfBirthMs;
  final String? sex;
  final String? phone;
  final String? address;
  final String? notes;

  const _ValidPatient({
    required this.firstName,
    required this.lastName,
    required this.dateOfBirthMs,
    required this.sex,
    required this.phone,
    required this.address,
    required this.notes,
  });
}
