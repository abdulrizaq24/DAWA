/// Platform abstraction for the file/SQLite operations the backup
/// service needs (Milestone C-1).
///
/// The production implementation is selected by conditional import in
/// `backup_platform.dart`, following the same pattern as the database
/// connection (`connection.dart`): IO platforms get real `dart:io`
/// behaviour; web and unsupported platforms get an implementation whose
/// operations fail explicitly, because a browser VFS has no database
/// file to back up.
library;

/// One file discovered while scanning a directory.
class BackupFileEntry {
  final String path;
  final String name;
  final int sizeBytes;
  final int modifiedAtMs;

  const BackupFileEntry({
    required this.path,
    required this.name,
    required this.sizeBytes,
    required this.modifiedAtMs,
  });
}

/// Outcome of validating a standalone SQLite database file.
class BackupValidationResult {
  /// True only when every check passed.
  final bool valid;

  /// True when `PRAGMA integrity_check` returned exactly `ok`.
  final bool integrityOk;

  /// `PRAGMA user_version` of the file, when it could be read.
  final int? userVersion;

  /// How many tables the file contains.
  final int tableCount;

  /// Human-readable failure description when [valid] is false.
  final String? error;

  const BackupValidationResult({
    required this.valid,
    required this.integrityOk,
    required this.userVersion,
    required this.tableCount,
    this.error,
  });

  const BackupValidationResult.failure(this.error)
    : valid = false,
      integrityOk = false,
      userVersion = null,
      tableCount = 0;
}

/// File and raw-SQLite operations used by `BackupService` and
/// `BackupConfigStore`. Implementations must throw [BackupException]
/// (from `core/errors/exceptions.dart`) for platform-level failures the
/// caller is expected to surface, and ordinary IO exceptions otherwise;
/// `BackupService` normalizes both into `BackupException`.
abstract class BackupPlatform {
  /// Whether database backups are supported on this platform at all.
  bool get isSupported;

  /// The application documents directory (path_provider). Backup
  /// defaults and the backup config file live under it.
  Future<String> applicationDocumentsPath();

  Future<bool> directoryExists(String path);

  /// Creates [path] and any missing parents. Throws if it cannot.
  Future<void> createDirectory(String path);

  Future<bool> fileExists(String path);

  Future<void> deleteFile(String path);

  Future<void> renameFile(String from, String to);

  /// Copies the file at [from] to [to] (which must not be open
  /// elsewhere). Used by the restore swap (Milestone C-2): the chosen
  /// backup is copied into the database directory, never moved, so
  /// the backup folder always keeps its own intact copy.
  Future<void> copyFile(String from, String to);

  Future<int> fileSize(String path);

  /// Lists files directly inside [dirPath] whose name satisfies
  /// [matches]. Returns an empty list when the directory is missing.
  Future<List<BackupFileEntry>> listFiles(
    String dirPath,
    bool Function(String name) matches,
  );

  /// File contents, or null when the file does not exist.
  Future<String?> readTextFile(String path);

  Future<void> writeTextFile(String path, String contents);

  /// Opens the SQLite file at [path] read-only (never modifies it) and
  /// checks: `PRAGMA integrity_check` is `ok`, `PRAGMA user_version`
  /// equals [expectedUserVersion], and every name in [expectedTables]
  /// is present. Never throws for a corrupt/invalid file — the failure
  /// is reported in the returned result.
  Future<BackupValidationResult> validateDatabaseFile(
    String path, {
    required int expectedUserVersion,
    required Set<String> expectedTables,
  });

  /// Opens the SQLite file at [path] read-only and returns the number
  /// of rows in [table]; null when the file cannot be opened or the
  /// table cannot be counted. [table] is always one of the fixed
  /// table names from `BackupService.expectedTables` (never user
  /// input). Used by the restore flow (Milestone C-2) to prove a
  /// candidate backup actually contains a pharmacy before it may
  /// replace the active database.
  Future<int?> countTableRows(String path, String table);
}
