import '../../core/localization/app_localizations.dart';
import '../../core/utils/pharmacy_time.dart';
import '../../domain/enums/app_enums.dart';
import 'status_badge.dart';

/// Shared status → (label, tone) presentation for record statuses
/// (Phase E2, findings A-2 + F-4).
///
/// Before this module each page hand-rolled its own ternary chain,
/// which produced real misrepresentations: the dashboard labelled
/// EVERY non-completed sale "Voided", and cancelled prescriptions /
/// purchase orders rendered as neutral blue. All status labels and
/// tones for sales, prescriptions, and purchase orders now come from
/// here, so a status is presented identically on every page.
///
/// Tone rationale (applied consistently):
/// - success: the record reached its normal fulfilled end state
///   (completed / dispensed / received).
/// - warning: a partial or money-returned outcome that deserves
///   attention but is a legitimate business event — partially
///   dispensed/received/refunded, fully refunded, and partially
///   received-then-cancelled. A refund returns money to the customer;
///   it is NOT an error or a void, so it never takes the error tone.
/// - info: an in-progress, not-yet-actionable state (pending /
///   draft / ordered).
/// - error: the record was annulled without fulfilment (voided /
///   cancelled).
enum StatusBadgeTone { success, warning, error, info }

/// A resolved status presentation: the localized [label] plus the
/// [tone] that selects the badge colours. Kept as data (not a widget)
/// so the mapping is exhaustively unit-testable without rendering.
class StatusPresentation {
  final String label;
  final StatusBadgeTone tone;

  const StatusPresentation(this.label, this.tone);

  StatusBadge toBadge() {
    return switch (tone) {
      StatusBadgeTone.success => StatusBadge.success(label),
      StatusBadgeTone.warning => StatusBadge.warning(label),
      StatusBadgeTone.error => StatusBadge.error(label),
      StatusBadgeTone.info => StatusBadge.info(label),
    };
  }
}

StatusPresentation saleStatusPresentation(
  SaleStatus status,
  AppLocalizations loc,
) {
  final tone = switch (status) {
    SaleStatus.completed => StatusBadgeTone.success,
    SaleStatus.partiallyRefunded => StatusBadgeTone.warning,
    SaleStatus.refunded => StatusBadgeTone.warning,
    SaleStatus.voided => StatusBadgeTone.error,
  };
  return StatusPresentation(loc.t(status.localizationKey), tone);
}

StatusPresentation prescriptionStatusPresentation(
  PrescriptionStatus status,
  AppLocalizations loc,
) {
  final tone = switch (status) {
    PrescriptionStatus.dispensed => StatusBadgeTone.success,
    PrescriptionStatus.partiallyDispensed => StatusBadgeTone.warning,
    PrescriptionStatus.pending => StatusBadgeTone.info,
    PrescriptionStatus.cancelled => StatusBadgeTone.error,
  };
  return StatusPresentation(loc.t(status.localizationKey), tone);
}

StatusPresentation purchaseStatusPresentation(
  PurchaseStatus status,
  AppLocalizations loc,
) {
  final tone = switch (status) {
    PurchaseStatus.received => StatusBadgeTone.success,
    PurchaseStatus.partiallyReceived => StatusBadgeTone.warning,
    PurchaseStatus.partiallyReceivedAndCancelled => StatusBadgeTone.warning,
    PurchaseStatus.draft => StatusBadgeTone.info,
    PurchaseStatus.ordered => StatusBadgeTone.info,
    PurchaseStatus.cancelled => StatusBadgeTone.error,
  };
  return StatusPresentation(loc.t(status.localizationKey), tone);
}

/// Batch expiry presentation (Phase E3, finding C-4): the batch's
/// lifecycle class under the PHARMACY calendar (see
/// [PharmacyTime.classifyExpiry]) mapped to a badge — expired batches
/// take the error tone, batches inside the expiring-soon window the
/// warning tone, and healthy batches the success tone. [at] exists
/// for tests; production callers use the current instant.
StatusPresentation batchExpiryPresentation(
  String expiryDate,
  AppLocalizations loc, {
  DateTime? at,
}) {
  final (key, tone) = switch (PharmacyTime.classifyExpiry(expiryDate, at: at)) {
    BatchExpiryClass.expired => ('expiryStatusExpired', StatusBadgeTone.error),
    BatchExpiryClass.expiringSoon => (
      'expiryStatusSoon',
      StatusBadgeTone.warning,
    ),
    BatchExpiryClass.healthy => ('expiryStatusOk', StatusBadgeTone.success),
  };
  return StatusPresentation(loc.t(key), tone);
}

StatusBadge batchExpiryBadge(
  String expiryDate,
  AppLocalizations loc, {
  DateTime? at,
}) => batchExpiryPresentation(expiryDate, loc, at: at).toBadge();

StatusBadge saleStatusBadge(SaleStatus status, AppLocalizations loc) =>
    saleStatusPresentation(status, loc).toBadge();

StatusBadge prescriptionStatusBadge(
  PrescriptionStatus status,
  AppLocalizations loc,
) => prescriptionStatusPresentation(status, loc).toBadge();

StatusBadge purchaseStatusBadge(PurchaseStatus status, AppLocalizations loc) =>
    purchaseStatusPresentation(status, loc).toBadge();
