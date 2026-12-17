import 'dart:async';
import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../core/errors/exceptions.dart';
import '../core/utils/storage_values.dart';
import '../core/utils/uuid_generator.dart';
import '../data/daos/audit_dao.dart';
import '../data/database/database.dart';
import 'authorization_service.dart';
import 'backup_platform.dart';
import 'backup_platform_api.dart';

/// What initiated a backup.
enum BackupTrigger {
  /// A user pressed "Back up now" (Admin-only, permission-checked).
  manual,

  /// The scheduler found a backup overdue shortly after app start.
  startup,

  /// The scheduler's periodic check while the app is running.
  interval,

  /// The mandatory safety backup taken immediately before an
  /// administrator pharmacy data reset (Feature B). Actor-initiated
  /// and permission-checked like [manual]; the distinct value keeps
  /// the reset's recovery point identifiable in history and in the
  /// sidecar metadata.
  preReset,
}

/// Persistent backup configuration, stored in a JSON file — NOT in the
/// database (Milestone C-1): backup settings are device-local, and a
/// database restore must never silently resurrect another machine's
/// backup folder or retention policy.
class BackupConfig {
  /// Folder that receives backup files. Configurable as a plain path;
  /// there is deliberately no folder-picker dependency in this
  /// milestone.
  final String directoryPath;

  /// How many of the newest backups to keep. Values below 1 are
  /// treated as 1 at pruning time so the newest backup is never
  /// deleted by a misconfiguration.
  final int retentionCount;

  /// Automatic-backup interval in hours (startup + while-running
  /// checks; see [BackupScheduler] for the honest semantics).
  final int autoIntervalHours;

  /// Whether automatic backups are enabled.
  final bool autoEnabled;

  const BackupConfig({
    required this.directoryPath,
    this.retentionCount = 10,
    this.autoIntervalHours = 24,
    this.autoEnabled = true,
  });

  factory BackupConfig.defaults({required String directoryPath}) {
    return BackupConfig(directoryPath: directoryPath);
  }

  factory BackupConfig.fromJson(
    Map<String, dynamic> json, {
    required BackupConfig defaults,
  }) {
    final dir = json['directoryPath'];
    return BackupConfig(
      directoryPath: dir is String && dir.trim().isNotEmpty
          ? dir
          : defaults.directoryPath,
      retentionCount:
          (json['retentionCount'] as num?)?.toInt() ??
          defaults.retentionCount,
      autoIntervalHours:
          (json['autoIntervalHours'] as num?)?.toInt() ??
          defaults.autoIntervalHours,
      autoEnabled: json['autoEnabled'] as bool? ?? defaults.autoEnabled,
    );
  }

  Map<String, dynamic> toJson() => {
    'directoryPath': directoryPath,
    'retentionCount': retentionCount,
    'autoIntervalHours': autoIntervalHours,
    'autoEnabled': autoEnabled,
  };

  BackupConfig copyWith({
    String? directoryPath,
    int? retentionCount,
    int? autoIntervalHours,
    bool? autoEnabled,
  }) {
    return BackupConfig(
      directoryPath: directoryPath ?? this.directoryPath,
      retentionCount: retentionCount ?? this.retentionCount,
      autoIntervalHours: autoIntervalHours ?? this.autoIntervalHours,
      autoEnabled: autoEnabled ?? this.autoEnabled,
    );
  }
}

/// Loads/saves [BackupConfig] as `backup_config.json` in the
/// application documents directory. A missing or corrupt file yields
/// defaults — configuration problems must never break startup.
class BackupConfigStore {
  final BackupPlatform _platform;
  final Future<String> Function() _documentsPath;

  BackupConfig? _cached;

  BackupConfigStore({
    required BackupPlatform platform,
    required Future<String> Function() documentsPath,
  }) : _platform = platform,
       _documentsPath = documentsPath;

  Future<String> get _filePath async =>
      p.join(await _documentsPath(), 'backup_config.json');

  Future<BackupConfig> _defaults() async => BackupConfig.defaults(
    directoryPath: p.join(await _documentsPath(), 'backups'),
  );

