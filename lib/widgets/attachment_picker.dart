import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../localization/app_localizations.dart';

/// Re-encode settings for photos attached to reports / feedback: small enough
/// for the 5 MB bucket limit, sharp enough to read an ingredient list.
const double kAttachmentMaxDimension = 1600;
const int kAttachmentImageQuality = 70;

enum _AttachmentSource { camera, gallery, pdf }

/// Test hook: bypasses the sheet and pickers.
@visibleForTesting
Future<List<File>> Function({required int remaining, required bool allowPdf})?
fakePickAttachments;

/// Bottom sheet offering Take photo / Choose from gallery (and PDF when
/// [allowPdf]). Returns at most [remaining] files; empty when cancelled.
Future<List<File>> pickAttachments(
  BuildContext context, {
  required int remaining,
  bool allowPdf = false,
}) async {
  if (fakePickAttachments != null) {
    return fakePickAttachments!(remaining: remaining, allowPdf: allowPdf);
  }
  if (remaining <= 0) return const [];
  final loc = AppLocalizations.of(context);
  final source = await showModalBottomSheet<_AttachmentSource>(
    context: context,
    builder: (ctx) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.camera_alt_outlined),
            title: Text(loc.photoTakePhoto),
            onTap: () => Navigator.pop(ctx, _AttachmentSource.camera),
          ),
          ListTile(
            leading: const Icon(Icons.photo_library_outlined),
            title: Text(loc.photoChooseFromGallery),
            onTap: () => Navigator.pop(ctx, _AttachmentSource.gallery),
          ),
          if (allowPdf)
            ListTile(
              leading: const Icon(Icons.picture_as_pdf_outlined),
              title: Text(loc.attachPdfFile),
              onTap: () => Navigator.pop(ctx, _AttachmentSource.pdf),
            ),
        ],
      ),
    ),
  );
  if (source == null) return const [];

  try {
    final picker = ImagePicker();
    switch (source) {
      case _AttachmentSource.camera:
        final shot = await picker.pickImage(
          source: ImageSource.camera,
          maxWidth: kAttachmentMaxDimension,
          maxHeight: kAttachmentMaxDimension,
          imageQuality: kAttachmentImageQuality,
        );
        return shot == null ? const [] : [File(shot.path)];
      case _AttachmentSource.gallery:
        // Opens the photo gallery (not the file browser).
        final picked = remaining == 1
            ? [
                ?await picker.pickImage(
                  source: ImageSource.gallery,
                  maxWidth: kAttachmentMaxDimension,
                  maxHeight: kAttachmentMaxDimension,
                  imageQuality: kAttachmentImageQuality,
                ),
              ]
            : await picker.pickMultiImage(
                maxWidth: kAttachmentMaxDimension,
                maxHeight: kAttachmentMaxDimension,
                imageQuality: kAttachmentImageQuality,
                limit: remaining,
              );
        return picked.take(remaining).map((x) => File(x.path)).toList();
      case _AttachmentSource.pdf:
        final result = await FilePicker.platform.pickFiles(
          allowMultiple: remaining > 1,
          type: FileType.custom,
          allowedExtensions: const ['pdf'],
        );
        return (result?.files ?? const <PlatformFile>[])
            .map((f) => f.path)
            .whereType<String>()
            .take(remaining)
            .map(File.new)
            .toList();
    }
  } catch (e) {
    debugPrint('pickAttachments error: $e');
    if (context.mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(loc.cameraError)));
    }
    return const [];
  }
}
