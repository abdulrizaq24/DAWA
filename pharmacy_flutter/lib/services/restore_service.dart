import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../core/errors/exceptions.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/database/database.dart';
import 'authorization_service.dart';
import 'backup_platform_api.dart';
import 'backup_service.dart';
import 'candidate_migrator.dart';
import 'restore_recovery.dart';

/// Closes the currently-live database and later reopens a fresh
/// [AppDatabase] bound to the canonical database path.
///
/// The restore swap happens strictly BETWEEN [closeCurrent] and
/// [reopen]: everything that needs the old database (validation,
/// safety backup, pre-restore audit) runs before the close, and the
/// only database touched after the reopen is the instance [reopen]
/// returns. The production implementation lives in
/// `app_providers.dart` (provider invalidation); tests substitute a
/// file-backed implementation over a temp directory.
abstract class DatabaseReloader {
  Future<void> closeCurrent();
  Future<AppDatabase> reopen();
}

/// A verified, completed restore.
class RestoreResult {
  /// File name (inside the backup folder) the database was restored
  /// from.
  final String restoredFromFile;

  /// File name of the mandatory safety backup taken immediately
  /// before the replacement. It remains in the backup folder.
  final String safetyBackupFile;

  final int restoredAtMs;

  const RestoreResult({
    required this.restoredFromFile,
    required this.safetyBackupFile,
    required this.restoredAtMs,
  });
}

/// Database restore (Milestone C-2): replaces the live database with
/// a validated C-1 backup, behind a mandatory verified safety backup,
/// a rename-based swap on a single filesystem, post-restore
/// verification, and a rollback that puts the original database back
/// whenever any step after the close fails.
///
/// Exact sequence (see [restoreBackup]): permission → candidate
/// checks → operation gate → validate the actual file → audit
/// `database.restore_started` → safety backup (its snapshot contains
/// that audit row) → re-verify the safety backup → crash marker →
/// close → rename the live set aside → copy the candidate in and
/// validate the copy → rename into place → reopen → probe → audit
/// `database.restore_completed` into the RESTORED database → return.
///
/// Phase A inserted one step between the gate and the validation,
/// and each schema milestone keeps it with the versions shifted by
/// one: a candidate whose actual schema version
/// is V4 is first copied to a working file and migrated there by
/// opening it with the production database (the V4 → V5 upgrade),
/// then put through the SAME validation as any current-version
/// candidate; every later step works on the migrated copy. A V4 file
/// that cannot be migrated or fails post-migration validation aborts
/// the restore at stage `migrateCandidate` — before the restore
/// audit, before the safety backup, and with the active database
/// untouched. Any other non-current version (V3 included) is
/// rejected exactly as before.
///
/// The original file set is renamed to
/// `pharmacy_offline_v2.sqlite.pre-restore-<timestamp>` (plus any
/// `-wal`/`-shm` companions) and KEPT after a successful restore as a
/// second safety net alongside the safety backup. A crashed restore
/// is recovered at the next startup by [RestoreRecovery], which is
/// why the swap leaves both the marker and that set behind until the
/// restore is known to be finished.
class RestoreService {
  final BackupService _backupService;
  final BackupPlatform _platform;
  final AuthorizationService _authz;
  final IAuditDao _auditDao;
  final DatabaseReloader _reloader;
  final Future<String> Function() _databaseDirectory;
  final String _databaseFileName;
  final DateTime Function() _clock;

  /// The canonical database file name; must match
  /// `connection_io.dart`'s `_databaseFileName`. Injected (with a
  /// default) so tests can point the service at a temp directory.
  static const String canonicalDatabaseFileName = 'pharmacy_offline_v2.sqlite';