  Future<BackupConfig> load() async {
    final cached = _cached;
    if (cached != null) return cached;
    final defaults = await _defaults();
    try {
      final text = await _platform.readTextFile(await _filePath);
      if (text == null || text.trim().isEmpty) {
        return _cached = defaults;
      }
      final decoded = jsonDecode(text);
      if (decoded is! Map<String, dynamic>) return _cached = defaults;
      return _cached = BackupConfig.fromJson(decoded, defaults: defaults);
    } on Object {
      // Corrupt JSON, unreadable file, … — fall back to defaults.
      return _cached = defaults;
    }
  }

  Future<void> save(BackupConfig config) async {
    _cached = config;
    await _platform.writeTextFile(
      await _filePath,
      const JsonEncoder.withIndent('  ').convert(config.toJson()),
    );
  }
}

/// One backup file as presented in the history list.
class BackupHistoryEntry {
  final String fileName;
  final String path;
  final int createdAtMs;
  final int sizeBytes;

  /// Recorded trigger, when a sidecar exists; null for sidecar-less
  /// files discovered on disk.
  final BackupTrigger? trigger;

  /// Acting user id from the sidecar; null for automatic backups and
  /// for sidecar-less files.
  final String? actorId;

  /// 'ok' when the sidecar recorded a passing creation-time
  /// validation; 'unknown' when there is no sidecar to vouch for the
  /// file. History never re-validates on listing (too slow); use
  /// [BackupService.validateBackupFile] for an on-demand check.
  final String integrity;

  const BackupHistoryEntry({
    required this.fileName,
    required this.path,
    required this.createdAtMs,
    required this.sizeBytes,
    required this.trigger,
    required this.actorId,
    required this.integrity,
  });
}

/// A completed backup.
class BackupResult {
  final String fileName;
  final String path;
  final int sizeBytes;
  final int createdAtMs;
  final BackupTrigger trigger;
  final BackupValidationResult validation;

  const BackupResult({
    required this.fileName,
    required this.path,
    required this.sizeBytes,
    required this.createdAtMs,
    required this.trigger,
    required this.validation,
  });
}

/// Database backup (Milestone C-1): manual + automatic creation of
/// SQLite-safe backups, integrity validation, history and retention.
///
/// Mechanism: `VACUUM INTO` executed on the live Drift connection. The
/// source database is in WAL mode, so copying its file would silently
/// lose whatever is still in the `-wal` companion; VACUUM INTO instead
/// produces a transactionally consistent, standalone, non-WAL snapshot
/// containing everything committed at snapshot time, and never writes
/// to the source. The snapshot is written to a temp sibling first,
/// validated (integrity_check + schema version + full table set), and
/// only then renamed to its final name — a failed or interrupted
/// backup leaves no partial artifacts and the active database is
/// untouched throughout.
///
/// Authorization: actor-initiated operations require
/// [Permission.createBackup] (Admin only — a backup file is a complete
/// copy of the database). Automatic backups (startup/interval) are
/// initiated by [BackupScheduler] through [runAutomaticBackup], which
/// has NO actor by design: the scheduler only runs inside an
/// authenticated session on a machine where someone already holds the
/// database, and it records `system` as the audit actor.
class BackupService {
  final AppDatabase _db;
  final AuthorizationService _authz;
  final IAuditDao _auditDao;
  final BackupPlatform _platform;
  final BackupConfigStore _configStore;
  final DateTime Function() _clock;

  Future<BackupResult>? _inFlight;

  /// Token of the restore currently holding the shared operation gate
  /// (Milestone C-2). While a restore holds the gate, new backups are
  /// refused outright: a restore closes and replaces the database
  /// file, so a VACUUM racing it could snapshot a half-swapped state
  /// or fail against a closed connection. The restore's own safety
  /// backup is the single exception — it runs through
  /// [createRestoreSafetyBackup], which demands this exact token.
  Object? _restoreGateToken;

  BackupService({
    required AppDatabase db,
    required AuthorizationService authz,
    required IAuditDao auditDao,
    BackupPlatform? platform,
    BackupConfigStore? configStore,
    DateTime Function()? clock,
  }) : this._(
         db: db,
         authz: authz,
         auditDao: auditDao,
         platform: platform ?? createBackupPlatform(),
         configStore: configStore,
         clock: clock,
       );

