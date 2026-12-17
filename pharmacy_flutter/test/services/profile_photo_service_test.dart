import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' as drift;
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:pharmacy_flutter/core/errors/exceptions.dart';
import 'package:pharmacy_flutter/core/utils/password_hasher.dart';
import 'package:pharmacy_flutter/data/daos/audit_dao.dart';
import 'package:pharmacy_flutter/data/daos/auth_dao.dart';
import 'package:pharmacy_flutter/data/database/database.dart';
import 'package:pharmacy_flutter/domain/enums/app_enums.dart';
import 'package:pharmacy_flutter/services/profile_photo_service.dart';
import 'package:pharmacy_flutter/services/user_management_service.dart';

/// Feature C: profile-photo validation, storage, replacement,
/// removal, and the UserManagementService authorization around
/// them. Everything runs against temp directories and a disposable
/// in-memory database — no real user photo is ever touched.
void main() {
  late Directory tempDir;
  late Directory docsDir;
  late Directory incomingDir;
  late ProfilePhotoService photoService;

  /// A minimal PNG the header parser accepts: the 8-byte signature
  /// plus an IHDR chunk carrying the dimensions (the service reads
  /// headers only; it never decodes pixels).
  Uint8List pngBytes(int width, int height) {
    final bytes = BytesBuilder()
      ..add([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A])
      ..add([0x00, 0x00, 0x00, 0x0D])
      ..add('IHDR'.codeUnits)
      ..add([
        (width >> 24) & 0xFF,
        (width >> 16) & 0xFF,
        (width >> 8) & 0xFF,
        width & 0xFF,
        (height >> 24) & 0xFF,
        (height >> 16) & 0xFF,
        (height >> 8) & 0xFF,
        height & 0xFF,
      ])
      ..add([0x08, 0x06, 0x00, 0x00, 0x00]);
    return bytes.toBytes();
  }

  /// A minimal JPEG: SOI, one APP0 segment, then SOF0 with the
  /// dimensions — all the header scanner needs.
  Uint8List jpegBytes(int width, int height) {
    return Uint8List.fromList([
      0xFF, 0xD8, // SOI
      0xFF, 0xE0, 0x00, 0x10, // APP0, length 16
      ...List.filled(14, 0),
      0xFF, 0xC0, 0x00, 0x11, // SOF0, length 17
      0x08, // precision
      (height >> 8) & 0xFF, height & 0xFF,
      (width >> 8) & 0xFF, width & 0xFF,
      0x03, // components
      ...List.filled(9, 0),
    ]);
  }

  Future<String> incoming(String name, List<int> bytes) async {
    final file = File(p.join(incomingDir.path, name));
    await file.writeAsBytes(bytes);
    return file.path;
  }

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('pharmacare-photo-');
    docsDir = Directory(p.join(tempDir.path, 'docs'));
    incomingDir = Directory(p.join(tempDir.path, 'incoming'));
    await docsDir.create(recursive: true);
    await incomingDir.create(recursive: true);
    photoService = ProfilePhotoService(
      documentsDirProvider: () async => docsDir,
    );
  });

  tearDown(() async {
    if (await tempDir.exists()) await tempDir.delete(recursive: true);
  });

  group('validation and storage', () {
    test('a valid PNG is stored under profile_photos/<userId>.png '
        'and resolves from a NEW service instance (restart)', () async {
      final source = await incoming('avatar.png', pngBytes(200, 200));
      final relative = await photoService.storePhoto(
        userId: 'user-1',
        sourcePath: source,
      );
      expect(relative, 'profile_photos/user-1.png');
      final stored = File(p.join(docsDir.path, relative));
      expect(await stored.exists(), isTrue);

      // A fresh instance (the "restarted app") resolves the same
      // stored relative path to the same file.
      final restarted = ProfilePhotoService(
        documentsDirProvider: () async => docsDir,
      );
      final resolved = await restarted.resolveExistingFile(relative);
      expect(resolved, isNotNull);
      expect(resolved!.path, stored.path);
    });

    test('a valid JPEG (.jpeg) is normalized to .jpg', () async {
      final source = await incoming('photo.jpeg', jpegBytes(640, 480));
      final validated = await photoService.validatePhoto(source);
      expect(validated.extension, 'jpg');
      expect(validated.width, 640);
      expect(validated.height, 480);
      final relative = await photoService.storePhoto(
        userId: 'user-2',
        sourcePath: source,
      );
      expect(relative, 'profile_photos/user-2.jpg');
    });

    test('bad magic bytes are rejected as corrupt', () async {
      final source = await incoming('fake.png', 'not an image'.codeUnits);
      await expectLater(
        photoService.storePhoto(userId: 'user-1', sourcePath: source),
        throwsA(
          isA<ProfilePhotoException>().having(
            (e) => e.code,
            'code',
            'photoCorrupt',
          ),
        ),
      );
    });

    test('an unsupported extension is rejected even with image '
        'bytes', () async {
      final source = await incoming('anim.gif', pngBytes(100, 100));
      await expectLater(
        photoService.storePhoto(userId: 'user-1', sourcePath: source),
        throwsA(
          isA<ProfilePhotoException>().having(
            (e) => e.code,
            'code',
            'photoUnsupportedFormat',
          ),
        ),
      );
    });

    test('a photo over 2 MiB is rejected', () async {
      final big = pngBytes(100, 100).toList()
        ..addAll(List.filled(ProfilePhotoService.maxPhotoBytes, 0));
      final source = await incoming('big.png', big);
      await expectLater(
        photoService.storePhoto(userId: 'user-1', sourcePath: source),
        throwsA(
          isA<ProfilePhotoException>().having(
            (e) => e.code,
            'code',
            'photoTooLarge',
          ),
        ),
      );
    });

    test('out-of-range dimensions are rejected', () async {
      final tiny = await incoming('tiny.png', pngBytes(8, 8));
      await expectLater(
        photoService.storePhoto(userId: 'user-1', sourcePath: tiny),
        throwsA(
          isA<ProfilePhotoException>().having(
            (e) => e.code,
            'code',
            'photoBadDimensions',
          ),
        ),
      );
      final huge = await incoming('huge.jpg', jpegBytes(5000, 100));
      await expectLater(
        photoService.storePhoto(userId: 'user-1', sourcePath: huge),
        throwsA(
          isA<ProfilePhotoException>().having(
            (e) => e.code,
            'code',
            'photoBadDimensions',
          ),
        ),
      );
    });

    test('a truncated JPEG is rejected as corrupt', () async {
      final source = await incoming('truncated.jpg', [
        0xFF,
        0xD8,
        0xFF,
        0xE0,
        0x00,
      ]);
      await expectLater(
        photoService.storePhoto(userId: 'user-1', sourcePath: source),
        throwsA(isA<ProfilePhotoException>()),
      );
    });

    test('replacing a photo with a different format deletes the '
        'old file', () async {
      final png = await incoming('first.png', pngBytes(120, 120));
      final first = await photoService.storePhoto(
        userId: 'user-3',
        sourcePath: png,
      );
      final jpg = await incoming('second.jpg', jpegBytes(120, 120));
      final second = await photoService.storePhoto(
        userId: 'user-3',
        sourcePath: jpg,
        previousRelativePath: first,
      );
      expect(second, 'profile_photos/user-3.jpg');
      expect(await File(p.join(docsDir.path, first)).exists(), isFalse);
      expect(await File(p.join(docsDir.path, second)).exists(), isTrue);
    });
  });

  group('UserManagementService integration', () {
    late AppDatabase db;
    late UserManagementService service;
    const pharmacyId = 'ph-photo';
    const adminId = 'user-admin';
    const pharmacistId = 'user-pharm';
    const otherPharmacistId = 'user-pharm-2';

    setUp(() async {
      db = AppDatabase(NativeDatabase.memory());
      final authDao = AuthDao(db);
      service = UserManagementService(
        db,
        authDao,
        AuditDao(db),
        const BcryptPasswordHasher(),
        photoService,
      );
      await authDao.insertPharmacy(
        const PharmaciesCompanion(
          id: drift.Value(pharmacyId),
          name: drift.Value('Photo Pharmacy'),
        ),
      );
      final adminRole = await authDao.insertRole(
        RolesCompanion(
          id: drift.Value('role-admin'),
          name: const drift.Value(RoleName.admin),
        ),
      );
      final pharmacistRole = await authDao.insertRole(
        RolesCompanion(
          id: drift.Value('role-pharm'),
          name: const drift.Value(RoleName.pharmacist),
        ),
      );
      Future<void> seed(String id, Role role) => authDao.insertUser(
        UsersCompanion(
          id: drift.Value(id),
          pharmacyId: const drift.Value(pharmacyId),
          roleId: drift.Value(role.id),
          name: drift.Value(id),
          username: drift.Value(id),
          passwordHash: const drift.Value('hash'),
        ),
      );
      await seed(adminId, adminRole);
      await seed(pharmacistId, pharmacistRole);
      await seed(otherPharmacistId, pharmacistRole);
    });

    tearDown(() async {
      await db.close();
    });

    test('admin sets a user photo: column stored, file on disk, '
        'audit event written', () async {
      final source = await incoming('team.png', pngBytes(300, 300));
      final updated = await service.setUserPhoto(
        actorId: adminId,
        targetUserId: pharmacistId,
        sourcePath: source,
      );
      expect(updated.avatarPath, 'profile_photos/$pharmacistId.png');
      expect(
        await File(p.join(docsDir.path, updated.avatarPath!)).exists(),
        isTrue,
      );
      final events = await (db.select(
        db.auditLogs,
      )..where((t) => t.action.equals('user.photo_updated'))).get();
      expect(events, hasLength(1));
      expect(events.single.oldValues, isNull);
      expect(events.single.newValues, isNull);
    });

    test('a user sets their OWN photo without admin rights', () async {
      final source = await incoming('me.jpg', jpegBytes(200, 200));
      final updated = await service.setUserPhoto(
        actorId: pharmacistId,
        targetUserId: pharmacistId,
        sourcePath: source,
      );
      expect(updated.avatarPath, 'profile_photos/$pharmacistId.jpg');
    });

    test('a non-admin cannot set ANOTHER user\'s photo', () async {
      final source = await incoming('sneaky.png', pngBytes(200, 200));
      await expectLater(
        service.setUserPhoto(
          actorId: otherPharmacistId,
          targetUserId: pharmacistId,
          sourcePath: source,
        ),
        throwsA(isA<AuthorizationException>()),
      );
      final users = await service.listUsers(adminId);
      final target = users.firstWhere((u) => u.id == pharmacistId);
      expect(target.avatarPath, isNull);
    });

    test('remove clears the column and deletes the file', () async {
      final source = await incoming('gone.png', pngBytes(200, 200));
      final withPhoto = await service.setUserPhoto(
        actorId: adminId,
        targetUserId: pharmacistId,
        sourcePath: source,
      );
      final storedFile = File(p.join(docsDir.path, withPhoto.avatarPath!));
      expect(await storedFile.exists(), isTrue);

      final removed = await service.removeUserPhoto(
        actorId: adminId,
        targetUserId: pharmacistId,
      );
      expect(removed.avatarPath, isNull);
      expect(await storedFile.exists(), isFalse);
      final events = await (db.select(
        db.auditLogs,
      )..where((t) => t.action.equals('user.photo_removed'))).get();
      expect(events, hasLength(1));
    });

    test('an invalid photo is rejected and stores nothing', () async {
      final source = await incoming('bad.png', 'garbage'.codeUnits);
      await expectLater(
        service.setUserPhoto(
          actorId: adminId,
          targetUserId: pharmacistId,
          sourcePath: source,
        ),
        throwsA(isA<ProfilePhotoException>()),
      );
      final users = await service.listUsers(adminId);
      expect(users.firstWhere((u) => u.id == pharmacistId).avatarPath, isNull);
      final photosDir = Directory(p.join(docsDir.path, 'profile_photos'));
      expect(
        await photosDir.exists() && await photosDir.list().length > 0,
        isFalse,
      );
    });
  });
}