  /// Schema version a restored database must report. Mirrors
  /// `AppDatabase.schemaVersion` (V5).
  ///
  /// Completion Phase A established the one-version-back rule, and
  /// each schema milestone shifts it by one (Automatic Selling Price
  /// shifted it to V4/V3; the Features C + D milestone shifts it to
  /// V5/V4): a backup taken at V4 is NOT rejected for its version —
  /// it is first migrated on a throwaway copy in isolation (step 2a
  /// of [restoreBackup]) and only the migrated, re-validated V5 copy
  /// may be placed. The database that ends up live — and that
  /// [_probe] verifies — is therefore always V5, and the ORIGINAL
  /// backup file is never modified. V3 backups, accepted under the
  /// previous rule, are now rejected like any other older version.
  static const int expectedUserVersion = 5;

  /// The one older schema version accepted as a restore candidate,
  /// via the isolated-migration path (Phase A rule, versions shifted
  /// by the Features C + D milestone).
  static const int migratableUserVersion = 4;

  RestoreService({
    required BackupService backupService,
    required BackupPlatform platform,
    required AuthorizationService authz,
    required IAuditDao auditDao,
    required DatabaseReloader reloader,
    required Future<String> Function() databaseDirectory,
    String databaseFileName = canonicalDatabaseFileName,
    DateTime Function()? clock,
  }) : _backupService = backupService,
       _platform = platform,
       _authz = authz,
       _auditDao = auditDao,
       _reloader = reloader,
       _databaseDirectory = databaseDirectory,
       _databaseFileName = databaseFileName,
       _clock = clock ?? DateTime.now;

  bool get isSupported => _platform.isSupported;

