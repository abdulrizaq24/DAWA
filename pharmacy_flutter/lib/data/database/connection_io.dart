import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqlite3_flutter_libs/sqlite3_flutter_libs.dart';

import '../../services/backup_platform_io.dart';
import '../../services/restore_recovery.dart';

/// The one and only database file. PharmaCare V2 is the sole supported
/// database architecture: there is no legacy database detection and no
/// migration path from any earlier format. A fresh install creates this
/// file via Drift `onCreate`; existing V2 files are opened in place.
const String _databaseFileName = 'pharmacy_offline_v2.sqlite';

LazyDatabase openConnection() {
  return LazyDatabase(() async {
    final dbFolder = await getApplicationDocumentsDirectory();

    // Milestone C-2 addition: interrupted-restore recovery. If a
    // restore died mid-swap, the canonical file may be missing while
    // the pre-restore set still holds the complete original database;
    // put it back BEFORE the database is constructed, or Drift's
    // onCreate would silently mint a fresh empty database over the
    // gap. Runs (and no-ops) on every start; see RestoreRecovery.
    await RestoreRecovery.checkAndRecover(
      platform: const IoBackupPlatform(),
      databaseDirectory: dbFolder.path,
      databaseFileName: _databaseFileName,
    );

    final file = File(p.join(dbFolder.path, _databaseFileName));

    if (Platform.isAndroid) {
      await applyWorkaroundToOpenSqlite3OnOldAndroidVersions();
    }

    return NativeDatabase.createInBackground(
      file,
      setup: (rawDb) {
        rawDb.execute('PRAGMA journal_mode = WAL;');
        rawDb.execute('PRAGMA foreign_keys = ON;');
        rawDb.execute('PRAGMA synchronous = NORMAL;');
      },
    );
  });
}