  BackupService._({
    required AppDatabase db,
    required AuthorizationService authz,
    required IAuditDao auditDao,
    required BackupPlatform platform,
    required BackupConfigStore? configStore,
    required DateTime Function()? clock,
  }) : _db = db,
       _authz = authz,
       _auditDao = auditDao,
       _platform = platform,
       _clock = clock ?? DateTime.now,
       _configStore =
           configStore ??
           BackupConfigStore(
             platform: platform,
             documentsPath: platform.applicationDocumentsPath,
           );

  /// The 22 table names (from the `@DriftDatabase` list in
  /// database.dart; the set is unchanged since V2 — V3 and V4 only
  /// added columns). A backup is only accepted when every one of
  /// them is present in the produced file.
  static const Set<String> expectedTables = {
    'pharmacies',
    'roles',
    'users',
    'categories',
    'medicines',
    'medicine_packages',
    'batches',
    'suppliers',
    'purchases',
    'purchase_items',
    'purchase_receipts',
    'purchase_receipt_items',
    'patients',
    'prescriptions',
    'prescription_items',
    'sales',
    'sale_items',
    'sale_item_batches',
    'sale_idempotency',
    'payments',
    'inventory_transactions',
    'audit_logs',
  };

  static const String _filePrefix = 'pharmacare-backup-';

  bool get isSupported => _platform.isSupported;

  // -------------------------------------------------------------------
  // Configuration
  // -------------------------------------------------------------------

  Future<BackupConfig> getConfig() async {
    if (!_platform.isSupported) {
      return BackupConfig.defaults(directoryPath: '');
    }
    return _configStore.load();
  }

  /// Updates and persists the configuration. Admin-only; the target
  /// directory must exist or be creatable and writable.
  Future<BackupConfig> updateConfig(
    String actorId,
    BackupConfig config,
  ) async {
    _ensureSupported();
    await _authz.requirePermission(actorId, Permission.createBackup);
    await _validateConfig(config);
    try {
      await _configStore.save(config);
    } on Object catch (e) {
      throw BackupException('Could not save the backup settings: $e');
    }
    return config;
  }

  Future<void> _validateConfig(BackupConfig config) async {
    if (config.directoryPath.trim().isEmpty) {
      throw const BackupException('The backup folder must not be empty.');
    }
    if (config.retentionCount < 0) {
      throw const BackupException('The retention count cannot be negative.');
    }
    if (config.autoIntervalHours < 1) {
      throw const BackupException(
        'The automatic backup interval must be at least 1 hour.',
      );
    }
    try {
      await _platform.createDirectory(config.directoryPath);
      final probe = p.join(config.directoryPath, '.pharmacare-write-probe');
      await _platform.writeTextFile(probe, 'pharmacare');
      await _platform.deleteFile(probe);
    } on Object catch (e) {
      throw BackupException(
        'The backup folder is not writable: ${config.directoryPath} ($e)',
      );
    }
  }

  // -------------------------------------------------------------------
  // Creation
  // -------------------------------------------------------------------

  /// Actor-initiated backup. Always permission-checked (Admin only),
  /// whatever [trigger] says — an actor is a user, and users need the
  /// grant. Concurrent calls coalesce onto the in-flight backup.
  /// Refused while a restore holds the operation gate (C-2).
  Future<BackupResult> createBackup({
    required String actorId,
    required BackupTrigger trigger,
  }) async {
    _ensureSupported();
    // The gate check comes first on purpose: while a restore holds
    // the gate the database is closed or being swapped, so the
    // permission check (a database query) could not even run — the
    // deterministic refusal during a restore is this BackupException.
    _throwIfRestoreInProgress();
    await _authz.requirePermission(actorId, Permission.createBackup);
    return _runExclusive(() => _performBackup(actorId: actorId, trigger: trigger));
  }

