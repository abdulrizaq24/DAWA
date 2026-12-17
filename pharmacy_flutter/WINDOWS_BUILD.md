# Building DAWA for Windows

The app **cannot be built for Windows on Linux/macOS** — Flutter Windows
desktop targets require a Windows host with Visual Studio's C++ toolchain.
All plugins used by this app (sqlite3_flutter_libs, window_manager,
screen_retriever, printing/pdf stack, etc.) ship Windows implementations,
so nothing in the dependency set blocks a Windows build. Two routes:

## Route A — GitHub Actions (no Windows PC needed)

`.github/workflows/build.yml` in this repo builds on `windows-latest`:

- job `windows`: `flutter analyze` → `flutter test` →
  `flutter build windows --release`, then packages the Release folder with
  Inno Setup (`installer/dawa.iss`).
- Artifacts per run: `dawa-windows-portable` (zip of the Release
  folder) and `dawa-windows-installer` (`DAWA-Setup-1.0.0.exe`).
- job `android`: release APK for arm64 (matches `abiFilters`).

Trigger it from the Actions tab (`workflow_dispatch`), on push to `main`,
or by pushing a `v*` tag.

## Route B — Local Windows 11 machine

Prerequisites:

1. **Flutter SDK** (stable) — https://docs.flutter.dev/get-started/install/windows
2. **Visual Studio 2022** (Community is fine) with the workload
   **"Desktop development with C++"** installed — the Windows runner is
   native C++/CMake; VS Code alone is not enough.
3. **Developer Mode ON** (Settings → Privacy & security → For developers) —
   required for plugin symlink support during build.
4. Optional, for the installer: **Inno Setup 6** — https://jrsoftware.org/isdl.php

Build:

```bat
flutter config --enable-windows-desktop
flutter pub get
flutter build windows --release
```

Output (portable, run `pharmacy_flutter.exe` from the folder):

```
build\windows\x64\runner\Release\
```

Installer (single `.exe` setup):

```bat
"C:\Program Files (x86)\Inno Setup 6\ISCC.exe" installer\dawa.iss
:: -> installer\Output\DAWA-Setup-1.0.0.exe
```

## Runtime notes

- User data lives outside the install folder: the SQLite database
  (`pharmacy_offline_v2.sqlite`) is created in the user's documents
  directory, so reinstalling/upgrading the app does not delete data.
  A pre-v2 database (`pharmacy_offline.sqlite`) is migrated automatically
  on first launch; the original file is left untouched.
- The Visual C++ runtime DLLs the app needs are bundled into the Release
  folder by the Flutter build itself — no separate redistributable install
  is required for the portable build, and the Inno installer ships the
  same folder contents.
