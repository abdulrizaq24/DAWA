import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../app/theme.dart';
import '../../core/errors/exceptions.dart';
import '../../core/localization/app_localizations.dart';
import '../../core/utils/formatters.dart';
import '../../domain/enums/app_enums.dart';
import '../../providers/app_providers.dart';
import '../../providers/auth_provider.dart';
import '../../services/backup_service.dart';
import '../../services/restore_service.dart';
import '../shared/error_messages.dart';
import '../shared/responsive.dart';
import '../shared/status_badge.dart';

String _formatSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(2)} MB';
}

/// Admin-only database backup page (Milestone C-1), extended with
/// restore in Milestone C-2.
///
/// This page is a UI safeguard only: every operation is authorized
/// again in the service layer ([BackupService] / [RestoreService],
/// Admin role required), so reaching this screen is never sufficient
/// to create a backup or restore one. Backups and restores are
/// desktop/IO-only; on unsupported platforms the page says so
/// explicitly instead of failing obscurely.
class BackupsPage extends ConsumerStatefulWidget {
  const BackupsPage({super.key});

  @override
  ConsumerState<BackupsPage> createState() => _BackupsPageState();
}

class _BackupsPageState extends ConsumerState<BackupsPage> {
  final _directoryCtrl = TextEditingController();
  final _retentionCtrl = TextEditingController();
  final _intervalCtrl = TextEditingController();
  bool _autoEnabled = true;
  bool _settingsLoaded = false;
  bool _isBackingUp = false;
  bool _isRestoring = false;
  bool _isSavingSettings = false;

  late Future<List<BackupHistoryEntry>> _historyFuture;

  BackupService get _service => ref.read(backupServiceProvider);

  String? get _actorId => ref.read(authStateProvider).currentUser?.id;

  @override
  void initState() {
    super.initState();
    _historyFuture = _loadHistory();
    _loadSettings();
  }

  @override
  void dispose() {
    _directoryCtrl.dispose();
    _retentionCtrl.dispose();
    _intervalCtrl.dispose();
    super.dispose();
  }

  Future<List<BackupHistoryEntry>> _loadHistory() {
    final actorId = _actorId;
    if (actorId == null || !_service.isSupported) {
      return Future.value(const []);
    }
    return _service.listHistory(actorId: actorId);
  }

  Future<void> _loadSettings() async {
    if (!_service.isSupported) return;
    try {
      final config = await _service.getConfig();
      if (!mounted) return;
      setState(() {
        _directoryCtrl.text = config.directoryPath;
        _retentionCtrl.text = config.retentionCount.toString();
        _intervalCtrl.text = config.autoIntervalHours.toString();
        _autoEnabled = config.autoEnabled;
        _settingsLoaded = true;
      });
    } catch (_) {
      // The form simply stays unloaded; saving will surface any error.
    }
  }

  void _reloadHistory() {
    setState(() {
      _historyFuture = _loadHistory();
    });
  }

