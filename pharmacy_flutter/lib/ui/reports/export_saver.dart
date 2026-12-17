// Saving an exported report file, split by platform: on IO platforms
// the file is written to the documents directory
// (`export_saver_io.dart`); on web the browser downloads it
// (`export_saver_web.dart`). Both return a display string the page
// shows in its success message — the full file path on IO, the file
// name on web.
export 'export_saver_stub.dart'
    if (dart.library.io) 'export_saver_io.dart'
    if (dart.library.js_interop) 'export_saver_web.dart';
