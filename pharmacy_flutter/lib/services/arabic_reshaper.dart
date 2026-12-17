/// Arabic shaping for the receipt PDF (Phase E7, finding B-6).
///
/// The `pdf` package renders text by mapping each codepoint through
/// the font's cmap: it performs NO Arabic contextual shaping (no
/// GSUB) and NO bidirectional reordering. Handing it a logical-order
/// Arabic string therefore produces isolated, left-to-right letters
/// — unreadable. Real Arabic renderers (HarfBuzz and friends) do two
/// things the package does not:
///
/// 1. **Shaping** — replace each letter by the presentation form
///    (isolated / initial / medial / final) its neighbours demand,
///    including the lam-alef ligatures.
/// 2. **Visual ordering** — emit the glyphs in the order they are
///    read on the page (right-to-left for Arabic runs), so a plain
///    LTR renderer draws the line correctly.
///
/// [shapeArabicText] performs both steps, in-tree, with no added
/// dependency, and returns a string an LTR renderer can draw as-is
/// with a font that covers the Arabic Presentation Forms-B block
/// (the bundled Amiri asset — coverage verified against its cmap).
///
/// Scope and limits (deliberate):
/// - Applied ONLY at PDF-build time to receipt strings; stored data
///   and UI strings are never reshaped (Flutter shapes Arabic
///   properly on screen).
/// - Latin letters, digits (ASCII and Arabic-Indic), and numeric
///   punctuation keep their logical order: numbers on a receipt are
///   read left-to-right even inside an Arabic line.
/// - Weak characters (spaces, `:`, brackets, …) attach to the
///   preceding strong run; brackets inside an Arabic run are
///   mirrored, as bidi requires.
/// - Diacritics (harakat) are transparent for joining and travel
///   with the letter they follow.
/// - Letters outside the mapped table (rare regional letters) pass
///   through unshaped — the font still draws them, unjoined — while
///   their neighbours shape around them as dual-joining.
library;

/// How a letter connects to its neighbours.
enum _Join { none, right, dual }

class _Forms {
  final int isolated;
  final int finalForm;
  final int initial;
  final int medial;
  final _Join join;

  const _Forms(
    this.isolated,
    this.finalForm,
    this.join, {
    this.initial = -1,
    this.medial = -1,
  });
}