  /// System-initiated backup used by [BackupScheduler]. Intentionally
  /// has no actor and performs no permission check (see class docs);
  /// the audit row records the actor as `system`. Refused while a
  /// restore holds the operation gate (C-2) — the scheduler treats
  /// that refusal like any other backup failure and simply skips the
  /// cycle.
  Future<BackupResult> runAutomaticBackup(BackupTrigger trigger) async {
    _ensureSupported();
    _throwIfRestoreInProgress();
    return _runExclusive(() => _performBackup(actorId: null, trigger: trigger));
  }

  // -------------------------------------------------------------------
  // Restore operation gate (Milestone C-2)
  // -------------------------------------------------------------------

  /// Whether a restore currently holds the operation gate.
  bool get restoreInProgress => _restoreGateToken != null;

  /// Attempts to hold the operation gate for a restore. Returns the
  /// gate token on success, or null when a backup is in flight or
  /// another restore already holds the gate. The check-and-set is
  /// synchronous, so two racing restores cannot both acquire it.
  Object? tryAcquireRestoreGate() {
    if (_restoreGateToken != null || _inFlight != null) return null;
    final token = Object();
    _restoreGateToken = token;
    return token;
  }

  /// Releases the gate previously acquired with
  /// [tryAcquireRestoreGate]. A mismatched token is ignored, so a
  /// stale release can never free another operation's gate.
  void releaseRestoreGate(Object token) {
    if (identical(_restoreGateToken, token)) {
      _restoreGateToken = null;
    }
  }

  /// The mandatory pre-restore safety backup (C-2). Identical to a
  /// manual [createBackup] — permission-checked, validated, recorded
  /// — except that it is allowed (in fact required) to run while its
  /// own restore holds the gate. [gateToken] must be the token that
  /// restore acquired; anything else is refused.
  Future<BackupResult> createRestoreSafetyBackup({
    required String actorId,
    required Object gateToken,
  }) async {
    _ensureSupported();
    await _authz.requirePermission(actorId, Permission.createBackup);
    if (!identical(_restoreGateToken, gateToken)) {
      throw const BackupException(
        'The safety backup can only run while its restore holds the '
        'operation gate.',
      );
    }
    return _runExclusive(
      () => _performBackup(actorId: actorId, trigger: BackupTrigger.manual),
    );
  }

  void _throwIfRestoreInProgress() {
    if (_restoreGateToken != null) {
      throw const BackupException(
        'A database restore is in progress. Backups are paused until '
        'the restore finishes.',
      );
    }
  }

  /// Single-flight guard: overlapping requests (e.g. a manual click
  /// while an automatic backup is running) share one VACUUM and one
  /// file instead of racing two writers into the same folder.
  Future<BackupResult> _runExclusive(
    Future<BackupResult> Function() operation,
  ) {
    final existing = _inFlight;
    if (existing != null) return existing;
    late final Future<BackupResult> future;
    future = operation().whenComplete(() {
      if (identical(_inFlight, future)) _inFlight = null;
    });
    _inFlight = future;
    return future;
  }

  Future<BackupResult> _performBackup({
    required String? actorId,
    required BackupTrigger trigger,
  }) async {
    final config = await getConfig();
    final directory = config.directoryPath;

    try {
      await _platform.createDirectory(directory);
    } on Object catch (e) {
      throw BackupException(
        'Could not prepare the backup folder $directory: $e',
      );
    }

    final now = _clock();
    final fileName = await _uniqueFileName(
      directory,
      '$_filePrefix${_stamp(now)}',
    );
    final finalPath = p.join(directory, fileName);
    final tmpPath = p.join(
      directory,
      fileName.replaceAll(RegExp(r'\.sqlite$'), '.tmp.sqlite'),
    );

    try {
      // A stale temp file from an interrupted earlier run would make
      // VACUUM INTO fail (its destination must not exist) — remove our
      // own temp artifact first.
      await _platform.deleteFile(tmpPath);

      // NOT inside a transaction (VACUUM cannot run in one) and never
      // against the raw source file: SQLite itself produces the
      // snapshot from the live connection, WAL contents included.
      await _db.customStatement('VACUUM INTO ?', [tmpPath]);

      final validation = await _platform.validateDatabaseFile(
        tmpPath,
        expectedUserVersion: _db.schemaVersion,
        expectedTables: expectedTables,
      );
      if (!validation.valid) {
        throw BackupException(
          'The backup failed validation and was discarded: '
          '${validation.error ?? 'unknown error'}',
        );
      }

      final sizeBytes = await _platform.fileSize(tmpPath);
      await _platform.renameFile(tmpPath, finalPath);

      final result = BackupResult(
        fileName: fileName,
        path: finalPath,
        sizeBytes: sizeBytes,
        createdAtMs: now.millisecondsSinceEpoch,
        trigger: trigger,
        validation: validation,
      );

      await _writeSidecar(config, result, actorId);
      await _pruneRetention(config, protectedPath: finalPath);
      await _writeAudit(actorId: actorId, result: result);
      return result;
    } on BackupException {
      await _deleteQuietly(tmpPath);
      rethrow;
    } on Object catch (e) {
      await _deleteQuietly(tmpPath);
      throw BackupException('The backup failed: $e');
    }
  }

