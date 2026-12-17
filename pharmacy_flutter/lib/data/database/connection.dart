// Platform-specific database connection.
//
// PharmaCare V2 is the sole supported database architecture on every
// platform. On IO platforms (Windows, Android, Linux, macOS) this opens
// the native SQLite V2 file — see `connection_io.dart`. On web the same
// V2 schema is opened in the browser via WasmDatabase — see
// `connection_web.dart`.
export 'connection_stub.dart'
    if (dart.library.io) 'connection_io.dart'
    if (dart.library.js_interop) 'connection_web.dart';