/// Base letter -> presentation forms (Arabic Presentation Forms-B).
/// Right-joining letters (alefs, dal, ra, waw, …) have no initial or
/// medial form: they connect from the preceding letter only.
const Map<int, _Forms> _letters = {
  0x0621: _Forms(0xFE80, 0xFE80, _Join.none), // ء hamza
  0x0622: _Forms(0xFE81, 0xFE82, _Join.right), // آ
  0x0623: _Forms(0xFE83, 0xFE84, _Join.right), // أ
  0x0624: _Forms(0xFE85, 0xFE86, _Join.right), // ؤ
  0x0625: _Forms(0xFE87, 0xFE88, _Join.right), // إ
  0x0626: _Forms(0xFE89, 0xFE8A, _Join.dual, initial: 0xFE8B, medial: 0xFE8C), // ئ
  0x0627: _Forms(0xFE8D, 0xFE8E, _Join.right), // ا
  0x0628: _Forms(0xFE8F, 0xFE90, _Join.dual, initial: 0xFE91, medial: 0xFE92), // ب
  0x0629: _Forms(0xFE93, 0xFE94, _Join.right), // ة
  0x062A: _Forms(0xFE95, 0xFE96, _Join.dual, initial: 0xFE97, medial: 0xFE98), // ت
  0x062B: _Forms(0xFE99, 0xFE9A, _Join.dual, initial: 0xFE9B, medial: 0xFE9C), // ث
  0x062C: _Forms(0xFE9D, 0xFE9E, _Join.dual, initial: 0xFE9F, medial: 0xFEA0), // ج
  0x062D: _Forms(0xFEA1, 0xFEA2, _Join.dual, initial: 0xFEA3, medial: 0xFEA4), // ح
  0x062E: _Forms(0xFEA5, 0xFEA6, _Join.dual, initial: 0xFEA7, medial: 0xFEA8), // خ
  0x062F: _Forms(0xFEA9, 0xFEAA, _Join.right), // د
  0x0630: _Forms(0xFEAB, 0xFEAC, _Join.right), // ذ
  0x0631: _Forms(0xFEAD, 0xFEAE, _Join.right), // ر
  0x0632: _Forms(0xFEAF, 0xFEB0, _Join.right), // ز
  0x0633: _Forms(0xFEB1, 0xFEB2, _Join.dual, initial: 0xFEB3, medial: 0xFEB4), // س
  0x0634: _Forms(0xFEB5, 0xFEB6, _Join.dual, initial: 0xFEB7, medial: 0xFEB8), // ش
  0x0635: _Forms(0xFEB9, 0xFEBA, _Join.dual, initial: 0xFEBB, medial: 0xFEBC), // ص
  0x0636: _Forms(0xFEBD, 0xFEBE, _Join.dual, initial: 0xFEBF, medial: 0xFEC0), // ض
  0x0637: _Forms(0xFEC1, 0xFEC2, _Join.dual, initial: 0xFEC3, medial: 0xFEC4), // ط
  0x0638: _Forms(0xFEC5, 0xFEC6, _Join.dual, initial: 0xFEC7, medial: 0xFEC8), // ظ
  0x0639: _Forms(0xFEC9, 0xFECA, _Join.dual, initial: 0xFECB, medial: 0xFECC), // ع
  0x063A: _Forms(0xFECD, 0xFECE, _Join.dual, initial: 0xFECF, medial: 0xFED0), // غ
  0x0641: _Forms(0xFED1, 0xFED2, _Join.dual, initial: 0xFED3, medial: 0xFED4), // ف
  0x0642: _Forms(0xFED5, 0xFED6, _Join.dual, initial: 0xFED7, medial: 0xFED8), // ق
  0x0643: _Forms(0xFED9, 0xFEDA, _Join.dual, initial: 0xFEDB, medial: 0xFEDC), // ك
  0x0644: _Forms(0xFEDD, 0xFEDE, _Join.dual, initial: 0xFEDF, medial: 0xFEE0), // ل
  0x0645: _Forms(0xFEE1, 0xFEE2, _Join.dual, initial: 0xFEE3, medial: 0xFEE4), // م
  0x0646: _Forms(0xFEE5, 0xFEE6, _Join.dual, initial: 0xFEE7, medial: 0xFEE8), // ن
  0x0647: _Forms(0xFEE9, 0xFEEA, _Join.dual, initial: 0xFEEB, medial: 0xFEEC), // ه
  0x0648: _Forms(0xFEED, 0xFEEE, _Join.right), // و
  0x0649: _Forms(0xFEEF, 0xFEF0, _Join.right), // ى
  0x064A: _Forms(0xFEF1, 0xFEF2, _Join.dual, initial: 0xFEF3, medial: 0xFEF4), // ي
};

/// Lam-alef ligatures: (isolated, final) by the alef variant that
/// follows U+0644 (lam).
const Map<int, (int, int)> _lamAlef = {
  0x0627: (0xFEF5, 0xFEF6), // لا
  0x0623: (0xFEF7, 0xFEF8), // لأ
  0x0625: (0xFEF9, 0xFEFA), // لإ
  0x0622: (0xFEFB, 0xFEFC), // لآ
};

const int _tatweel = 0x0640;
const int _lam = 0x0644;

bool _isDiacritic(int cp) =>
    (cp >= 0x064B && cp <= 0x0655) || cp == 0x0670;

bool _isArabicDigit(int cp) =>
    (cp >= 0x0660 && cp <= 0x0669) || (cp >= 0x06F0 && cp <= 0x06F9);

