import 'dart:convert';
import 'dart:io';

import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import '../models/feedback.dart';
import 'auth_service.dart';
import 'user_upload_service.dart';

/// Sends feedback to the server so admins can read it (web admin → Feedback).
abstract class FeedbackRemote {
  Future<void> submit({
    required String barcode,
    required String message,
    String? productName,
    List<String> attachments,
  });
}

/// `user_feedback` row + attachments in the private `user-uploads` bucket.
/// Attachments require a signed-in user (storage RLS); text works anonymously.
class SupabaseFeedbackRemote implements FeedbackRemote {
  /// [insertRow] and [appVersion] are injectable for tests; by default the row
  /// goes to Supabase and the version comes from the platform package info.
  const SupabaseFeedbackRemote({this.insertRow, this.appVersion});

  final Future<void> Function(Map<String, dynamic> row)? insertRow;
  final Future<String?> Function()? appVersion;

  static Future<String?> _platformAppVersion() async {
    try {
      final info = await PackageInfo.fromPlatform();
      return '${info.version}+${info.buildNumber}';
    } catch (_) {
      return null;
    }
  }

  static Future<void> _insertIntoSupabase(Map<String, dynamic> row) =>
      Supabase.instance.client.from('user_feedback').insert(row);

  @override
  Future<void> submit({
    required String barcode,
    required String message,
    String? productName,
    List<String> attachments = const [],
  }) async {
    await AuthService.ensureInitialized();
    final uid = AuthService.currentUser?.id;
    final paths = attachments.isEmpty
        ? const <String>[]
        : await UserUploadService.uploadAll(
            UserUploadFolder.feedback,
            attachments.map(File.new).toList(),
          );
    final version = await (appVersion ?? _platformAppVersion)();
    await (insertRow ?? _insertIntoSupabase)({
      'barcode': barcode,
      if (productName != null && productName.isNotEmpty)
        'product_name': productName,
      'message': message,
      'attachment_paths': paths,
      'user_id': ?uid,
      'app_version': ?version,
      'platform': Platform.operatingSystem,
    });
  }
}

class FeedbackService {
  static const String _feedbacksKey = 'feedbacks';
  static const String _nextIdKey = 'next_feedback_id';

  /// Max attachments per feedback (matches the DB constraint).
  static const int maxAttachments = 5;

  FeedbackService({FeedbackRemote? remote})
    : _remote =
          remote ??
          (AppConfig.hasSupabase ? const SupabaseFeedbackRemote() : null);

  final FeedbackRemote? _remote;

  Future<List<FeedbackItem>> getFeedbacksForBarcode(String barcode) async {
    final prefs = await SharedPreferences.getInstance();
    final feedbacksJson = prefs.getStringList(_feedbacksKey) ?? [];

    return feedbacksJson
        .map((json) => FeedbackItem.fromJson(jsonDecode(json)))
        .where((feedback) => feedback.barcode == barcode)
        .toList()
      ..sort((a, b) => b.submittedAt.compareTo(a.submittedAt));
  }

  /// Sends feedback to the server (when configured) and keeps a local copy
  /// for the result screen history. Throws if the server submission fails,
  /// so the caller can keep the dialog open.
  Future<void> addFeedback(
    String barcode,
    String userFeedback, {
    List<String> attachments = const [],
    String? productName,
  }) async {
    await _remote?.submit(
      barcode: barcode,
      message: userFeedback,
      productName: productName,
      attachments: attachments,
    );
    final prefs = await SharedPreferences.getInstance();
    final nextId = prefs.getInt(_nextIdKey) ?? 1;

    final feedback = FeedbackItem(
      id: nextId.toString(),
      barcode: barcode,
      userFeedback: userFeedback,
      submittedAt: DateTime.now(),
      attachments: attachments,
    );

    final feedbacksJson = prefs.getStringList(_feedbacksKey) ?? [];
    feedbacksJson.add(jsonEncode(feedback.toJson()));

    await prefs.setStringList(_feedbacksKey, feedbacksJson);
    await prefs.setInt(_nextIdKey, nextId + 1);
  }

  Future<void> addProducerReply(String feedbackId, String reply) async {
    final prefs = await SharedPreferences.getInstance();
    final feedbacksJson = prefs.getStringList(_feedbacksKey) ?? [];

    final updatedFeedbacks = feedbacksJson.map((json) {
      final feedback = FeedbackItem.fromJson(jsonDecode(json));
      if (feedback.id == feedbackId) {
        return jsonEncode(
          FeedbackItem(
            id: feedback.id,
            barcode: feedback.barcode,
            userFeedback: feedback.userFeedback,
            submittedAt: feedback.submittedAt,
            producerReply: reply,
            repliedAt: DateTime.now(),
            attachments: feedback.attachments,
          ).toJson(),
        );
      }
      return json;
    }).toList();

    await prefs.setStringList(_feedbacksKey, updatedFeedbacks);
  }

  Future<void> addAttachment(String feedbackId, String attachmentPath) async {
    final prefs = await SharedPreferences.getInstance();
    final feedbacksJson = prefs.getStringList(_feedbacksKey) ?? [];

    final updatedFeedbacks = feedbacksJson.map((json) {
      final feedback = FeedbackItem.fromJson(jsonDecode(json));
      if (feedback.id == feedbackId) {
        final newAttachments = List<String>.from(feedback.attachments)
          ..add(attachmentPath);
        return jsonEncode(
          FeedbackItem(
            id: feedback.id,
            barcode: feedback.barcode,
            userFeedback: feedback.userFeedback,
            submittedAt: feedback.submittedAt,
            producerReply: feedback.producerReply,
            repliedAt: feedback.repliedAt,
            attachments: newAttachments,
          ).toJson(),
        );
      }
      return json;
    }).toList();

    await prefs.setStringList(_feedbacksKey, updatedFeedbacks);
  }
}