  /// Restores the backup named [backupFileName] (a bare file name
  /// inside the configured backup folder) over the active database.
  ///
  /// Admin-only ([Permission.restoreBackup]). Throws
  /// [AuthorizationException] for unauthorized actors and
  /// [RestoreException] for every operational failure; a failure after
  /// the database was closed triggers rollback first, and the
  /// exception reports whether the original database is back and
  /// verified via [RestoreException.rollbackSucceeded].
  Future<RestoreResult> restoreBackup({
    required String actorId,
    required String backupFileName,
  }) async {
    // Fast path: while another restore holds the operation gate, the
    // database is closed or being swapped, so the acting user cannot
    // even be resolved — reject at the lock. When the gate is free,
    // authorization (step 0) runs before anything else, exactly as
    // specified; this check only fires in the state where an
    // authorization query is already impossible.
    if (_backupService.restoreInProgress) {
      throw const RestoreException(
        'Another backup or restore operation is in progress.',
        stage: 'lock',
      );
    }

    // Step 0 — authorization before anything else, so an unauthorized
    // attempt cannot even probe the filesystem through this service.
    final actor = await _authz.requirePermission(
      actorId,
      Permission.restoreBackup,
    );

    if (!_platform.isSupported) {
      throw const RestoreException(
        'Database restore is not supported on this platform. '
        'Use the desktop application to restore a backup.',
        stage: 'unsupported',
      );
    }

    // Candidate resolution: a bare `.sqlite` file name inside the
    // configured backup folder, never the active database itself.
    if (backupFileName.trim().isEmpty ||
        p.basename(backupFileName) != backupFileName ||
        !backupFileName.toLowerCase().endsWith('.sqlite')) {
      throw RestoreException(
        'Invalid backup file name: $backupFileName',
        stage: 'candidate',
      );
    }
    final config = await _backupService.getConfig();
    final candidatePath = p.join(config.directoryPath, backupFileName);
    final dbDir = await _databaseDirectory();
    final canonicalPath = p.join(dbDir, _databaseFileName);
    if (_samePath(candidatePath, canonicalPath)) {
      throw const RestoreException(
        'The active database cannot be restored onto itself.',
        stage: 'candidate',
      );
    }
    if (!await _platform.fileExists(candidatePath)) {
      throw RestoreException(
        'Backup file not found: $backupFileName',
        stage: 'candidate',
      );
    }

    // Step 1 — mutual exclusion: no backup in flight, no other
    // restore. From here to the finally block, ordinary backups are
    // refused by BackupService (the scheduler's automatic backups
    // included); only this restore's own safety backup may run.
    final gateToken = _backupService.tryAcquireRestoreGate();
    if (gateToken == null) {
      throw const RestoreException(
        'Another backup or restore operation is in progress.',
        stage: 'lock',
      );
    }

    var stage = 'validation';
    String? safetyBackupFile;
    // When the candidate is a V4 backup, [effectiveCandidatePath]
    // points at its migrated working copy for every later step; the
    // original backup file is never modified or placed.
    var effectiveCandidatePath = candidatePath;
    int? sourceSchemaVersion;
    String? migrationWorkPath;
    try {
      // Step 2 — validate the ACTUAL file. Sidecar metadata is never
      // trusted: integrity, schema version and the full table set are
      // re-checked, and the file must contain a pharmacy.
      var validation = await _backupService.validateBackupFile(candidatePath);

      if (!validation.valid &&
          validation.userVersion == migratableUserVersion) {
        // Step 2a (Phase A pattern) — isolated V4 → V5 migration of
        // a COPY, deliberately BEFORE the restore audit and the
        // safety backup: a V4 candidate that cannot be migrated safely
        // fails here and consumes nothing.
        //
        // The working file's name deliberately does NOT match the
        // backup naming pattern (`pharmacare-backup-*.sqlite`), so
        // backup history scans and retention pruning never mistake
        // it for a backup while the restore is in flight.
        stage = 'migrateCandidate';
        final workPath = p.join(
          config.directoryPath,
          '.migrating-${_stamp(_clock())}-$backupFileName',
        );
        migrationWorkPath = workPath;
        await _platform.deleteFile(workPath);
        await _platform.copyFile(candidatePath, workPath);
        for (final suffix in const ['-wal', '-shm']) {
          final sidecar = '$candidatePath$suffix';
          if (await _platform.fileExists(sidecar)) {
            await _platform.copyFile(sidecar, '$workPath$suffix');
          }
        }
        try {
          await migrateCandidateDatabaseFile(workPath);
        } on Object catch (e) {
          throw RestoreException(
            'The selected backup uses schema version '
            '$migratableUserVersion and could not be migrated to '
            'version $expectedUserVersion in isolation: $e. The '
            'restore was aborted; the active database was not '
            'touched.',
            stage: 'migrateCandidate',
          );
        }
        final migratedCheck = await _backupService.validateBackupFile(workPath);
        if (!migratedCheck.valid) {
          throw RestoreException(
            'The selected backup uses schema version '
            '$migratableUserVersion; after isolated migration it '
            'failed validation: '
            '${migratedCheck.error ?? 'unknown error'}. The restore '
            'was aborted; the active database was not touched.',
            stage: 'migrateCandidate',
          );
        }
        validation = migratedCheck;
        effectiveCandidatePath = workPath;
        sourceSchemaVersion = migratableUserVersion;
        stage = 'validation';
      }

      if (!validation.valid) {
        throw RestoreException(
          'The selected backup failed validation: '
          '${validation.error ?? 'unknown error'}',
          stage: 'validation',
        );
      }
      final pharmacyCount = await _platform.countTableRows(
        effectiveCandidatePath,
        'pharmacies',
      );
      if (pharmacyCount == null || pharmacyCount < 1) {
        throw const RestoreException(
          'The selected backup does not contain a pharmacy record.',
          stage: 'validation',
        );
      }
      final candidateSize = await _platform.fileSize(effectiveCandidatePath);

      // Step 3 — pre-restore audit in the ORIGINAL database, written
      // BEFORE the safety backup so the safety snapshot itself
      // contains the record of the attempt. (Consequently this row
      // cannot name the safety file; the safety filename is recorded
      // in the restore_completed / restore_failed rows, the crash
      // marker, and the result/exception.)
      final startedValues = <String, Object?>{
        'candidate': backupFileName,
        'candidateSizeBytes': candidateSize,
      };
      if (sourceSchemaVersion != null) {
        // The candidate was a V3 backup, migrated in isolation at
        // step 2a; the safety snapshot records that.
        startedValues['sourceSchemaVersion'] = sourceSchemaVersion;
        startedValues['migratedInIsolation'] = true;
      }
      await _writeAuditQuietly(
        _auditDao,
        pharmacyId: actor.user.pharmacyId,
        actorId: actorId,
        action: 'database.restore_started',
        entityId: backupFileName,
        newValues: startedValues,
      );

      // Step 4 — mandatory safety backup of the CURRENT database,
      // through the C-1 mechanism, then verified once more from the
      // file. Any failure aborts here, before anything is touched.
      stage = 'safety-backup';
      final safety = await _backupService.createRestoreSafetyBackup(
        actorId: actorId,
        gateToken: gateToken,
      );
      safetyBackupFile = safety.fileName;
      final safetyCheck = await _backupService.validateBackupFile(safety.path);
      if (!safetyCheck.valid) {
        throw RestoreException(
          'The safety backup failed verification, so the restore was '
          'aborted before anything was replaced.',
          stage: 'safety-backup',
          safetyBackupFile: safetyBackupFile,
        );
      }

      // Step 5 — crash marker. If the process dies mid-swap, the next
      // startup runs RestoreRecovery before Drift can mint an empty
      // database over a missing canonical file.
      stage = 'prepare';
      final markerPath = p.join(dbDir, restoreMarkerFileName);
      await _platform.writeTextFile(
        markerPath,
        jsonEncode({
          'startedAt': _clock().millisecondsSinceEpoch,
          'candidate': backupFileName,
          'safetyBackup': safetyBackupFile,
        }),
      );

      // Steps 6–8 — close, swap, reopen, probe. EVERY failure in
      // this block goes through rollback.
      final ts = _stamp(_clock());
      var originalRenamed = false;
      var newFilePlaced = false;
      try {
        stage = 'close';
        await _reloader.closeCurrent();

        stage = 'swap';
        if (await _platform.fileExists(canonicalPath)) {
          await _platform.renameFile(
            canonicalPath,
            p.join(dbDir, '$_databaseFileName.pre-restore-$ts'),
          );
          originalRenamed = true;
        }
        for (final suffix in const ['-wal', '-shm']) {
          final sidecar = '$canonicalPath$suffix';
          if (await _platform.fileExists(sidecar)) {
            await _platform.renameFile(
              sidecar,
              p.join(dbDir, '$_databaseFileName$suffix.pre-restore-$ts'),
            );
          }
        }

        // Copy (never move) the candidate next to its destination and
        // validate the copy: a corrupt copy must fail HERE, while the
        // original set can still simply be renamed back. For a V3
        // candidate this copies the MIGRATED working file (step 2a);
        // the original backup stays untouched in its folder either
        // way.
        final tmpPath = '$canonicalPath.restore-tmp';
        await _platform.deleteFile(tmpPath);
        await _platform.copyFile(effectiveCandidatePath, tmpPath);
        final copyCheck = await _backupService.validateBackupFile(tmpPath);
        if (!copyCheck.valid) {
          throw RestoreException(
            'The copied database failed validation: '
            '${copyCheck.error ?? 'unknown error'}',
            stage: 'swap',
          );
        }
        // Any WAL/SHM still carrying the canonical name can only be
        // debris of the pre-restore set (already renamed away above);
        // a stale WAL beside the new file would contaminate it.
        for (final suffix in const ['-wal', '-shm']) {
          await _platform.deleteFile('$canonicalPath$suffix');
        }
        await _platform.renameFile(tmpPath, canonicalPath);
        newFilePlaced = true;

        stage = 'reopen';
        final restoredDb = await _reloader.reopen();

        stage = 'verification';
        final probe = await _probe(restoredDb);
        if (!probe.ok) {
          throw RestoreException(
            'The restored database failed verification: ${probe.error}',
            stage: 'verification',
          );
        }

        // Step 9 — success audit INTO THE RESTORED DATABASE. Its
        // pharmacyId comes from the restored data (the restored
        // pharmacy defines the audit scope now); actorId has no FK
        // and records who performed the restore even if that user
        // does not exist in the restored data.
        await _writeAuditQuietly(
          AuditDao(restoredDb),
          pharmacyId: probe.pharmacyId!,
          actorId: actorId,
          action: 'database.restore_completed',
          entityId: backupFileName,
          newValues: {
            'restoredFrom': backupFileName,
            'safetyBackup': safetyBackupFile,
          },
        );
        await _deleteQuietly(markerPath);
        return RestoreResult(
          restoredFromFile: backupFileName,
          safetyBackupFile: safetyBackupFile,
          restoredAtMs: _clock().millisecondsSinceEpoch,
        );
      } on Object catch (e) {
        // Step 10 — rollback, then report. Success is NEVER reported
        // from this path.
        final rollbackOk = await _rollback(
          canonicalPath: canonicalPath,
          dbDir: dbDir,
          ts: ts,
          originalRenamed: originalRenamed,
          newFilePlaced: newFilePlaced,
          actorId: actorId,
          backupFileName: backupFileName,
          stage: stage,
          fallbackPharmacyId: actor.user.pharmacyId,
        );
        // Clear the marker only when a database file is back at the
        // canonical name; if the canonical file is missing, the
        // marker is precisely the signal RestoreRecovery needs at the
        // next startup to put the pre-restore set back.
        if (await _platform.fileExists(canonicalPath)) {
          await _deleteQuietly(markerPath);
        }
        if (e is RestoreException) {
          throw RestoreException(
            e.message,
            stage: e.stage,
            rollbackSucceeded: rollbackOk,
            safetyBackupFile: safetyBackupFile,
          );
        }
        throw RestoreException(
          'The restore failed: $e',
          stage: stage,
          rollbackSucceeded: rollbackOk,
          safetyBackupFile: safetyBackupFile,
        );
      }
    } on RestoreException {
      rethrow;
    } on BackupException catch (e) {
      // Safety-backup failures surface as BackupException from C-1;
      // normalize them into the restore taxonomy. Nothing has been
      // replaced at any stage this can occur.
      throw RestoreException(
        e.message,
        stage: stage,
        safetyBackupFile: safetyBackupFile,
      );
    } on Object catch (e) {
      throw RestoreException(
        'The restore failed: $e',
        stage: stage,
        safetyBackupFile: safetyBackupFile,
      );
    } finally {
      // The migration working copy is a full database copy: remove it
      // (and any companions) whatever the outcome. All reads of it
      // happen inside the try above, so this cannot race the swap.
      final workPath = migrationWorkPath;
      if (workPath != null) {
        await _deleteQuietly(workPath);
        await _deleteQuietly('$workPath-wal');
        await _deleteQuietly('$workPath-shm');
      }
      _backupService.releaseRestoreGate(gateToken);
    }
  }

