import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/ui/shared/error_messages.dart';

/// Phase E6 (finding E-7): the shared error-message mapping. Known
/// codes resolve to their localized `error.<code>` message, typed
/// auth errors keep their specific localized feedback, and everything
/// else degrades to the generic localized fallback — raw exception
/// text (English developer messages, SQL, `[code]` prefixes) must
/// never reach the user.
void main() {
  final en = AppLocalizations(const Locale('en'));
  final ar = AppLocalizations(const Locale('ar'));

  test('coded AppException maps to its error.<code> message', () {
    // 'accessDenied' is a real code-shaped key in the maps
    // (error.accessDenied), so a synthetic coded exception exercises
    // the code branch exactly as a future coded throw would.
    const e = AppException(
      'Role Pharmacist is not permitted INTERNAL-DETAIL',
      'accessDenied',
    );
    expect(
      localizedErrorMessage(en, e),
      'You do not have permission to perform this action.',
    );
    expect(localizedErrorMessage(ar, e), 'ليس لديك صلاحية تنفيذ هذا الإجراء.');
  });

  test('unknown code falls back to the generic message', () {
    const e = AppException('sensitive internal detail', 'no_such_code');
    expect(
      localizedErrorMessage(en, e),
      'Operation failed. Please try again.',
    );
    expect(
      localizedErrorMessage(ar, e),
      'فشلت العملية. يرجى المحاولة مرة أخرى.',
    );
  });

  test('AuthorizationException shows the access-denied message', () {
    const e = AuthorizationException(
      'Role Pharmacist is not permitted to perform this operation.',
    );
    expect(
      localizedErrorMessage(en, e),
      'You do not have permission to perform this action.',
    );
    expect(localizedErrorMessage(ar, e), 'ليس لديك صلاحية تنفيذ هذا الإجراء.');
  });

  test('AuthenticationException keeps invalid-credentials feedback', () {
    const e = AuthenticationException('Invalid username or password.');
    expect(localizedErrorMessage(en, e), 'Invalid username or password.');
    expect(
      localizedErrorMessage(ar, e),
      'اسم المستخدم أو كلمة المرور غير صحيحة.',
    );
  });

  test('uncoded AppException falls back without leaking its message', () {
    const e = ValidationException(
      'UNIQUE constraint failed: medicines.name (SQL detail)',
    );
    final message = localizedErrorMessage(en, e);
    expect(message, 'Operation failed. Please try again.');
    expect(message, isNot(contains('UNIQUE constraint')));
    expect(message, isNot(contains('[')));
  });

  test('plain Exception falls back without leaking its message', () {
    final e = Exception('raw boom: /private/path/secret.db');
    final message = localizedErrorMessage(en, e);
    expect(message, 'Operation failed. Please try again.');
    expect(message, isNot(contains('boom')));
    expect(message, isNot(contains('secret.db')));
  });

  test('RestoreException falls back (structured facts render separately)', () {
    const e = RestoreException(
      'The restored database failed verification: checksum mismatch',
      stage: 'verification',
      rollbackSucceeded: true,
      safetyBackupFile: 'safety.sqlite',
    );
    final message = localizedErrorMessage(en, e);
    expect(message, 'Operation failed. Please try again.');
    expect(message, isNot(contains('checksum')));
  });
}
