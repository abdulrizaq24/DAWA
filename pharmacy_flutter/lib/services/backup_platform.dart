// Platform-specific backup operations (Milestone C-1).
//
// On IO platforms backups operate on real files via `dart:io` — see
// `backup_platform_io.dart`. On web the database lives in a WASM /
// IndexedDB virtual filesystem with no file to copy, so backups are
// explicitly unsupported — see `backup_platform_web.dart`.
export 'backup_platform_stub.dart'
    if (dart.library.io) 'backup_platform_io.dart'
    if (dart.library.js_interop) 'backup_platform_web.dart';
