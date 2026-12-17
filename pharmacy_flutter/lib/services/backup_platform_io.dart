import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3/sqlite3.dart';

import 'backup_platform_api.dart';

/// IO implementation (Windows/macOS/Linux/Android/iOS): real files via
/// `dart:io`, defaults via path_provider, and standalone validation
/// opens via package:sqlite3 (already a direct dependency — the same
/// library Drift uses underneath on this platform).
class IoBackupPlatform implements BackupPlatform {
  const IoBackupPlatform();

  @override
  bool get isSupported => true;

  @override
  Future<String> applicationDocumentsPath() async {
    final dir = await getApplicationDocumentsDirectory();
    return dir.path;
  }

  @override
  Future<bool> directoryExists(String path) => Directory(path).exists();

  @override
  Future<void> createDirectory(String path) async {
    await Directory(path).create(recursive: true);
  }

  @override
  Future<bool> fileExists(String path) => File(path).exists();

  @override
  Future<void> deleteFile(String path) async {
    final file = File(path);
    if (await file.exists()) {
      await file.delete();
    }
  }

  @override
  Future<void> renameFile(String from, String to) async {
    await File(from).rename(to);
  }

  @override
  Future<void> copyFile(String from, String to) async {
    await File(from).copy(to);
  }

  @override
  Future<int> fileSize(String path) => File(path).length();

  @override
  Future<List<BackupFileEntry>> listFiles(
    String dirPath,
    bool Function(String name) matches,
  ) async {
    final dir = Directory(dirPath);
    if (!await dir.exists()) return const [];
    final entries = <BackupFileEntry>[];
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = p.basename(entity.path);
      if (!matches(name)) continue;
      final stat = await entity.stat();
      entries.add(
        BackupFileEntry(
          path: entity.path,
          name: name,
          sizeBytes: stat.size,
          modifiedAtMs: stat.modified.millisecondsSinceEpoch,
        ),
      );
    }
    return entries;
  }

  @override
  Future<String?> readTextFile(String path) async {
    final file = File(path);
    if (!await file.exists()) return null;
    return file.readAsString();
  }

  @override
  Future<void> writeTextFile(String path, String contents) async {
    final file = File(path);
    final parent = file.parent;
    if (!await parent.exists()) {
      await parent.create(recursive: true);
    }
    await file.writeAsString(contents, flush: true);
  }

  @override
  Future<BackupValidationResult> validateDatabaseFile(
    String path, {
    required int expectedUserVersion,
    required Set<String> expectedTables,
  }) async {
    Database? db;
    try {
      // Read-only: validation can never modify the file it inspects.
      db = sqlite3.open(path, mode: OpenMode.readOnly);

      final integrityRows = db.select('PRAGMA integrity_check');
      final integrityOk =
          integrityRows.length == 1 &&
          integrityRows.single.values.single == 'ok';
      if (!integrityOk) {
        return BackupValidationResult(
          valid: false,
          integrityOk: false,
          userVersion: null,
          tableCount: 0,
          error:
              'integrity_check reported: '
              '${integrityRows.map((r) => r.values.single).join('; ')}',
        );
      }

      final version = db.select('PRAGMA user_version').single.values.single;
      final userVersion = version is int ? version : null;
      if (userVersion != expectedUserVersion) {
        return BackupValidationResult(
          valid: false,
          integrityOk: true,
          userVersion: userVersion,
          tableCount: 0,
          error:
              'Unexpected schema version $userVersion '
              '(expected $expectedUserVersion).',
        );
      }

      final tables = db
          .select(
            "SELECT name FROM sqlite_master WHERE type = 'table' "
            "AND name NOT LIKE 'sqlite_%'",
          )
          .map((row) => row['name'] as String)
          .toSet();
      final missing = expectedTables.difference(tables);
      if (missing.isNotEmpty) {
        return BackupValidationResult(
          valid: false,
          integrityOk: true,
          userVersion: userVersion,
          tableCount: tables.length,
          error: 'Missing tables: ${missing.join(', ')}.',
        );
      }

      return BackupValidationResult(
        valid: true,
        integrityOk: true,
        userVersion: userVersion,
        tableCount: tables.length,
      );
    } on Object catch (e) {
      // A corrupt or non-SQLite file is a validation failure, not a
      // crash: opening or reading it throws SqliteException.
      return BackupValidationResult.failure('Could not open database: $e');
    } finally {
      db?.dispose();
    }
  }

  @override
  Future<int?> countTableRows(String path, String table) async {
    Database? db;
    try {
      db = sqlite3.open(path, mode: OpenMode.readOnly);
      final rows = db.select('SELECT COUNT(*) AS c FROM "$table"');
      final count = rows.single['c'];
      return count is int ? count : null;
    } on Object {
      // Unopenable file or missing table: the restore flow treats a
      // null count as a failed probe, never as zero rows.
      return null;
    } finally {
      db?.dispose();
    }
  }
}

BackupPlatform createBackupPlatform() => const IoBackupPlatform();
