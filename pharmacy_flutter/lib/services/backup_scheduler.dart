import 'dart:async';

import 'package:flutter/foundation.dart';

import 'backup_service.dart';

/// Whether an automatic backup is due: enabled, and either no backup
/// has ever succeeded or the newest successful one is at least
/// [interval] old. Pure — the scheduler and its tests share exactly
/// this logic.
bool isBackupDue({
  DateTime? lastBackupAt,
  required DateTime now,
  required Duration interval,
  required bool enabled,
}) {
  if (!enabled) return false;
  if (lastBackupAt == null) return true;
  return now.difference(lastBackupAt) >= interval;
}

/// Drives automatic backups (Milestone C-1) with deliberately honest
/// semantics: an in-app scheduler can only run **while the
/// application is open**. It therefore checks once at startup (a
/// backup that fell due while the app was closed is taken then) and
/// re-checks on a periodic timer for as long as the app keeps
/// running. Nothing here — or anywhere in this app — can back up
/// while the application is closed; that would require an OS-level
/// scheduled task, which is out of scope for this milestone.
///
/// All failures are swallowed (debugPrint only): a backup problem
/// must never break the app for the user who is working in it.
/// Started from the authenticated app shell; safe to start when
/// providers/platform are unavailable (e.g. widget tests) — [start]
/// simply does nothing in that case.
class BackupScheduler {
  final BackupService _service;

  /// Test seam: overrides the periodic re-check period so tests don't
  /// wait for the configured (hour-scale) interval.
  final Duration? _tickIntervalOverride;

  Timer? _timer;
  bool _started = false;

  BackupScheduler(this._service, {Duration? tickInterval})
    : _tickIntervalOverride = tickInterval;

  bool get isStarted => _started;

  Future<void> start() async {
    if (_started) return;
    _started = true;
    try {
      if (!_service.isSupported) return;
      await runStartupCheck();
      final config = await _service.getConfig();
      final period =
          _tickIntervalOverride ??
          Duration(hours: config.autoIntervalHours < 1 ? 1 : config.autoIntervalHours);
      _timer = Timer.periodic(period, (_) {
        unawaited(evaluateAndBackup(BackupTrigger.interval));
      });
    } on Object catch (e) {
      // E.g. path_provider unavailable in a widget test — automatic
      // backup simply stays off for this session.
      debugPrint('BackupScheduler: automatic backup disabled ($e)');
    }
  }

  /// The startup evaluation, exposed so tests can drive it without
  /// timers: takes a backup with trigger `startup` iff one is due.
  Future<void> runStartupCheck() => evaluateAndBackup(BackupTrigger.startup);

  /// One due-check + optional backup. Never throws.
  Future<void> evaluateAndBackup(BackupTrigger trigger) async {
    try {
      if (!_service.isSupported) return;
      final config = await _service.getConfig();
      final last = await _service.lastSuccessfulBackupAt();
      final due = isBackupDue(
        lastBackupAt: last,
        now: DateTime.now(),
        interval: Duration(hours: config.autoIntervalHours),
        enabled: config.autoEnabled,
      );
      if (due) {
        await _service.runAutomaticBackup(trigger);
      }
    } on Object catch (e) {
      debugPrint('BackupScheduler: automatic backup failed ($e)');
    }
  }

  void dispose() {
    _timer?.cancel();
    _timer = null;
    _started = false;
  }
}
