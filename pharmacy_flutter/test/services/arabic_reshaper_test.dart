import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/services/arabic_reshaper.dart';

/// Unit coverage for the in-tree Arabic reshaper (Phase E7, B-6):
/// the pdf package performs no GSUB shaping or bidi, so receipt
/// strings are shaped + visually ordered here. Expected values are
/// Arabic Presentation Forms-B codepoints in VISUAL order (the
/// reverse of logical order inside Arabic runs).
void main() {
  String cps(String s) => s.runes
      .map((r) => 'U+${r.toRadixString(16).toUpperCase().padLeft(4, '0')}')
      .join(' ');

  group('passthrough', () {
    test('latin text is unchanged', () {
      expect(shapeArabicText('Paracetamol 500mg'), 'Paracetamol 500mg');
      expect(shapeArabicText('INV-2026-001'), 'INV-2026-001');
      expect(shapeArabicText('SDG 1,234.50'), 'SDG 1,234.50');
      expect(shapeArabicText(''), '');
      expect(shapeArabicText('13/11/2026 07:19'), '13/11/2026 07:19');
    });
  });

  group('shaping', () {
    test('single letters take isolated forms', () {
      expect(cps(shapeArabicText('ا')), 'U+FE8D');
      expect(cps(shapeArabicText('ب')), 'U+FE8F');
      expect(cps(shapeArabicText('ء')), 'U+FE80');
    });

    test('dual-joining pair: initial then final, emitted visually', () {
      // ب ب -> logical [initial FE91, final FE90] -> visual reversed.
      expect(cps(shapeArabicText('بب')), 'U+FE90 U+FE91');
    });

    test('right-joining letter breaks the join (باب)', () {
      // ب initial, ا final (joins back), ب isolated (alef never
      // joins forward) -> visual [FE8F, FE8E, FE91].
      expect(cps(shapeArabicText('باب')), 'U+FE8F U+FE8E U+FE91');
    });

    test('a word of right-joining letters stays isolated (دواء)', () {
      expect(
        cps(shapeArabicText('دواء')),
        'U+FE80 U+FE8D U+FEED U+FEA9',
      );
    });

    test('full joining chain (صيدلية)', () {
      // ص initial FEBB, ي medial FEF4, د final FEAA,
      // ل initial FEDF (dal broke the chain), ي medial FEF4,
      // ة final FE94 -> visual reversed.
      expect(
        cps(shapeArabicText('صيدلية')),
        'U+FE94 U+FEF4 U+FEDF U+FEAA U+FEF4 U+FEBB',
      );
    });

    test('alef-hamza does not join forward (أحمد)', () {
      // أ isolated FE83, ح initial FEA3, م medial FEE4, د final FEAA.
      expect(
        cps(shapeArabicText('أحمد')),
        'U+FEAA U+FEE4 U+FEA3 U+FE83',
      );
    });

    test('lam-alef ligature, standalone and joined', () {
      expect(cps(shapeArabicText('لا')), 'U+FEF5');
      // ب initial + final ligature -> visual [FEF6, FE91].
      expect(cps(shapeArabicText('بلا')), 'U+FEF6 U+FE91');
      // سلام: س initial FEB3, ligature final FEF6, م isolated FEE1
      // (the ligature's alef joins nothing forward).
      expect(cps(shapeArabicText('سلام')), 'U+FEE1 U+FEF6 U+FEB3');
      // لأ ligature variant.
      expect(cps(shapeArabicText('لأ')), 'U+FEF7');
    });

    test('two words reverse as one run with the space between', () {
      expect(
        cps(shapeArabicText('صيدلية الشفاء')),
        'U+FE80 U+FE8E U+FED4 U+FEB8 U+FEDF U+FE8D '
        'U+0020 '
        'U+FE94 U+FEF4 U+FEDF U+FEAA U+FEF4 U+FEBB',
      );
    });

    test('diacritic travels with its letter (نقداً)', () {
      // ن initial FEE7, ق medial FED8, د final FEAA,
      // ا isolated FE8D + fathatan U+064B attached.
      expect(
        cps(shapeArabicText('نقداً')),
        'U+FE8D U+064B U+FEAA U+FED8 U+FEE7',
      );
    });

    test('tatweel joins both sides', () {
      // ب initial FE91, tatweel U+0640, ب final FE90.
      expect(
        cps(shapeArabicText('بـب')),
        'U+FE90 U+0640 U+FE91',
      );
    });
  });

  group('mixed direction runs', () {
    test('arabic label + latin name: colon stays with the label', () {
      final shaped = shapeArabicText('الكاشير: Ahmed');
      // Latin run first (visual left), then the colon, then the
      // shaped label glyphs: FEAE FEF4 FEB7 FE8E FEDC FEDF FE8D.
      expect(
        cps(shaped),
        'U+0020 U+0041 U+0068 U+006D U+0065 U+0064 U+003A '
        'U+FEAE U+FEF4 U+FEB7 U+FE8E U+FEDC U+FEDF U+FE8D',
      );
    });

    test('arabic label + invoice number: number keeps LTR order', () {
      final shaped = shapeArabicText('رقم الفاتورة INV-001');
      expect(shaped.startsWith(' INV-001'), isTrue);
      // The label glyphs follow, shaped (ة isolated FE93 first in
      // visual order = last letter of the phrase).
      expect(shaped.substring(' INV-001'.length).runes.first, 0xFE93);
    });

    test('arabic + arabic name after colon needs no latin run', () {
      final shaped = shapeArabicText('الكاشير: أحمد');
      // One Arabic run: name glyphs, space, colon, label glyphs.
      expect(
        cps(shaped),
        'U+FEAA U+FEE4 U+FEA3 U+FE83 '
        'U+0020 U+003A '
        'U+FEAE U+FEF4 U+FEB7 U+FE8E U+FEDC U+FEDF U+FE8D',
      );
    });

    test('brackets inside arabic are mirrored', () {
      final shaped = shapeArabicText('(كاش)');
      // ك initial FEDB, ا final FE8E, ش isolated FEB5 (alef joins
      // nothing forward); brackets exchange glyphs as they swap
      // sides -> visual: '(' FEB5 FE8E FEDB ')'.
      expect(
        cps(shaped),
        'U+0028 U+FEB5 U+FE8E U+FEDB U+0029',
      );
    });
  });
}
