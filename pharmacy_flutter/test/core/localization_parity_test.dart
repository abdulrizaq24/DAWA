import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/localization/app_localizations.dart';

/// Phase E6 (findings E-1/E-2): the EN and AR key sets must be
/// identical, and no key may resolve to itself through `t()`'s
/// fallback chain (AR → EN → raw key), which previously let missing
/// Arabic translations ship silently.
///
/// The test iterates the live maps via
/// [AppLocalizations.keySetFor], never a hardcoded key list, so any
/// future key added to one locale only fails here automatically.
void main() {
  final enKeys = AppLocalizations.keySetFor('en');
  final arKeys = AppLocalizations.keySetFor('ar');
  final en = AppLocalizations(const Locale('en'));
  final ar = AppLocalizations(const Locale('ar'));

  test('both locale maps are populated', () {
    expect(enKeys, isNotEmpty);
    expect(arKeys, isNotEmpty);
  });

  test('every English key exists in Arabic', () {
    expect(enKeys.difference(arKeys), isEmpty);
  });

  test('every Arabic key exists in English', () {
    expect(arKeys.difference(enKeys), isEmpty);
  });

  test('no key resolves to its raw key or an empty string', () {
    // A key whose legitimate value equals its key would need an
    // explicit exemption here; at Phase E6 there are none (verified:
    // zero keys in either map have value == key).
    for (final key in enKeys) {
      expect(
        en.t(key),
        isNot(key),
        reason: 'EN value for "$key" must not be the raw key',
      );
      expect(
        en.t(key).trim(),
        isNotEmpty,
        reason: 'EN value for "$key" must not be empty',
      );
      expect(
        ar.t(key),
        isNot(key),
        reason: 'AR value for "$key" must not be the raw key',
      );
      expect(
        ar.t(key).trim(),
        isNotEmpty,
        reason: 'AR value for "$key" must not be empty',
      );
    }
  });
}
