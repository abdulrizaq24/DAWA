// Desktop window setup, split by platform: the real window_manager
// based setup runs on IO platforms (`window_setup_io.dart`); on web
// there is no window to manage, so it is a no-op
// (`window_setup_web.dart`).
export 'window_setup_stub.dart'
    if (dart.library.io) 'window_setup_io.dart'
    if (dart.library.js_interop) 'window_setup_web.dart';
