import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../providers/app_providers.dart';

/// A user's avatar (Feature C): the profile photo when one is stored
/// AND its file still exists on disk, otherwise the user's initial
/// in a tinted circle — the exact fallback the app used before photos
/// existed.
///
/// Resolution is asynchronous (the stored path is relative to the
/// application documents directory); the initials render while it is
/// in flight and whenever resolution fails for any reason, so a
/// missing photo file can never break a page.
class UserAvatar extends ConsumerStatefulWidget {
  /// Stored relative photo path (`profile_photos/<userId>.<ext>`),
  /// or null when the user has no photo.
  final String? avatarPath;
  final String name;
  final double radius;
  final Color backgroundColor;
  final Color foregroundColor;
  final double? fontSize;

  const UserAvatar({
    super.key,
    required this.avatarPath,
    required this.name,
    required this.radius,
    required this.backgroundColor,
    required this.foregroundColor,
    this.fontSize,
  });

  @override
  ConsumerState<UserAvatar> createState() => _UserAvatarState();
}

class _UserAvatarState extends ConsumerState<UserAvatar> {
  File? _photoFile;

  @override
  void initState() {
    super.initState();
    _resolve();
  }

  @override
  void didUpdateWidget(UserAvatar oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.avatarPath != widget.avatarPath) {
      _photoFile = null;
      _resolve();
    }
  }

  Future<void> _resolve() async {
    final path = widget.avatarPath;
    if (path == null || path.isEmpty) return;
    try {
      final file = await ref
          .read(profilePhotoServiceProvider)
          .resolveExistingFile(path);
      if (mounted && widget.avatarPath == path) {
        setState(() => _photoFile = file);
      }
    } catch (_) {
      // Any storage failure falls back to the initials avatar.
    }
  }

  @override
  Widget build(BuildContext context) {
    final initial = widget.name.isNotEmpty ? widget.name[0].toUpperCase() : 'U';
    return CircleAvatar(
      radius: widget.radius,
      backgroundColor: widget.backgroundColor,
      backgroundImage: _photoFile != null ? FileImage(_photoFile!) : null,
      child: _photoFile != null
          ? null
          : Text(
              initial,
              style: TextStyle(
                color: widget.foregroundColor,
                fontWeight: FontWeight.bold,
                fontSize: widget.fontSize,
              ),
            ),
    );
  }
}
