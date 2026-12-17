import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/ui/shared/status_badge.dart';
import 'package:pharmacy_flutter/ui/shared/status_presentation.dart';

/// Exhaustive tests for the shared status presentation (Phase E2,
/// findings A-2 + F-4): every value of the sale / prescription /
/// purchase status enums must resolve to its existing localized label
/// (EN + AR) and the standardized tone — on every page, since all
/// pages now share this mapping.
void main() {
  final en = AppLocalizations(const Locale('en'));
  final ar = AppLocalizations(const Locale('ar'));

  void check(
    StatusPresentation Function(AppLocalizations) resolve, {
    required String enLabel,
    required String arLabel,
    required StatusBadgeTone tone,
  }) {
    final pEn = resolve(en);
    expect(pEn.label, enLabel);
    expect(pEn.tone, tone);

    final pAr = resolve(ar);
    expect(pAr.label, arLabel);
    expect(pAr.tone, tone);

    // The badge built from the presentation carries the same label
    // and the tone's factory colours.
    final badge = pEn.toBadge();
    expect(badge.label, enLabel);
    final factory = switch (tone) {
      StatusBadgeTone.success => StatusBadge.success('x'),
      StatusBadgeTone.warning => StatusBadge.warning('x'),
      StatusBadgeTone.error => StatusBadge.error('x'),
      StatusBadgeTone.info => StatusBadge.info('x'),
    };
    expect(badge.backgroundColor, factory.backgroundColor);
    expect(badge.textColor, factory.textColor);
  }

  group('SaleStatus', () {
    test('completed -> Completed / success', () {
      check(
        (loc) => saleStatusPresentation(SaleStatus.completed, loc),
        enLabel: 'Completed',
        arLabel: 'مكتمل',
        tone: StatusBadgeTone.success,
      );
    });

    test('voided -> Voided / error', () {
      check(
        (loc) => saleStatusPresentation(SaleStatus.voided, loc),
        enLabel: 'Voided',
        arLabel: 'ملغي',
        tone: StatusBadgeTone.error,
      );
    });

    test('refunded -> Refunded / warning (never presented as voided)', () {
      check(
        (loc) => saleStatusPresentation(SaleStatus.refunded, loc),
        enLabel: 'Refunded',
        arLabel: 'مسترد',
        tone: StatusBadgeTone.warning,
      );
    });

    test('partiallyRefunded -> Partially Refunded / warning', () {
      check(
        (loc) => saleStatusPresentation(SaleStatus.partiallyRefunded, loc),
        enLabel: 'Partially Refunded',
        arLabel: 'مسترد جزئياً',
        tone: StatusBadgeTone.warning,
      );
    });

    test('refunded and voided are distinct in label and tone', () {
      for (final loc in [en, ar]) {
        final refunded = saleStatusPresentation(SaleStatus.refunded, loc);
        final voided = saleStatusPresentation(SaleStatus.voided, loc);
        expect(refunded.label, isNot(voided.label));
        expect(refunded.tone, isNot(voided.tone));
      }
    });
  });

  group('PrescriptionStatus', () {
    test('pending -> Pending / info', () {
      check(
        (loc) => prescriptionStatusPresentation(
          PrescriptionStatus.pending,
          loc,
        ),
        enLabel: 'Pending',
        arLabel: 'قيد الانتظار',
        tone: StatusBadgeTone.info,
      );
    });

    test('partiallyDispensed -> Partially Dispensed / warning', () {
      check(
        (loc) => prescriptionStatusPresentation(
          PrescriptionStatus.partiallyDispensed,
          loc,
        ),
        enLabel: 'Partially Dispensed',
        arLabel: 'مصروف جزئياً',
        tone: StatusBadgeTone.warning,
      );
    });

    test('dispensed -> Dispensed / success', () {
      check(
        (loc) => prescriptionStatusPresentation(
          PrescriptionStatus.dispensed,
          loc,
        ),
        enLabel: 'Dispensed',
        arLabel: 'تم الصرف',
        tone: StatusBadgeTone.success,
      );
    });

    test('cancelled -> Cancelled / error (not neutral info)', () {
      check(
        (loc) => prescriptionStatusPresentation(
          PrescriptionStatus.cancelled,
          loc,
        ),
        enLabel: 'Cancelled',
        arLabel: 'ملغي',
        tone: StatusBadgeTone.error,
      );
    });
  });

  group('PurchaseStatus', () {
    test('draft -> Draft / info', () {
      check(
        (loc) => purchaseStatusPresentation(PurchaseStatus.draft, loc),
        enLabel: 'Draft',
        arLabel: 'مسودة',
        tone: StatusBadgeTone.info,
      );
    });

    test('ordered -> Ordered / info', () {
      check(
        (loc) => purchaseStatusPresentation(PurchaseStatus.ordered, loc),
        enLabel: 'Ordered',
        arLabel: 'تم الطلب',
        tone: StatusBadgeTone.info,
      );
    });

    test('partiallyReceived -> Partially Received / warning', () {
      check(
        (loc) =>
            purchaseStatusPresentation(PurchaseStatus.partiallyReceived, loc),
        enLabel: 'Partially Received',
        arLabel: 'مستلم جزئياً',
        tone: StatusBadgeTone.warning,
      );
    });

    test('received -> Received / success', () {
      check(
        (loc) => purchaseStatusPresentation(PurchaseStatus.received, loc),
        enLabel: 'Received',
        arLabel: 'تم الاستلام',
        tone: StatusBadgeTone.success,
      );
    });

    test('cancelled -> Cancelled / error (not neutral info)', () {
      check(
        (loc) => purchaseStatusPresentation(PurchaseStatus.cancelled, loc),
        enLabel: 'Cancelled',
        arLabel: 'ملغي',
        tone: StatusBadgeTone.error,
      );
    });

    test('partiallyReceivedAndCancelled -> warning with its own label', () {
      check(
        (loc) => purchaseStatusPresentation(
          PurchaseStatus.partiallyReceivedAndCancelled,
          loc,
        ),
        enLabel: 'Partially received and cancelled',
        arLabel: 'مستلم جزئياً وملغي',
        tone: StatusBadgeTone.warning,
      );
    });
  });

  testWidgets('dashboard-style badge for a refunded sale renders '
      '"Refunded", never "Voided"', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: const [
          AppLocalizations.delegate,
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en'), Locale('ar')],
        home: Scaffold(
          body: Builder(
            builder: (context) => saleStatusBadge(
              SaleStatus.refunded,
              AppLocalizations.of(context),
            ),
          ),
        ),
      ),
    );
    await tester.pump();

    expect(find.text('Refunded'), findsOneWidget);
    expect(find.text('Voided'), findsNothing);
  });
}