  Future<String> _uniqueFileName(String directory, String base) async {
    var candidate = '$base.sqlite';
    var suffix = 1;
    while (await _platform.fileExists(p.join(directory, candidate)) ||
        await _platform.fileExists(p.join(directory, '$candidate.json'))) {
      suffix++;
      candidate = '$base-$suffix.sqlite';
    }
    return candidate;
  }

  static String _stamp(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${t.year.toString().padLeft(4, '0')}${two(t.month)}${two(t.day)}'
        '-${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }

  Future<void> _writeSidecar(
    BackupConfig config,
    BackupResult result,
    String? actorId,
  ) async {
    try {
      await _platform.writeTextFile(
        p.join(config.directoryPath, '${result.fileName}.json'),
        const JsonEncoder.withIndent('  ').convert({
          'fileName': result.fileName,
          'createdAt': result.createdAtMs,
          'sizeBytes': result.sizeBytes,
          'trigger': result.trigger.name,
          'actorId': actorId,
          'integrity': 'ok',
          'userVersion': _db.schemaVersion,
        }),
      );
    } on Object {
      // The backup file itself is valid; a missing sidecar only means
      // history shows it with 'unknown' metadata. Never fail a good
      // backup over its metadata.
    }
  }

  /// Best-effort audit trail, mirroring the restricted-sale pattern:
  /// an audit problem must never turn a good backup into a failure.
  /// (The folder + sidecars remain the authoritative history — audit
  /// rows live inside the database and would not survive a restore.)
  Future<void> _writeAudit({
    required String? actorId,
    required BackupResult result,
  }) async {
    try {
      final pharmacies = await _db.select(_db.pharmacies).get();
      if (pharmacies.isEmpty) return;
      await _auditDao.insert(
        AuditLogsCompanion(
          id: Value(UuidGenerator.v4()),
          pharmacyId: Value(pharmacies.first.id),
          actorId: Value(actorId ?? 'system'),
          action: const Value('database.backup_created'),
          entityType: const Value('database_backup'),
          entityId: Value(result.fileName),
          newValues: Value(
            jsonEncode({
              'fileName': result.fileName,
              'sizeBytes': result.sizeBytes,
              'trigger': result.trigger.name,
              'integrity': 'ok',
            }),
          ),
          createdAt: Value(nowMs()),
        ),
      );
    } on Object {
      // Intentionally ignored — see doc comment above.
    }
  }

  // -------------------------------------------------------------------
  // History + retention
  // -------------------------------------------------------------------

  /// Backup history, newest first. Admin-only, like the rest of this
  /// module: the list itself reveals backup locations and timing.
  Future<List<BackupHistoryEntry>> listHistory({
    required String actorId,
  }) async {
    _ensureSupported();
    await _authz.requirePermission(actorId, Permission.createBackup);
    return _scanHistory();
  }

  /// When the newest backup that recorded a passing validation was
  /// taken; null when there is none. Used by [BackupScheduler];
  /// system path, no actor (see class docs).
  Future<DateTime?> lastSuccessfulBackupAt() async {
    if (!_platform.isSupported) return null;
    final entries = await _scanHistory();
    for (final entry in entries) {
      if (entry.integrity == 'ok') {
        return DateTime.fromMillisecondsSinceEpoch(entry.createdAtMs);
      }
    }
    return null;
  }

  Future<List<BackupHistoryEntry>> _scanHistory() async {
    final config = await getConfig();
    final files = await _platform.listFiles(
      config.directoryPath,
      _isBackupFileName,
    );
    final entries = <BackupHistoryEntry>[];
    for (final file in files) {
      entries.add(await _historyEntry(config.directoryPath, file));
    }
    entries.sort((a, b) {
      final byTime = b.createdAtMs.compareTo(a.createdAtMs);
      return byTime != 0 ? byTime : b.fileName.compareTo(a.fileName);
    });
    return entries;
  }

  Future<BackupHistoryEntry> _historyEntry(
    String directory,
    BackupFileEntry file,
  ) async {
    var createdAtMs = file.modifiedAtMs;
    var sizeBytes = file.sizeBytes;
    BackupTrigger? trigger;
    String? actorId;
    var integrity = 'unknown';
    try {
      final text = await _platform.readTextFile(
        p.join(directory, '${file.name}.json'),
      );
      if (text != null) {
        final decoded = jsonDecode(text);
        if (decoded is Map<String, dynamic>) {
          createdAtMs =
              (decoded['createdAt'] as num?)?.toInt() ?? createdAtMs;
          sizeBytes = (decoded['sizeBytes'] as num?)?.toInt() ?? sizeBytes;
          final triggerName = decoded['trigger'];
          if (triggerName is String) {
            trigger = BackupTrigger.values.asNameMap()[triggerName];
          }
          final actor = decoded['actorId'];
          if (actor is String) actorId = actor;
          final recorded = decoded['integrity'];
          if (recorded is String) integrity = recorded;
        }
      }
    } on Object {
      // Corrupt sidecar: fall back to filesystem metadata.
    }
    return BackupHistoryEntry(
      fileName: file.name,
      path: file.path,
      createdAtMs: createdAtMs,
      sizeBytes: sizeBytes,
      trigger: trigger,
      actorId: actorId,
      integrity: integrity,
    );
  }

  static bool _isBackupFileName(String name) =>
      name.startsWith(_filePrefix) &&
      name.endsWith('.sqlite') &&
      !name.contains('.tmp.');

  /// Keeps the newest [BackupConfig.retentionCount] backups and
  /// deletes older backup files + sidecars. Only files matching the
  /// backup naming pattern are ever touched, the just-created backup
  /// is explicitly protected, and a pruning failure never fails the
  /// backup that triggered it.
  Future<void> _pruneRetention(
    BackupConfig config, {
    required String protectedPath,
  }) async {
    try {
      final keep = config.retentionCount < 1 ? 1 : config.retentionCount;
      final entries = await _scanHistory();
      var kept = 0;
      for (final entry in entries) {
        if (entry.path == protectedPath || kept < keep) {
          kept++;
          continue;
        }
        await _deleteQuietly(entry.path);
        await _deleteQuietly('${entry.path}.json');
      }
    } on Object {
      // Intentionally ignored — see doc comment above.
    }
  }

  // -------------------------------------------------------------------
  // Validation (on demand)
  // -------------------------------------------------------------------

  /// Re-validates one backup file right now. Read-only; safe to run
  /// against any candidate file, not just ones in the history.
  Future<BackupValidationResult> validateBackupFile(String path) async {
    _ensureSupported();
    return _platform.validateDatabaseFile(
      path,
      expectedUserVersion: _db.schemaVersion,
      expectedTables: expectedTables,
    );
  }

  // -------------------------------------------------------------------
  // Helpers
  // -------------------------------------------------------------------

  void _ensureSupported() {
    if (!_platform.isSupported) {
      throw const BackupException(
        'Database backups are not supported on this platform. '
        'Use the desktop application to back up the database.',
      );
    }
  }

  Future<void> _deleteQuietly(String path) async {
    try {
      await _platform.deleteFile(path);
    } on Object {
      // Best-effort cleanup only.
    }
  }
}
