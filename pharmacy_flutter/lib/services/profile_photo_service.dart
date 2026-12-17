import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../core/errors/exceptions.dart';

/// Local storage and validation for user profile photos (Feature C).
///
/// Photos live under the application documents directory:
/// `<documents>/profile_photos/<userId>.<ext>`. The database stores
/// only the RELATIVE path (`profile_photos/<userId>.<ext>`), so the
/// database file stays portable across machines and install paths.
///
/// Validation is done entirely from the file bytes — the extension
/// alone is never trusted:
/// - extension must be jpg, jpeg, or png;
/// - magic bytes must match the claimed format (JPEG `FF D8 FF`,
///   PNG `89 50 4E 47 0D 0A 1A 0A`);
/// - size must not exceed [maxPhotoBytes] (2 MiB);
/// - dimensions are parsed from the image header (PNG IHDR, JPEG
///   SOF0/SOF2 segment scan) and each side must be within
///   [minDimension]..[maxDimension] pixels;
/// - anything unparseable is rejected as corrupted.
///
/// Writes are atomic: the photo is first written to a temp file in
/// the same directory and then renamed over the destination, so a
/// crash mid-write never leaves a truncated photo behind.
class ProfilePhotoService {
  final Future<Directory> Function() _documentsDirProvider;

  ProfilePhotoService({Future<Directory> Function()? documentsDirProvider})
    : _documentsDirProvider =
          documentsDirProvider ?? getApplicationDocumentsDirectory;

  /// Subdirectory (inside the documents directory) holding all photos.
  static const String photosDirName = 'profile_photos';

  /// Maximum accepted photo size: 2 MiB.
  static const int maxPhotoBytes = 2 * 1024 * 1024;

  /// Accepted dimension range per side, in pixels.
  static const int minDimension = 16;
  static const int maxDimension = 4096;

  static const Set<String> _jpegExtensions = {'jpg', 'jpeg'};

  /// Validates the image at [sourcePath] and returns its normalized
  /// extension ('jpg' or 'png') and parsed dimensions.
  ///
  /// Throws [ProfilePhotoException] with a machine-readable `code`
  /// for every rejection.
  Future<({String extension, int width, int height})> validatePhoto(
    String sourcePath,
  ) async {
    final file = File(sourcePath);
    if (!await file.exists()) {
      throw const ProfilePhotoException(
        'The selected photo file does not exist.',
        'photoMissing',
      );
    }
    final declaredExt = p
        .extension(sourcePath)
        .toLowerCase()
        .replaceFirst('.', '');
    final isJpeg = _jpegExtensions.contains(declaredExt);
    final isPng = declaredExt == 'png';
    if (!isJpeg && !isPng) {
      throw const ProfilePhotoException(
        'Only JPG and PNG photos are supported.',
        'photoUnsupportedFormat',
      );
    }

    final size = await file.length();
    if (size > maxPhotoBytes) {
      throw const ProfilePhotoException(
        'The photo is larger than 2 MB.',
        'photoTooLarge',
      );
    }
    final bytes = await file.readAsBytes();

    final String extension;
    final ({int width, int height}) dimensions;
    try {
      if (isJpeg) {
        if (!_hasJpegMagic(bytes)) {
          throw const ProfilePhotoException(
            'The file is not a valid JPEG image.',
            'photoCorrupt',
          );
        }
        dimensions = _jpegDimensions(bytes);
        extension = 'jpg';
      } else {
        if (!_hasPngMagic(bytes)) {
          throw const ProfilePhotoException(
            'The file is not a valid PNG image.',
            'photoCorrupt',
          );
        }
        dimensions = _pngDimensions(bytes);
        extension = 'png';
      }
    } on RangeError {
      // A truncated header that passed the magic check is simply a
      // corrupted image — never leak a raw RangeError to callers.
      throw const ProfilePhotoException(
        'The image file is corrupted.',
        'photoCorrupt',
      );
    }

    if (dimensions.width < minDimension ||
        dimensions.width > maxDimension ||
        dimensions.height < minDimension ||
        dimensions.height > maxDimension) {
      throw const ProfilePhotoException(
        'Photo dimensions must be between 16 and 4096 pixels per side.',
        'photoBadDimensions',
      );
    }
    return (
      extension: extension,
      width: dimensions.width,
      height: dimensions.height,
    );
  }

  /// Validates and stores the photo at [sourcePath] for [userId],
  /// returning the RELATIVE path to persist in `users.avatar_path`
  /// (`profile_photos/<userId>.<ext>`).
  ///
  /// When [previousRelativePath] names an older photo with a
  /// different filename, that file is deleted after the new one is
  /// safely in place, so replacing a photo never orphans the old one.
  Future<String> storePhoto({
    required String userId,
    required String sourcePath,
    String? previousRelativePath,
  }) async {
    final validated = await validatePhoto(sourcePath);
    final documentsDir = await _documentsDirProvider();
    final photosDir = Directory(p.join(documentsDir.path, photosDirName));
    await photosDir.create(recursive: true);

    final fileName = '$userId.${validated.extension}';
    final destination = File(p.join(photosDir.path, fileName));
    final tempFile = File(
      p.join(photosDir.path, '.$userId.${validated.extension}.tmp'),
    );
    await File(sourcePath).copy(tempFile.path);
    await tempFile.rename(destination.path);

    final relativePath = '$photosDirName/$fileName';
    if (previousRelativePath != null && previousRelativePath != relativePath) {
      await deletePhoto(previousRelativePath);
    }
    return relativePath;
  }