bool _isArabicLetter(int cp) =>
    _letters.containsKey(cp) ||
    cp == _tatweel ||
    (cp >= 0x0620 && cp <= 0x064A) ||
    (cp >= 0x066E && cp <= 0x06FF && !_isArabicDigit(cp)) ||
    (cp >= 0xFB50 && cp <= 0xFDFF) ||
    (cp >= 0xFE70 && cp <= 0xFEFF);

bool _joinsBackward(_Forms? f, int cp) {
  if (cp == _tatweel) return true;
  if (f != null) return f.join != _Join.none;
  // Unmapped Arabic letter: assume it can be joined to.
  return _isArabicLetter(cp);
}

bool _joinsForward(_Forms? f, int cp) {
  if (cp == _tatweel) return true;
  if (f != null) return f.join == _Join.dual;
  return _isArabicLetter(cp);
}

class _Cluster {
  String glyphs;
  final bool arabic;
  _Cluster(this.glyphs, this.arabic);
}

/// Shapes [input] (logical order) into visual order for an LTR
/// renderer; see the library comment. Strings without Arabic letters
/// are returned unchanged.
String shapeArabicText(String input) {
  final runes = input.runes.toList();
  if (!runes.any(_isArabicLetter)) return input;

  // --- Pass 1: shape into glyph clusters, logical order. ---------
  final clusters = <_Cluster>[];

  /// The joining class of the letter at logical index [i], or null
  /// when it is not a joinable letter (non-letter, diacritic…).
  /// Diacritics are skipped by the callers via index walking.
  int? letterIndexAfter(int i) {
    var j = i + 1;
    while (j < runes.length && _isDiacritic(runes[j])) {
      j++;
    }
    return j < runes.length ? j : null;
  }

  int? letterIndexBefore(int i) {
    var j = i - 1;
    while (j >= 0 && _isDiacritic(runes[j])) {
      j--;
    }
    return j >= 0 ? j : null;
  }

  bool joinsToPrevious(int i) {
    final prev = letterIndexBefore(i);
    if (prev == null) return false;
    final prevCp = runes[prev];
    if (!_isArabicLetter(prevCp)) return false;
    final curCp = runes[i];
    return _joinsForward(_letters[prevCp], prevCp) &&
        _joinsBackward(_letters[curCp], curCp);
  }

  bool joinsToNext(int i) {
    final next = letterIndexAfter(i);
    if (next == null) return false;
    final nextCp = runes[next];
    if (!_isArabicLetter(nextCp)) return false;
    final curCp = runes[i];
    return _joinsForward(_letters[curCp], curCp) &&
        _joinsBackward(_letters[nextCp], nextCp);
  }

  var i = 0;
  while (i < runes.length) {
    final cp = runes[i];

    if (_isDiacritic(cp)) {
      // Travels with the preceding letter cluster; a string that
      // somehow starts with a mark keeps it as its own cluster.
      if (clusters.isNotEmpty && clusters.last.arabic) {
        clusters.last.glyphs += String.fromCharCode(cp);
      } else {
        clusters.add(_Cluster(String.fromCharCode(cp), false));
      }
      i++;
      continue;
    }

    // Lam-alef ligature.
    if (cp == _lam &&
        i + 1 < runes.length &&
        _lamAlef.containsKey(runes[i + 1])) {
      final (isolated, finalForm) = _lamAlef[runes[i + 1]]!;
      final form = joinsToPrevious(i) ? finalForm : isolated;
      clusters.add(_Cluster(String.fromCharCode(form), true));
      i += 2;
      continue;
    }

    final forms = _letters[cp];
    if (forms != null || cp == _tatweel) {
      final prev = joinsToPrevious(i);
      final next = joinsToNext(i);
      final int glyph;
      if (cp == _tatweel) {
        glyph = _tatweel;
      } else if (forms!.join == _Join.dual) {
        glyph = prev && next
            ? forms.medial
            : prev
            ? forms.finalForm
            : next
            ? forms.initial
            : forms.isolated;
      } else if (forms.join == _Join.right) {
        glyph = prev ? forms.finalForm : forms.isolated;
      } else {
        glyph = forms.isolated; // hamza: never joins
      }
      clusters.add(_Cluster(String.fromCharCode(glyph), true));
      i++;
      continue;
    }

    if (_isArabicLetter(cp)) {
      // Unmapped Arabic letter: draw the base glyph unjoined.
      clusters.add(_Cluster(String.fromCharCode(cp), true));
      i++;
      continue;
    }

    clusters.add(_Cluster(String.fromCharCode(cp), false));
    i++;
  }

  // --- Pass 2: visual ordering (bidi-lite). ----------------------
  // Classify clusters: A = Arabic, L = Latin/digit (LTR content),
  // W = weak (spaces, punctuation) — weak clusters attach to the
  // preceding strong run; leading weak clusters attach forward.
  final runs = <({bool arabic, List<_Cluster> items})>[];
  bool? pendingArabic;
  final pendingWeak = <_Cluster>[];

  bool isWeak(_Cluster c) {
    if (c.arabic) return false;
    final cp = c.glyphs.runes.first;
    // Arabic punctuation (، ؛ ؟ …) is weak, like spaces and colons.
    if (cp >= 0x0600 && cp <= 0x061F) return true;
    final isLetterOrDigit =
        (cp >= 0x30 && cp <= 0x39) ||
        (cp >= 0x41 && cp <= 0x5A) ||
        (cp >= 0x61 && cp <= 0x7A) ||
        cp > 0x7F && !_isArabicLetter(cp) ||
        _isArabicDigit(cp);
    return !isLetterOrDigit;
  }

  for (final cluster in clusters) {
    if (isWeak(cluster)) {
      pendingWeak.add(cluster);
      continue;
    }
    if (pendingArabic == true && !cluster.arabic) {
      // Arabic -> Latin boundary: label punctuation that directly
      // follows the Arabic phrase (the ':' in 'الكاشير: Ahmed')
      // belongs to the Arabic run; the remaining weak clusters
      // (spaces) lead the Latin run.
      final colons = pendingWeak
          .where((c) => c.glyphs == ':')
          .toList();
      if (colons.isNotEmpty) {
        runs.last.items.addAll(colons);
        pendingWeak.removeWhere((c) => c.glyphs == ':');
      }
    }
    if (pendingArabic == null) {
      // First strong run: pending weak clusters lead into it.
      runs.add((arabic: cluster.arabic, items: [...pendingWeak, cluster]));
    } else if (pendingArabic == cluster.arabic) {
      runs.last.items.addAll([...pendingWeak, cluster]);
    } else {
      runs.add((arabic: cluster.arabic, items: [...pendingWeak, cluster]));
    }
    pendingArabic = cluster.arabic;
    pendingWeak.clear();
  }
  if (pendingWeak.isNotEmpty) {
    if (runs.isEmpty) {
      return input; // Only weak content after all (defensive).
    }
    runs.last.items.addAll(pendingWeak);
  }

  const bracketMirror = {
    0x28: 0x29, // ( )
    0x29: 0x28,
    0x5B: 0x5D, // [ ]
    0x5D: 0x5B,
    0x7B: 0x7D, // { }
    0x7D: 0x7B,
  };

  final out = StringBuffer();
  for (final run in runs.reversed) {
    if (run.arabic) {
      for (final cluster in run.items.reversed) {
        var glyphs = cluster.glyphs;
        // Brackets inside an Arabic run are drawn with their
        // mirrored glyph, as bidi requires.
        if (glyphs.length == 1 &&
            bracketMirror.containsKey(glyphs.runes.first)) {
          glyphs = String.fromCharCode(bracketMirror[glyphs.runes.first]!);
        }
        out.write(glyphs);
      }
    } else {
      for (final cluster in run.items) {
        out.write(cluster.glyphs);
      }
    }
  }
  return out.toString();
}
