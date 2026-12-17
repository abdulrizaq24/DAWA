import '../core/errors/exceptions.dart';
import 'backup_platform_api.dart';

/// Unsupported-platform implementation: backups need a real database
/// file on disk, which web (WASM/IndexedDB VFS) and unknown platforms
/// do not have. Every operation fails explicitly and honestly instead
/// of pretending to back anything up.
class UnsupportedBackupPlatform implements BackupPlatform {
  const UnsupportedBackupPlatform();

  static const String _message =
      'Database backups are not supported on this platform. '
      'Use the desktop application to back up the database.';

  @override
  bool get isSupported => false;

  Never _unsupported() => throw const BackupException(_message);

  @override
  Future<String> applicationDocumentsPath() async => _unsupported();

  @override
  Future<bool> directoryExists(String path) async => _unsupported();

  @override
  Future<void> createDirectory(String path) async => _unsupported();

  @override
  Future<bool> fileExists(String path) async => _unsupported();

  @override
  Future<void> deleteFile(String path) async => _unsupported();

  @override
  Future<void> renameFile(String from, String to) async => _unsupported();

  @override
  Future<void> copyFile(String from, String to) async => _unsupported();

  @override
  Future<int> fileSize(String path) async => _unsupported();

  @override
  Future<List<BackupFileEntry>> listFiles(
    String dirPath,
    bool Function(String name) matches,
  ) async => _unsupported();

  @override
  Future<String?> readTextFile(String path) async => _unsupported();

  @override
  Future<void> writeTextFile(String path, String contents) async =>
      _unsupported();

  @override
  Future<BackupValidationResult> validateDatabaseFile(
    String path, {
    required int expectedUserVersion,
    required Set<String> expectedTables,
  }) async => _unsupported();

  @override
  Future<int?> countTableRows(String path, String table) async =>
      _unsupported();
}

BackupPlatform createBackupPlatform() => const UnsupportedBackupPlatform();
