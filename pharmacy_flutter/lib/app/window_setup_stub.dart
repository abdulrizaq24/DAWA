/// Stub used when neither `dart:io` nor web interop is available. The
/// conditional export in `window_setup.dart` always selects a real
/// implementation on supported platforms.
Future<void> setupDesktopWindow() async {}
