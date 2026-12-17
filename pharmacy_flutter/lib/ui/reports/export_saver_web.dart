import 'dart:js_interop';
import 'dart:typed_data';

extension type _Blob._(JSObject _) implements JSObject {
  external factory _Blob(JSArray<JSUint8Array> parts, _BlobOptions options);
}

extension type _BlobOptions._(JSObject _) implements JSObject {
  external factory _BlobOptions({String type});
}

extension type _AnchorElement._(JSObject _) implements JSObject {
  external set href(String value);
  external set download(String value);
  external void click();
}

@JS('document.createElement')
external _AnchorElement _createElement(String tagName);

@JS('URL.createObjectURL')
external String _createObjectUrl(JSObject blob);

@JS('URL.revokeObjectURL')
external void _revokeObjectUrl(String url);

/// Triggers a browser download of [bytes] as [fileName] and returns the
/// file name for the page's success message.
Future<String> saveExportFile(
  String fileName,
  List<int> bytes, {
  String mimeType = 'application/octet-stream',
}) async {
  final blob = _Blob(
    [Uint8List.fromList(bytes).toJS].toJS,
    _BlobOptions(type: mimeType),
  );
  final url = _createObjectUrl(blob);
  final anchor = _createElement('a')
    ..href = url
    ..download = fileName;
  anchor.click();
  _revokeObjectUrl(url);
  return fileName;
}
