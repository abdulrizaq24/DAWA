import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/uuid_generator.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/authorization_service.dart';
import 'package:pharmacy_flutter/services/language_preference_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Completion Phase B: per-user language preferences in
/// shared_preferences — device-local, keyed per user, never stored
/// in the pharmacy profile. Only en/ar are supported; anything else
/// normalizes to English. The authorized write path
/// (setOwnLanguage) requires a resolved, ACTIVE actor when an
/// AuthorizationService is wired in.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('storage behavior (no authz wired)', () {
    late LanguagePreferenceService service;

    setUp(() {
      SharedPreferences.setMockInitialValues({});
      service = LanguagePreferenceService();
    });

    test('defaults to English when nothing is stored', () async {
      expect((await service.loadLastUsed()).languageCode, 'en');
      expect((await service.loadForUser('user-1')).languageCode, 'en');
    });

    test('two users keep independent locales', () async {
      await service.saveForUser('user-a', const Locale('ar'));
      await service.saveForUser('user-b', const Locale('en'));
      expect((await service.loadForUser('user-a')).languageCode, 'ar');
      expect((await service.loadForUser('user-b')).languageCode, 'en');
    });

    test('saving a user locale also updates lastUsed', () async {
      await service.saveForUser('user-a', const Locale('ar'));
      expect((await service.loadLastUsed()).languageCode, 'ar');
      await service.saveForUser('user-b', const Locale('en'));
      expect((await service.loadLastUsed()).languageCode, 'en');
      // ... while the other user's own preference is untouched.
      expect((await service.loadForUser('user-a')).languageCode, 'ar');
    });

    test('a user without a stored locale falls back to lastUsed', () async {
      SharedPreferences.setMockInitialValues({'locale.lastUsed': 'ar'});
      expect((await service.loadForUser('new-user')).languageCode, 'ar');
    });

    test("an invalid stored value ('xx') reads back as English", () async {
      SharedPreferences.setMockInitialValues({
        'locale.lastUsed': 'xx',
        'locale.user.user-1': 'xx',
      });
      expect((await service.loadLastUsed()).languageCode, 'en');
      expect((await service.loadForUser('user-1')).languageCode, 'en');
    });

    test('an unsupported locale write is normalized to English', () async {
      await service.saveForUser('user-1', const Locale('fr'));
      expect((await service.loadForUser('user-1')).languageCode, 'en');
      expect((await service.loadLastUsed()).languageCode, 'en');
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('locale.user.user-1'), 'en');
    });
  });

  group('authorized writes (authz wired)', () {
    late AppDatabase db;
    late LanguagePreferenceService service;

    final pharmacyId = UuidGenerator.v4();
    final activeId = UuidGenerator.v4();
    final inactiveId = UuidGenerator.v4();

    setUp(() async {
      SharedPreferences.setMockInitialValues({});
      db = AppDatabase(NativeDatabase.memory());
      final authDao = AuthDao(db);
      service = LanguagePreferenceService(
        authz: AuthorizationService(authDao),
      );

      await authDao.insertPharmacy(
        PharmaciesCompanion(
          id: drift.Value(pharmacyId),
          name: const drift.Value('Language Pharmacy'),
        ),
      );
      final role = await authDao.insertRole(
        RolesCompanion(
          id: drift.Value(UuidGenerator.v4()),
          name: const drift.Value(RoleName.pharmacist),
        ),
      );
      Future<void> seedUser(String id, String username, {bool active = true}) {
        return authDao.insertUser(
          UsersCompanion(
            id: drift.Value(id),
            pharmacyId: drift.Value(pharmacyId),
            roleId: drift.Value(role.id),
            name: drift.Value(username),
            username: drift.Value(username),
            passwordHash: const drift.Value('hash'),
            isActive: drift.Value(active),
          ),
        );
      }

      await seedUser(activeId, 'active-user');
      await seedUser(inactiveId, 'inactive-user', active: false);
    });

    tearDown(() async {
      await db.close();
    });

    test('an active user (either role) can set their own language', () async {
      await service.setOwnLanguage(
        actorId: activeId,
        locale: const Locale('ar'),
      );
      expect((await service.loadForUser(activeId)).languageCode, 'ar');
      expect((await service.loadLastUsed()).languageCode, 'ar');
    });

    test('an unknown actor is rejected and nothing is written', () async {
      final unknown = UuidGenerator.v4();
      await expectLater(
        service.setOwnLanguage(
          actorId: unknown,
          locale: const Locale('ar'),
        ),
        throwsA(isA<AuthorizationException>()),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('locale.user.$unknown'), isNull);
      expect(prefs.getString('locale.lastUsed'), isNull);
    });

    test('an inactive actor is rejected and nothing is written', () async {
      await expectLater(
        service.setOwnLanguage(
          actorId: inactiveId,
          locale: const Locale('ar'),
        ),
        throwsA(isA<AuthorizationException>()),
      );
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString('locale.user.$inactiveId'), isNull);
    });
  });
}
