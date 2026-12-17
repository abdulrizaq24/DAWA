import 'package:path/path.dart' as p;

import 'backup_platform_api.dart';

/// Name of the marker file `RestoreService` writes into the database
/// directory immediately before closing the live database, and
/// deletes again when the restore (or its rollback) has finished.
const String restoreMarkerFileName = 'restore_in_progress.json';

/// Startup crash recovery for interrupted restores (Milestone C-2).
///
/// Why this exists: if the process dies between the restore swap's
/// file renames, the canonical database file can be missing at the
/// next start — and Drift's `onCreate` would then silently mint a
/// fresh EMPTY database over the gap, destroying the pharmacy's data
/// while looking like a normal first run. The pre-restore renamed
/// set, however, still holds the complete original database. This
/// check runs before the database is constructed (see
/// `connection_io.dart`) and puts that set back whenever the marker
/// says a restore was interrupted mid-swap.
class RestoreRecovery {
  RestoreRecovery._();

  /// Inspects [databaseDirectory] for an interrupted restore.
  ///
  /// Returns true only when a missing canonical database was
  /// recovered from the newest pre-restore set. When the canonical
  /// file exists, the swap either never started or had already
  /// finished, so only the stale marker is cleared. When no
  /// pre-restore set exists there is nothing recoverable and the
  /// marker is cleared as well (a fresh database is then the only
  /// possible outcome, exactly as on a first install).
  static Future<bool> checkAndRecover({
    required BackupPlatform platform,
    required String databaseDirectory,
    required String databaseFileName,
  }) async {
    final markerPath = p.join(databaseDirectory, restoreMarkerFileName);
    if (!await platform.fileExists(markerPath)) return false;

    final canonicalPath = p.join(databaseDirectory, databaseFileName);
    if (await platform.fileExists(canonicalPath)) {
      await platform.deleteFile(markerPath);
      return false;
    }

    // Canonical file missing mid-swap: find the newest pre-restore
    // set. Main files are `<db>.pre-restore-<yyyyMMddHHmmss>`; the
    // WAL/SHM companions carry the same suffix behind their own
    // `-wal`/`-shm` infix and never match this prefix.
    final prefix = '$databaseFileName.pre-restore-';
    final entries = await platform.listFiles(
      databaseDirectory,
      (name) => name.startsWith(prefix),
    );
    String? newestTs;
    for (final entry in entries) {
      final ts = entry.name.substring(prefix.length);
      if (ts.isEmpty || ts.contains(RegExp(r'\D'))) continue;
      if (newestTs == null || ts.compareTo(newestTs) > 0) newestTs = ts;
    }
    if (newestTs == null) {
      await platform.deleteFile(markerPath);
      return false;
    }

    final ts = newestTs;
    await platform.renameFile(
      p.join(databaseDirectory, '$databaseFileName.pre-restore-$ts'),
      canonicalPath,
    );
    for (final suffix in const ['-wal', '-shm']) {
      final preRestore = p.join(
        databaseDirectory,
        '$databaseFileName$suffix.pre-restore-$ts',
      );
      if (await platform.fileExists(preRestore)) {
        await platform.renameFile(preRestore, '$canonicalPath$suffix');
      }
    }
    await platform.deleteFile(markerPath);
    return true;
  }
}