  void _showSuccess(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.primary),
    );
  }

  void _showError(Object error) {
    if (!mounted) return;
    final message = localizedErrorMessage(AppLocalizations.of(context), error);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message), backgroundColor: AppColors.error),
    );
  }

  Future<void> _saveSettings() async {
    final loc = AppLocalizations.of(context);
    final actorId = _actorId;
    if (actorId == null) return;
    final retention = int.tryParse(_retentionCtrl.text.trim());
    final interval = int.tryParse(_intervalCtrl.text.trim());
    if (retention == null || interval == null) {
      _showError(const BackupException('Invalid numeric setting.'));
      return;
    }
    setState(() => _isSavingSettings = true);
    try {
      await _service.updateConfig(
        actorId,
        BackupConfig(
          directoryPath: _directoryCtrl.text.trim(),
          retentionCount: retention,
          autoIntervalHours: interval,
          autoEnabled: _autoEnabled,
        ),
      );
      _showSuccess(loc.t('backupSettingsSaved'));
      _reloadHistory();
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _isSavingSettings = false);
    }
  }

  Future<void> _backupNow() async {
    final loc = AppLocalizations.of(context);
    final actorId = _actorId;
    if (actorId == null) return;
    setState(() => _isBackingUp = true);
    try {
      final result = await _service.createBackup(
        actorId: actorId,
        trigger: BackupTrigger.manual,
      );
      _showSuccess('${loc.t('backupCreated')} ${result.fileName}');
      _reloadHistory();
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _isBackingUp = false);
    }
  }

  /// Restore confirmation (C-2): shows exactly what will be
  /// replaced and gates the destructive action behind an explicit
  /// acknowledgement checkbox. The service re-validates the file and
  /// enforces authorization again — this dialog is presentation, not
  /// protection.
  Future<void> _confirmRestore(BackupHistoryEntry entry) async {
    final loc = AppLocalizations.of(context);
    final created = DateTime.fromMillisecondsSinceEpoch(entry.createdAtMs);
    var understood = false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Text(loc.t('restoreBackupTitle')),
          content: SizedBox(
            width: clampedDialogWidth(ctx, 460),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    entry.fileName,
                    style: const TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    '${AppFormatters.dateTime(created)} • '
                    '${_formatSize(entry.sizeBytes)} • '
                    '${entry.integrity == 'ok' ? loc.t('backupIntegrityOk') : loc.t('backupIntegrityUnknown')}',
                    style: const TextStyle(
                      color: AppColors.textSecondary,
                      fontSize: 12,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(loc.t('restoreWarningReplace')),
                  const SizedBox(height: 8),
                  Text(loc.t('restoreSafetyNote')),
                  const SizedBox(height: 8),
                  CheckboxListTile(
                    contentPadding: EdgeInsets.zero,
                    controlAffinity: ListTileControlAffinity.leading,
                    value: understood,
                    onChanged: (v) =>
                        setDlgState(() => understood = v ?? false),
                    title: Text(
                      loc.t('restoreUnderstand'),
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(loc.t('cancel')),
            ),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                backgroundColor: AppColors.error,
                foregroundColor: Colors.white,
              ),
              onPressed: understood ? () => Navigator.pop(ctx, true) : null,
              child: Text(loc.t('restoreConfirm')),
            ),
          ],
        ),
      ),
    );
    if (confirmed == true && mounted) {
      await _restore(entry);
    }
  }

  Future<void> _restore(BackupHistoryEntry entry) async {
    final loc = AppLocalizations.of(context);
    final actorId = _actorId;
    if (actorId == null) return;
    setState(() => _isRestoring = true);
    try {
      await ref
          .read(restoreServiceProvider)
          .restoreBackup(actorId: actorId, backupFileName: entry.fileName);
      // The restored database may not even contain the signed-in
      // user; the only safe session state now is signed-out. The
      // router sends us to /login once auth state clears.
      _showSuccess(loc.t('restoreSuccess'));
      ref.read(authStateProvider.notifier).logout();
      if (mounted) context.go('/login');
    } on RestoreException catch (e) {
      if (!mounted) return;
      final rollbackText = switch (e.rollbackSucceeded) {
        true => loc.t('restoreRollbackSucceeded'),
        false => loc.t('restoreRollbackFailed'),
        null => null,
      };
      await showDialog<void>(
        context: context,
        builder: (ctx) => AlertDialog(
          title: Text(loc.t('restoreFailed')),
          content: Text(
            [localizedErrorMessage(loc, e), ?rollbackText].join('\n\n'),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: Text(loc.t('close')),
            ),
          ],
        ),
      );
    } catch (e) {
      _showError(e);
    } finally {
      if (mounted) setState(() => _isRestoring = false);
    }
  }

  Future<void> _validate(BackupHistoryEntry entry) async {
    final loc = AppLocalizations.of(context);
    try {
      final result = await _service.validateBackupFile(entry.path);
      if (result.valid) {
        _showSuccess('${loc.t('backupValid')} ${entry.fileName}');
      } else {
        _showError(
          BackupException(
            '${loc.t('backupInvalid')} ${result.error ?? ''}'.trim(),
          ),
        );
      }
    } catch (e) {
      _showError(e);
    }
  }

  String _triggerLabel(AppLocalizations loc, BackupTrigger? trigger) {
    return switch (trigger) {
      BackupTrigger.manual => loc.t('backupTriggerManual'),
      BackupTrigger.startup => loc.t('backupTriggerStartup'),
      BackupTrigger.interval => loc.t('backupTriggerInterval'),
      BackupTrigger.preReset => loc.t('backupTriggerPreReset'),
      null => loc.t('backupTriggerUnknown'),
    };
  }

  @override
  Widget build(BuildContext context) {
    final loc = AppLocalizations.of(context);
    final roleAsync = ref.watch(currentUserRoleProvider);

    if (roleAsync.isLoading) {
      return const Scaffold(
        backgroundColor: AppColors.posBackground,
        body: Center(child: CircularProgressIndicator()),
      );
    }

    if (roleAsync.valueOrNull != RoleName.admin) {
      return Scaffold(
        backgroundColor: AppColors.posBackground,
        body: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.lock_outline,
                size: 48,
                color: AppColors.textSecondary,
              ),
              const SizedBox(height: 12),
              Text(
                loc.t('accessDenied'),
                style: const TextStyle(
                  fontSize: 15,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      );
    }

    return Scaffold(
      backgroundColor: AppColors.posBackground,
      body: LayoutBuilder(
        builder: (context, constraints) {
          // C-5.12 small-height fallback (the C-5.5 pattern): below
          // 640 px of body height the fixed regions (header,
          // settings card, schedule note) would squeeze the history
          // card until its own header row overflows, so the page
          // scrolls as one and the history card keeps a fixed
          // 320 px instead of the remaining space. Phone widths
          // take the same scrolling layout: the settings fields
          // stack there, making the fixed regions taller than a
          // phone viewport can share with the history card.
          final compactHeight =
              constraints.maxHeight < 640 ||
              (constraints.maxWidth < 700 && constraints.maxHeight < 900);
          final pagePadding = constraints.maxWidth < 600 ? 16.0 : 24.0;
          final unsupported = Center(
            child: Text(
              loc.t('backupsNotSupported'),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontSize: 15,
                color: AppColors.textSecondary,
              ),
            ),
          );
          final historySlot = compactHeight
              ? SizedBox(height: 320, child: _buildHistoryCard(loc))
              : Expanded(child: _buildHistoryCard(loc));
          final column = Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _pageHeader(loc),
              const SizedBox(height: 16),
              if (!_service.isSupported)
                if (compactHeight)
                  SizedBox(height: 240, child: unsupported)
                else
                  Expanded(child: unsupported)
              else ...[
                _buildSettingsCard(loc),
                const SizedBox(height: 12),
                Row(
                  children: [
                    const Icon(
                      Icons.info_outline,
                      size: 16,
                      color: AppColors.textSecondary,
                    ),
                    const SizedBox(width: 6),
                    Expanded(
                      child: Text(
                        loc.t('backupScheduleNote'),
                        style: const TextStyle(
                          color: AppColors.textSecondary,
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
                if (_isRestoring) ...[
                  const SizedBox(height: 12),
                  Row(
                    children: [
                      const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        loc.t('restoreInProgress'),
                        style: const TextStyle(fontSize: 13),
                      ),
                    ],
                  ),
                ],
                const SizedBox(height: 16),
                historySlot,
              ],
            ],
          );
          if (compactHeight) {
            return SingleChildScrollView(
              padding: EdgeInsets.all(pagePadding),
              child: column,
            );
          }
          return Padding(padding: EdgeInsets.all(pagePadding), child: column);
        },
      ),
    );
  }

  /// C-5.12 header: emerald cloud tile beside the title/subtitle,
  /// with the existing Back Up Now action at the right. Below
  /// 640 px of content width the button drops under the title block
  /// so the two never squeeze or overlap (C-5.11 pattern). The
  /// button itself — icon, spinner swap, label, disabled condition
  /// and callback — is the pre-redesign one, restyled emerald.
  Widget _pageHeader(AppLocalizations loc) {
    final backupButton = ElevatedButton.icon(
      icon: _isBackingUp
          ? const SizedBox(
              width: 16,
              height: 16,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : const Icon(Icons.backup_outlined),
      label: Text(
        _isBackingUp ? loc.t('backupInProgress') : loc.t('backupNow'),
      ),
      style: ElevatedButton.styleFrom(
        backgroundColor: AppColors.primary,
        foregroundColor: Colors.white,
      ),
      onPressed: (_isBackingUp || _isRestoring) ? null : _backupNow,
    );
    final titleBlock = Row(
      children: [
        Container(
          width: 44,
          height: 44,
          decoration: BoxDecoration(
            color: AppColors.primary,
            borderRadius: BorderRadius.circular(12),
          ),
          child: const Icon(
            Icons.cloud_outlined,
            color: Colors.white,
            size: 24,
          ),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                loc.t('backups'),
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                loc.t('backupsSubtitle'),
                style: const TextStyle(
                  color: AppColors.textSecondary,
                  fontSize: 13,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return LayoutBuilder(
      builder: (context, constraints) {
        if (constraints.maxWidth < 640) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              titleBlock,
              if (_service.isSupported) ...[
                const SizedBox(height: 12),
                backupButton,
              ],
            ],
          );
        }
        return Row(
          children: [
            Expanded(child: titleBlock),
            if (_service.isSupported) ...[
              const SizedBox(width: 16),
              backupButton,
            ],
          ],
        );
      },
    );
  }

  /// C-5.12 settings card: the C-5.10 section composition — a soft
  /// light-emerald panel carrying a white gear tile and the section
  /// title beside the form at 900 px or more of card width, stacked
  /// as a strip above the form below that. The form widgets
  /// (controllers, decorations, labels, the Save gating and the
  /// switch callback) are the pre-redesign ones, unchanged.
  Widget _buildSettingsCard(AppLocalizations loc) {
    return Card(
      elevation: 0,
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final wide = constraints.maxWidth >= 900;
          final titleText = Text(
            loc.t('backupSettings'),
            style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
          );
          final panel = Container(
            color: AppColors.lightEmerald,
            padding: EdgeInsets.all(wide ? 24 : 16),
            child: wide
                ? Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Container(
                        width: 48,
                        height: 48,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.settings_outlined,
                          color: AppColors.primary,
                          size: 26,
                        ),
                      ),
                      const SizedBox(height: 12),
                      titleText,
                    ],
                  )
                : Row(
                    children: [
                      Container(
                        width: 40,
                        height: 40,
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(12),
                        ),
                        child: const Icon(
                          Icons.settings_outlined,
                          color: AppColors.primary,
                          size: 22,
                        ),
                      ),
                      const SizedBox(width: 12),
                      Expanded(child: titleText),
                    ],
                  ),
          );
          // Form content width: card width minus the side panel
          // (wide) and the form's own 20dp padding each side.
          final formContentWidth =
              (wide ? constraints.maxWidth - 264 : constraints.maxWidth) - 40;
          final stackFields = formContentWidth < 560;
          final retentionField = TextField(
            controller: _retentionCtrl,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: loc.t('retentionCount'),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          );
          final intervalField = TextField(
            controller: _intervalCtrl,
            keyboardType: TextInputType.number,
            decoration: InputDecoration(
              labelText: loc.t('autoIntervalHours'),
              border: const OutlineInputBorder(),
              isDense: true,
            ),
          );
          final form = Padding(
            padding: const EdgeInsets.all(20),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                TextField(
                  controller: _directoryCtrl,
                  decoration: InputDecoration(
                    labelText: loc.t('backupDirectory'),
                    border: const OutlineInputBorder(),
                    isDense: true,
                  ),
                ),
                const SizedBox(height: 12),
                // Narrow forms: each numeric field gets the full
                // form width so its label stays fully readable
                // (the shared Row truncated both to "B..." on a
                // phone), with the switch on its own row.
                if (stackFields) ...[
                  retentionField,
                  const SizedBox(height: 12),
                  intervalField,
                  const SizedBox(height: 4),
                  Row(
                    children: [
                      Expanded(child: Text(loc.t('autoBackup'))),
                      Switch(
                        value: _autoEnabled,
                        activeThumbColor: Colors.white,
                        activeTrackColor: AppColors.primary,
                        onChanged: (v) => setState(() => _autoEnabled = v),
                      ),
                    ],
                  ),
                ] else
                  Row(
                    children: [
                      Expanded(child: retentionField),
                      const SizedBox(width: 12),
                      Expanded(child: intervalField),
                      const SizedBox(width: 12),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Flexible(child: Text(loc.t('autoBackup'))),
                          Switch(
                            value: _autoEnabled,
                            activeThumbColor: Colors.white,
                            activeTrackColor: AppColors.primary,
                            onChanged: (v) => setState(() => _autoEnabled = v),
                          ),
                        ],
                      ),
                    ],
                  ),
                const SizedBox(height: 12),
                Align(
                  alignment: AlignmentDirectional.centerEnd,
                  child: ElevatedButton(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: AppColors.primary,
                      foregroundColor: Colors.white,
                    ),
                    onPressed: (_settingsLoaded && !_isSavingSettings)
                        ? _saveSettings
                        : null,
                    child: Text(loc.t('save')),
                  ),
                ),
              ],
            ),
          );
          if (wide) {
            return IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SizedBox(width: 264, child: panel),
                  Expanded(child: form),
                ],
              ),
            );
          }
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [panel, form],
          );
        },
      ),
    );
  }

  /// C-5.12 history card: the section title moves inside a white
  /// container card (pastel storage tile + 'backupHistory'), with
  /// the unchanged history list in the card's expanded area.
  Widget _buildHistoryCard(AppLocalizations loc) {
    return Card(
      elevation: 0,
      color: Colors.white,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    color: AppColors.lightEmerald,
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(
                    Icons.storage_outlined,
                    color: AppColors.primary,
                    size: 22,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Text(
                    loc.t('backupHistory'),
                    style: const TextStyle(
                      fontSize: 16,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Expanded(child: _buildHistoryList(loc)),
          ],
        ),
      ),
    );
  }

  Widget _buildHistoryList(AppLocalizations loc) {
    return FutureBuilder<List<BackupHistoryEntry>>(
      future: _historyFuture,
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          // Phase E4 (finding F-7): the error branch gains a Retry
          // that re-runs the stored history load.
          return Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  localizedErrorMessage(loc, snapshot.error!),
                  style: const TextStyle(color: AppColors.error),
                ),
                const SizedBox(height: 12),
                ElevatedButton(
                  onPressed: _reloadHistory,
                  child: Text(loc.t('retry')),
                ),
              ],
            ),
          );
        }
        final entries = snapshot.data ?? const [];
        if (entries.isEmpty) {
          return Center(child: Text(loc.t('noBackupsFound')));
        }
        return ListView.separated(
          itemCount: entries.length,
          separatorBuilder: (_, _) => const SizedBox(height: 10),
          itemBuilder: (context, index) => _historyRow(loc, entries[index]),
        );
      },
    );
  }

  /// C-5.12 history row: pastel list icon, bold file name, the
  /// unchanged dateTime / size / trigger subtitle, the
  /// unchanged integrity badge mapping (sidecar 'ok' → Verified;
  /// anything else → unknown) and the two existing text actions.
  /// At 820 px or more of row width everything sits on one row;
  /// below that the badge and actions move to a second row so long
  /// file names never collide with them (C-5.11 pattern). The
  /// Restore button's disabled condition is unchanged.
  Widget _historyRow(AppLocalizations loc, BackupHistoryEntry entry) {
    final created = DateTime.fromMillisecondsSinceEpoch(entry.createdAtMs);
    final badge = entry.integrity == 'ok'
        ? StatusBadge.success(loc.t('backupIntegrityOk'))
        : StatusBadge.warning(loc.t('backupIntegrityUnknown'));
    final validateButton = TextButton(
      onPressed: () => _validate(entry),
      style: TextButton.styleFrom(foregroundColor: AppColors.primary),
      child: Text(loc.t('validateBackup')),
    );
    final restoreButton = TextButton(
      onPressed: (_isRestoring || _isBackingUp)
          ? null
          : () => _confirmRestore(entry),
      style: TextButton.styleFrom(foregroundColor: AppColors.primary),
      child: Text(loc.t('restoreBackup')),
    );
    final identity = Row(
      children: [
        const CircleAvatar(
          radius: 22,
          backgroundColor: AppColors.lightEmerald,
          child: Icon(
            Icons.view_list_outlined,
            color: AppColors.primary,
            size: 20,
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                entry.fileName,
                style: const TextStyle(
                  fontWeight: FontWeight.w700,
                  fontSize: 13.5,
                ),
              ),
              const SizedBox(height: 3),
              Text(
                '${AppFormatters.dateTime(created)} • '
                '${_formatSize(entry.sizeBytes)} • '
                '${_triggerLabel(loc, entry.trigger)}',
                style: const TextStyle(
                  fontSize: 12,
                  color: AppColors.textSecondary,
                ),
              ),
            ],
          ),
        ),
      ],
    );
    return Card(
      elevation: 0,
      color: Colors.white,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(12),
        side: const BorderSide(color: AppColors.border),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.maxWidth >= 820) {
              return Row(
                children: [
                  Expanded(child: identity),
                  const SizedBox(width: 12),
                  badge,
                  const SizedBox(width: 8),
                  validateButton,
                  restoreButton,
                ],
              );
            }
            return Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                identity,
                const SizedBox(height: 10),
                // C-10: a Wrap keeps the badge and the two
                // actions end-aligned on one line wherever they
                // fit and flows them to a second line at phone
                // widths instead of overflowing.
                Wrap(
                  alignment: WrapAlignment.end,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    badge,
                    const SizedBox(width: 8),
                    validateButton,
                    restoreButton,
                  ],
                ),
              ],
            );
          },
        ),
      ),
    );
  }
}
