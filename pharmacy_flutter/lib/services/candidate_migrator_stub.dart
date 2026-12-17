/// Stub for platforms without `dart:io`: there is no database file
/// to open, so candidate migration cannot run. `RestoreService`
/// rejects restores on unsupported platforms before this is reached.
Future<void> migrateCandidateDatabaseFile(String path) {
  throw UnsupportedError(
    'Migrating a backup file is not supported on this platform.',
  );
}
