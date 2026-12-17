import 'dart:io';

import 'package:path_provider/path_provider.dart';

/// Writes [bytes] to a file named [fileName] in the application
/// documents directory and returns the full file path.
Future<String> saveExportFile(
  String fileName,
  List<int> bytes, {
  String mimeType = 'application/octet-stream',
}) async {
  final dir = await getApplicationDocumentsDirectory();
  final filePath = '${dir.path}/$fileName';
  final file = File(filePath);
  await file.writeAsBytes(bytes);
  return filePath;
}
