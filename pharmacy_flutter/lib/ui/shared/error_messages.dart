import '../../core/errors/exceptions.dart';
import '../../core/localization/app_localizations.dart';

/// Maps any error a page can catch to a user-safe, localized message
/// (Phase E6, finding E-7).
///
/// Resolution order:
/// 1. An [AppException] whose `code` has an `error.<code>` entry in
///    the localization maps shows that entry. (At Phase E6 no service
///    throw site populates `code` — the inventory found zero coded
///    throws — so this branch is the forward path for coded errors
///    and is unit-tested with a synthetic coded exception.)
/// 2. [AuthorizationException] shows the generic access-denied
///    message (the page-specific `accessDenied` key keeps its own
///    use on the router-guarded pages).
/// 3. [AuthenticationException] shows the invalid-credentials
///    message, preserving the sign-in feedback the raw exception
///    text used to provide.
/// 4. Everything else — uncoded [AppException]s (including
///    [RestoreException], whose structured stage/rollback facts the
///    Backups page renders separately from localized keys) and any
///    non-[AppException] — shows the generic `operationFailed`
///    message.
///
/// The raw exception message, `toString()` output, SQL text, and
/// stack details are NEVER returned: service messages are developer
/// text (audit E-7), not user copy.
String localizedErrorMessage(AppLocalizations loc, Object error) {
  if (error is AppException) {
    final code = error.code;
    if (code != null) {
      final key = 'error.$code';
      final message = loc.t(key);
      if (message != key) return message;
    }
    if (error is AuthorizationException) {
      return loc.t('error.accessDenied');
    }
    if (error is AuthenticationException) {
      return loc.t('error.invalidCredentials');
    }
  }
  return loc.t('operationFailed');
}