  /// Puts the original database back after a failed swap/reopen and
  /// verifies it. Returns true only when the reopened original passes
  /// the same probe as a restored database. The safety backup and —
  /// on success — a `database.restore_failed` audit row in the
  /// original database remain regardless of the outcome here.
  Future<bool> _rollback({
    required String canonicalPath,
    required String dbDir,
    required String ts,
    required bool originalRenamed,
    required bool newFilePlaced,
    required String actorId,
    required String backupFileName,
    required String stage,
    required String fallbackPharmacyId,
  }) async {
    try {
      // Close whatever the reloader currently holds (the failed
      // restored instance, or nothing if the close itself failed).
      try {
        await _reloader.closeCurrent();
      } on Object {
        // Best-effort: a close failure must not stop the file work.
      }
      if (newFilePlaced) {
        await _deleteQuietly(canonicalPath);
        await _deleteQuietly('$canonicalPath-wal');
        await _deleteQuietly('$canonicalPath-shm');
      }
      await _deleteQuietly('$canonicalPath.restore-tmp');
      if (originalRenamed) {
        await _platform.renameFile(
          p.join(dbDir, '$_databaseFileName.pre-restore-$ts'),
          canonicalPath,
        );
        for (final suffix in const ['-wal', '-shm']) {
          final preRestore = p.join(
            dbDir,
            '$_databaseFileName$suffix.pre-restore-$ts',
          );
          if (await _platform.fileExists(preRestore)) {
            await _platform.renameFile(preRestore, '$canonicalPath$suffix');
          }
        }
      }
      final reopened = await _reloader.reopen();
      final probe = await _probe(reopened);
      if (!probe.ok) return false;
      await _writeAuditQuietly(
        AuditDao(reopened),
        pharmacyId: probe.pharmacyId ?? fallbackPharmacyId,
        actorId: actorId,
        action: 'database.restore_failed',
        entityId: backupFileName,
        newValues: {'stage': stage, 'candidate': backupFileName},
      );
      return true;
    } on Object {
      return false;
    }
  }