  /// Deletes the photo file named by a stored relative path.
  /// Missing files are ignored (the database column is the source of
  /// truth; a missing file simply renders the initials avatar).
  Future<void> deletePhoto(String relativePath) async {
    final file = await resolveFile(relativePath);
    if (file != null && await file.exists()) {
      await file.delete();
    }
  }

  /// Resolves a stored relative path to an absolute [File], or null
  /// when [relativePath] is null/empty. The returned file may not
  /// exist — callers check.
  Future<File?> resolveFile(String? relativePath) async {
    if (relativePath == null || relativePath.isEmpty) return null;
    final documentsDir = await _documentsDirProvider();
    return File(p.join(documentsDir.path, relativePath));
  }

  /// Resolves a stored relative path to a file that EXISTS on disk,
  /// or null — the exact condition under which the UI renders the
  /// photo instead of the initials fallback.
  Future<File?> resolveExistingFile(String? relativePath) async {
    final file = await resolveFile(relativePath);
    if (file == null) return null;
    return await file.exists() ? file : null;
  }

  // ---------------------------------------------------------------------
  // Header parsing
  // ---------------------------------------------------------------------

  bool _hasJpegMagic(List<int> bytes) =>
      bytes.length >= 3 &&
      bytes[0] == 0xFF &&
      bytes[1] == 0xD8 &&
      bytes[2] == 0xFF;

  bool _hasPngMagic(List<int> bytes) {
    const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
    if (bytes.length < signature.length) return false;
    for (var i = 0; i < signature.length; i++) {
      if (bytes[i] != signature[i]) return false;
    }
    return true;
  }

  /// PNG dimensions live in the IHDR chunk: width and height are
  /// big-endian uint32 at bytes 16..24 (after the 8-byte signature,
  /// the 4-byte chunk length, and the 4-byte 'IHDR' type).
  ({int width, int height}) _pngDimensions(List<int> bytes) {
    if (bytes.length < 24 ||
        bytes[12] != 0x49 || // I
        bytes[13] != 0x48 || // H
        bytes[14] != 0x44 || // D
        bytes[15] != 0x52) {
      // R
      throw const ProfilePhotoException(
        'The PNG image is corrupted.',
        'photoCorrupt',
      );
    }
    int be32(int offset) =>
        (bytes[offset] << 24) |
        (bytes[offset + 1] << 16) |
        (bytes[offset + 2] << 8) |
        bytes[offset + 3];
    return (width: be32(16), height: be32(20));
  }

  /// JPEG dimensions live in a Start-Of-Frame segment (SOF0 `C0` or
  /// SOF2 `C2`): after the marker and its 2-byte length come 1 byte
  /// of precision, then height and width as big-endian uint16. The
  /// scan walks segment by segment; anything malformed is corrupt.
  ({int width, int height}) _jpegDimensions(List<int> bytes) {
    var offset = 2; // skip SOI (FF D8)
    while (offset + 4 <= bytes.length) {
      if (bytes[offset] != 0xFF) {
        throw const ProfilePhotoException(
          'The JPEG image is corrupted.',
          'photoCorrupt',
        );
      }
      var marker = bytes[offset + 1];
      // Skip padding bytes (repeated FF) and standalone markers.
      while (marker == 0xFF && offset + 2 < bytes.length) {
        offset++;
        marker = bytes[offset + 1];
      }
      if (marker == 0xD8 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7)) {
        offset += 2;
        continue;
      }
      if (marker == 0xD9 || marker == 0xDA) break; // EOI / SOS: no SOF found
      final segmentLength = (bytes[offset + 2] << 8) | bytes[offset + 3];
      if (segmentLength < 2) {
        throw const ProfilePhotoException(
          'The JPEG image is corrupted.',
          'photoCorrupt',
        );
      }
      if (marker == 0xC0 || marker == 0xC2) {
        if (offset + 9 > bytes.length) {
          throw const ProfilePhotoException(
            'The JPEG image is corrupted.',
            'photoCorrupt',
          );
        }
        final height = (bytes[offset + 5] << 8) | bytes[offset + 6];
        final width = (bytes[offset + 7] << 8) | bytes[offset + 8];
        return (width: width, height: height);
      }
      offset += 2 + segmentLength;
    }
    throw const ProfilePhotoException(
      'The JPEG image is corrupted.',
      'photoCorrupt',
    );
  }
}
