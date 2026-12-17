class AppException implements Exception {
  final String message;
  final String? code;

  const AppException(this.message, [this.code]);

  @override
  String toString() => code != null ? '[$code] $message' : message;
}

class ValidationException extends AppException {
  const ValidationException(super.message, [super.code]);
}

class NotFoundException extends AppException {
  const NotFoundException(super.message, [super.code]);
}

class AuthenticationException extends AppException {
  const AuthenticationException(super.message, [super.code]);
}

class AuthorizationException extends AppException {
  const AuthorizationException(super.message, [super.code]);
}

class InsufficientStockException extends AppException {
  const InsufficientStockException(super.message, [super.code]);
}

class BusinessLogicException extends AppException {
  const BusinessLogicException(super.message, [super.code]);
}

/// Thrown when a database backup operation cannot be completed safely
/// (Milestone C-1): unsupported platform, unwritable destination,
/// failed VACUUM INTO, or a produced file that fails validation. The
/// active database is never modified by a failed backup.
class BackupException extends AppException {
  const BackupException(super.message, [super.code]);
}

/// Thrown when a database restore cannot be completed safely
/// (Milestone C-2). Carries enough structured detail for the UI to
/// report exactly what happened: the [stage] at which the restore
/// failed, whether the automatic rollback put the original database
/// back and verified it ([rollbackSucceeded], null when the failure
/// happened before the active database was touched), and the
/// [safetyBackupFile] created before any replacement was attempted
/// (null when no safety backup exists). A restore never reports
/// success through this exception: success is only ever a returned
/// result after post-restore verification passed.
class RestoreException extends AppException {
  /// Pipeline stage that failed (e.g. 'validation', 'safety-backup',
  /// 'swap', 'reopen', 'verification').
  final String stage;

  /// True when rollback restored and re-verified the original
  /// database; false when rollback itself could not be verified;
  /// null when the failure occurred before the swap began.
  final bool? rollbackSucceeded;

  /// Filename of the verified pre-restore safety backup, when one
  /// was created. Preserved on disk regardless of rollback outcome.
  final String? safetyBackupFile;

  const RestoreException(
    super.message, {
    required this.stage,
    this.rollbackSucceeded,
    this.safetyBackupFile,
  });
}

/// Thrown when a sales-PIN verification fails (Feature D). The
/// message is deliberately generic: it never reveals whether the PIN
/// was wrong, the user was inactive, or no PIN matched at all.
///
/// Extends [AuthorizationException] so every existing authorization
/// guard and error mapping treats a failed PIN exactly like any
/// other failed authorization.
class PinAuthorizationException extends AuthorizationException {
  const PinAuthorizationException([
    super.message = 'Sales PIN authorization failed.',
    super.code = 'salesPinInvalid',
  ]);
}

/// Thrown when sales-PIN verification is temporarily locked for the
/// pharmacy after too many consecutive failures (Feature D). Raised
/// BEFORE any hash is checked, so even the correct PIN is rejected
/// while [lockedUntil] is in the future.
class PinLockedException extends PinAuthorizationException {
  /// The moment the lockout expires.
  final DateTime lockedUntil;

  PinLockedException(this.lockedUntil)
    : super('Sales PIN entry is temporarily locked.', 'salesPinLocked');

  /// Whole minutes remaining until the lock expires, rounded up so
  /// the UI never tells the user "0 minutes" while still locked.
  int get remainingMinutes {
    final ms = lockedUntil.millisecondsSinceEpoch -
        DateTime.now().millisecondsSinceEpoch;
    if (ms <= 0) return 0;
    return (ms / 60000).ceil();
  }
}

/// Thrown when a profile photo fails validation (Feature C):
/// unsupported format, magic bytes that do not match the extension,
/// a file over the size limit, dimensions outside the accepted
/// range, or an unparseable/corrupted image header. [code] carries
/// the machine-readable reason for localized error mapping.
class ProfilePhotoException extends AppException {
  const ProfilePhotoException(super.message, [super.code]);
}

/// Thrown when an ordinary POS sale attempts to include prescription-only
/// or controlled medicines. Such medicines may only leave the pharmacy
/// through prescription-authorized dispensing
/// (PrescriptionService.dispensePrescription).
class RestrictedMedicineException extends AppException {
  /// Display names of the medicines that blocked the sale.
  final List<String> medicineNames;

  RestrictedMedicineException(this.medicineNames)
    : super(
        'Prescription-only or controlled medicines cannot be sold '
        'through POS checkout: ${medicineNames.join(', ')}. Dispense '
        'them against a valid prescription instead.',
      );
}
