import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'package:supabase_flutter/supabase_flutter.dart';

import '../config.dart';
import 'auth_service.dart';
import 'user_upload_service.dart';

enum ExpectedResult { halal, haram, suspicious, requiresCert, nonFood, unknown }

extension ExpectedResultValue on ExpectedResult {
  String get value {
    switch (this) {
      case ExpectedResult.halal:
        return 'halal';
      case ExpectedResult.haram:
        return 'haram';
      case ExpectedResult.suspicious:
        return 'suspicious';
      case ExpectedResult.requiresCert:
        return 'requires_cert';
      case ExpectedResult.nonFood:
        return 'non_food';
      case ExpectedResult.unknown:
        return 'unknown';
    }
  }
}

class IssueReportResult {
  final bool success;
  final String? issueUrl;
  final int? issueNumber;

  const IssueReportResult({
    required this.success,
    this.issueUrl,
    this.issueNumber,
  });
}

class IssueReportService {
  /// Minimum explanation length; the edge function enforces the same rule
  /// for clients that send `clientVersion`.
  static const int minNoteLength = 10;

  /// Max photos per report (matches the DB constraint).
  static const int maxPhotos = 3;

  /// Sent so the edge function applies current validation (required note).
  static const String clientVersion = 'app-2';

  static http.Client _httpClient = http.Client();
  static bool _supabaseAvailable = AppConfig.hasSupabase;

  /// Test hook: the signed-in user's access token (null = anonymous).
  @visibleForTesting
  static String? Function()? fakeAccessToken;

  static bool isNoteValid(String note) => note.trim().length >= minNoteLength;

  static String? _accessToken() {
    if (fakeAccessToken != null) return fakeAccessToken!();
    if (AuthService.currentUser == null) return null;
    try {
      return Supabase.instance.client.auth.currentSession?.accessToken;
    } catch (_) {
      return null;
    }
  }

  @visibleForTesting
  static void setHttpClientForTesting(http.Client client) {
    _httpClient = client;
    _supabaseAvailable = true;
  }

  @visibleForTesting
  static void resetForTesting() {
    _httpClient = http.Client();
    _supabaseAvailable = AppConfig.hasSupabase;
    fakeAccessToken = null;
  }

  static Future<IssueReportResult> reportWrongResult({
    required String barcode,
    required String productName,
    required String currentResult,
    required ExpectedResult expectedResult,
    required String note,
    List<File> photos = const [],
  }) async {
    if (!_supabaseAvailable) {
      return const IssueReportResult(success: false);
    }
    if (!isNoteValid(note)) {
      return const IssueReportResult(success: false);
    }
    try {
      // Photos need a signed-in user (private bucket, own folder only).
      final photoPaths = photos.isEmpty
          ? const <String>[]
          : await UserUploadService.uploadAll(
              UserUploadFolder.reports,
              photos.take(maxPhotos).toList(),
            );
      final token = _accessToken();
      final response = await _httpClient
          .post(
            Uri.parse('${AppConfig.supabaseUrl}/functions/v1/report-issue'),
            headers: {
              'apikey': AppConfig.supabaseAnonKey,
              'Authorization': 'Bearer ${token ?? AppConfig.supabaseAnonKey}',
              'Content-Type': 'application/json',
            },
            body: jsonEncode({
              'barcode': barcode,
              'productName': productName,
              'currentResult': currentResult,
              'expectedResult': expectedResult.value,
              'note': note.trim(),
              'photoPaths': photoPaths,
              'clientVersion': clientVersion,
            }),
          )
          .timeout(const Duration(seconds: 15));
      if (response.statusCode != 200) {
        return const IssueReportResult(success: false);
      }
      final data = jsonDecode(response.body) as Map<String, dynamic>;
      return IssueReportResult(
        success: true,
        issueUrl: data['issueUrl'] as String?,
        issueNumber: data['issueNumber'] as int?,
      );
    } catch (_) {
      return const IssueReportResult(success: false);
    }
  }
}
