/// Stub used when neither `dart:io` nor web interop is available. The
/// conditional export in `export_saver.dart` always selects a real
/// implementation on supported platforms.
Future<String> saveExportFile(
  String fileName,
  List<int> bytes, {
  String mimeType = 'application/octet-stream',
}) {
  throw UnsupportedError('File export is not supported on this platform.');
}
