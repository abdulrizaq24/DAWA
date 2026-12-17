// Migrates a standalone database FILE in place by opening it with
// the production `AppDatabase` (Completion Phase A).
//
// Used by `RestoreService` on a THROWAWAY COPY of a V3 backup: Drift
// runs the supported V3 → V4 `onUpgrade` while the file is opened,
// and the migrated copy is then put through the standard C-1/C-2
// validation before it may replace anything. The original backup
// file is never opened this way.
//
// IO platforms get the real implementation
// (`candidate_migrator_io.dart`); everywhere else opening a raw file
// is impossible and the stub throws — restore is unsupported on
// those platforms anyway (C-2).
export 'candidate_migrator_stub.dart'
    if (dart.library.io) 'candidate_migrator_io.dart';
