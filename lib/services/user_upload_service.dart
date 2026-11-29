import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import 'auth_service.dart';

/// Where a private upload belongs inside the `user-uploads` bucket.
enum UserUploadFolder { reports, feedback }

/// Uploads report photos and feedback attachments to the private
/// `user-uploads` bucket at `{uid}/{folder}/{file}` (storage RLS only allows
/// a signed-in user to write under their own uid, max 20 files/day).
/// Admins read them through signed URLs in the web admin.
class UserUploadService {
  static bool _supabaseAvailable = AppConfig.hasSupabase;

  /// Test hook: replaces the storage upload. Receives the target path.
  @visibleForTesting
  static Future<void> Function(String path, Uint8List bytes, String mime)?
  fakeUpload;

  @visibleForTesting
  static void enableForTesting() => _supabaseAvailable = true;

  @visibleForTesting
  static void resetForTesting() {
    fakeUpload = null;
    _supabaseAvailable = AppConfig.hasSupabase;
  }

  static const _mimeByExt = {
    'jpg': 'image/jpeg',
    'jpeg': 'image/jpeg',
    'png': 'image/png',
    'webp': 'image/webp',
    'pdf': 'application/pdf',
  };

  /// Content type for a file name, or null when the bucket would reject it.
  static String? mimeTypeFor(String fileName) {
    final dot = fileName.lastIndexOf('.');
    if (dot < 0) return null;
    return _mimeByExt[fileName.substring(dot + 1).toLowerCase()];
  }

  static bool get isSignedIn => AuthService.currentUser != null;

  /// Uploads [files] and returns their storage paths (in order).
  /// Throws when not signed in, a file type is unsupported, or upload fails.
  static Future<List<String>> uploadAll(
    UserUploadFolder folder,
    List<File> files,
  ) async {
    if (files.isEmpty) return const [];
    if (!_supabaseAvailable) throw StateError('Supabase not configured');
    final uid = AuthService.currentUser?.id;
    if (uid == null) throw StateError('Sign in to attach files');

    final stamp = DateTime.now().millisecondsSinceEpoch;
    final paths = <String>[];
    for (var i = 0; i < files.length; i++) {
      final file = files[i];
      final mime = mimeTypeFor(file.path);
      if (mime == null) {
        throw ArgumentError('Unsupported file type: ${file.path}');
      }
      final ext = file.path.substring(file.path.lastIndexOf('.') + 1);
      final path = '$uid/${folder.name}/${stamp}_$i.${ext.toLowerCase()}';
      final bytes = await file.readAsBytes();
      if (fakeUpload != null) {
        await fakeUpload!(path, bytes, mime);
      } else {
        await Supabase.instance.client.storage
            .from('user-uploads')
            .uploadBinary(
              path,
              bytes,
              fileOptions: FileOptions(contentType: mime, upsert: false),
            );
      }
      paths.add(path);
    }
    return paths;
  }
}