  /// Verifies a freshly reopened database: SQLite integrity, schema
  /// version, at least one pharmacy, and a queryable users table.
  /// Any thrown error is a failed probe, never a crash.
  Future<({bool ok, String? pharmacyId, String? error})> _probe(
    AppDatabase db,
  ) async {
    try {
      final integrity = await db.customSelect('PRAGMA integrity_check').get();
      if (integrity.length != 1 ||
          integrity.single.data['integrity_check'] != 'ok') {
        return (
          ok: false,
          pharmacyId: null,
          error: 'integrity_check did not return ok',
        );
      }
      final versionRows = await db.customSelect('PRAGMA user_version').get();
      final version = versionRows.single.data['user_version'];
      if (version != expectedUserVersion) {
        return (
          ok: false,
          pharmacyId: null,
          error: 'schema version is $version (expected $expectedUserVersion)',
        );
      }
      final pharmacies = await db.select(db.pharmacies).get();
      if (pharmacies.isEmpty) {
        return (ok: false, pharmacyId: null, error: 'no pharmacy record');
      }
      await db.select(db.users).get();
      return (ok: true, pharmacyId: pharmacies.first.id, error: null);
    } on Object catch (e) {
      return (ok: false, pharmacyId: null, error: 'probe failed: $e');
    }
  }

  /// Best-effort audit write: a restore (or its rollback) must never
  /// be reported as failed merely because the audit trail could not
  /// be appended — the same pattern as C-1's backup audit. The
  /// authoritative record of a restore is the verified database state
  /// plus the files on disk.
  Future<void> _writeAuditQuietly(
    IAuditDao dao, {
    required String pharmacyId,
    required String actorId,
    required String action,
    required String entityId,
    required Map<String, Object?> newValues,
  }) async {
    try {
      await dao.insert(
        AuditLogsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(pharmacyId),
          actorId: Value(actorId),
          action: Value(action),
          entityType: const Value('database_backup'),
          entityId: Value(entityId),
          newValues: Value(jsonEncode(newValues)),
          createdAt: Value(nowMs()),
        ),
      );
    } on Object {
      // Intentionally ignored — see doc comment above.
    }
  }

  bool _samePath(String a, String b) =>
      p.normalize(p.absolute(a)) == p.normalize(p.absolute(b));

  static String _stamp(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year.toString().padLeft(4, '0')}${two(t.month)}${two(t.day)}'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }

  Future<void> _deleteQuietly(String path) async {
    try {
      await _platform.deleteFile(path);
    } on Object {
      // Best-effort cleanup only.
    }
  }
}
