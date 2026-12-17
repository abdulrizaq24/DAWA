import 'dart:io';

import 'package:drift/native.dart';

import '../data/database/database.dart';

/// Opens the SQLite file at [path] with the production
/// [AppDatabase] and forces the open with a trivial query, so Drift
/// runs its migration strategy (today: the stepwise `onUpgrade`
/// chain, V2 → V3 → V4) and updates `user_version`
/// before the file is closed again.
///
/// Throws whatever the open/migration throws — a file that is not a
/// genuine database of a supported older version fails here, and
/// the caller (`RestoreService`) aborts the restore with the active
/// database untouched.
Future<void> migrateCandidateDatabaseFile(String path) async {
  final db = AppDatabase(NativeDatabase(File(path)));
  try {
    // Any real query forces Drift to open the file (and migrate it)
    // before answering.
    await db.customSelect('SELECT 1').get();
  } finally {
    await db.close();
  }
}
