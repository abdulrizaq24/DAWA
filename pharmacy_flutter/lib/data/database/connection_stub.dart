import 'package:drift/drift.dart';

/// Stub connection used when neither `dart:io` nor web interop is
/// available. The conditional export in `connection.dart` always selects
/// a real implementation on supported platforms.
LazyDatabase openConnection() {
  throw UnsupportedError(
    'Database connections are not supported on this platform.',
  );
}
