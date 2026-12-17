import 'package:drift/drift.dart';
import 'package:drift/wasm.dart';
import 'package:sqlite3/wasm.dart';

/// Web connection: the application database (same [AppDatabase]
/// schema, `schemaVersion` 4) backed by the sqlite3 WebAssembly module,
/// persisted in the browser through an IndexedDB virtual file system.
///
/// The `sqlite3.wasm` binary is served from the app's `web/` folder next
/// to `index.html`.
LazyDatabase openConnection() {
  return LazyDatabase(() async {
    final sqlite3 = await WasmSqlite3.loadFromUrl(Uri.parse('sqlite3.wasm'));
    final fileSystem = await IndexedDbFileSystem.open(
      dbName: 'pharmacare_web_db',
    );
    sqlite3.registerVirtualFileSystem(fileSystem, makeDefault: true);

    return WasmDatabase(
      sqlite3: sqlite3,
      path: 'pharmacy_offline_v2.sqlite',
      fileSystem: fileSystem,
      setup: (rawDb) {
        rawDb.execute('PRAGMA foreign_keys = ON;');
      },
    );
  });
}
