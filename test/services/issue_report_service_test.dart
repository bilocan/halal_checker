import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

import 'dart:io';

import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:halal_checker/services/auth_service.dart';
import 'package:halal_checker/services/issue_report_service.dart';
import 'package:halal_checker/services/user_upload_service.dart';

const kNote = 'Label shows beef gelatin with halal logo';

void main() {
  // ── ExpectedResult.value ──────────────────────────────────────────────────

  group('ExpectedResult.value', () {
    test('halal → "halal"', () {
      expect(ExpectedResult.halal.value, 'halal');
    });

    test('haram → "haram"', () {
      expect(ExpectedResult.haram.value, 'haram');
    });

    test('nonFood → "non_food"', () {
      expect(ExpectedResult.nonFood.value, 'non_food');
    });

    test('unknown → "unknown"', () {
      expect(ExpectedResult.unknown.value, 'unknown');
    });

    test('suspicious → "suspicious"', () {
      expect(ExpectedResult.suspicious.value, 'suspicious');
    });

    test('requiresCert → "requires_cert"', () {
      expect(ExpectedResult.requiresCert.value, 'requires_cert');
    });
  });

  group('IssueReportService.isNoteValid', () {
    test('requires at least minNoteLength characters after trim', () {
      expect(IssueReportService.isNoteValid(''), isFalse);
      expect(IssueReportService.isNoteValid('   short   '), isFalse);
      expect(IssueReportService.isNoteValid('Contains E120'), isTrue);
    });
  });

  // ── IssueReportResult ─────────────────────────────────────────────────────

  group('IssueReportResult', () {
    test('stores success, issueUrl, and issueNumber', () {
      const result = IssueReportResult(
        success: true,
        issueUrl: 'https://github.com/example/issues/1',
        issueNumber: 1,
      );
      expect(result.success, isTrue);
      expect(result.issueUrl, 'https://github.com/example/issues/1');
      expect(result.issueNumber, 1);
    });

    test('optional fields default to null', () {
      const result = IssueReportResult(success: false);
      expect(result.success, isFalse);
      expect(result.issueUrl, isNull);
      expect(result.issueNumber, isNull);
    });
  });

  // ── IssueReportService — no Supabase config ───────────────────────────────
  // AppConfig.hasSupabase is false in tests (no --dart-define flags), so
  // reportWrongResult returns failure immediately without network calls.

  // AppConfig.hasSupabase is false in tests (no --dart-define flags), so
  // reportWrongResult returns failure immediately without any network call.
  group('IssueReportService — no Supabase config', () {
    test(
      'reportWrongResult returns success: false for haram expected',
      () async {
        final result = await IssueReportService.reportWrongResult(
          barcode: '111222333',
          productName: 'Test Product',
          currentResult: 'halal',
          note: kNote,
          expectedResult: ExpectedResult.haram,
        );
        expect(result.success, isFalse);
        expect(result.issueUrl, isNull);
        expect(result.issueNumber, isNull);
      },
    );

    test(
      'reportWrongResult returns success: false for halal expected',
      () async {
        final result = await IssueReportService.reportWrongResult(
          barcode: '111222333',
          productName: 'Test Product',
          currentResult: 'haram',
          note: kNote,
          expectedResult: ExpectedResult.halal,
        );
        expect(result.success, isFalse);
      },
    );

    test(
      'reportWrongResult returns success: false for nonFood expected',
      () async {
        final result = await IssueReportService.reportWrongResult(
          barcode: '111222333',
          productName: 'Test Product',
          currentResult: 'halal',
          note: kNote,
          expectedResult: ExpectedResult.nonFood,
        );
        expect(result.success, isFalse);
      },
    );

    test(
      'reportWrongResult returns success: false for unknown expected',
      () async {
        final result = await IssueReportService.reportWrongResult(
          barcode: '111222333',
          productName: 'Test Product',
          currentResult: 'halal',
          note: kNote,
          expectedResult: ExpectedResult.unknown,
        );
        expect(result.success, isFalse);
      },
    );

    test('reportWrongResult with note returns success: false', () async {
      final result = await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        expectedResult: ExpectedResult.haram,
        note: 'Contains gelatin',
      );
      expect(result.success, isFalse);
    });

    test('reportWrongResult with empty note returns success: false', () async {
      final result = await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        expectedResult: ExpectedResult.haram,
        note: '',
      );
      expect(result.success, isFalse);
    });
  });

  // ── HTTP mock tests ───────────────────────────────────────────────────────

  group('IssueReportService — HTTP responses', () {
    tearDown(IssueReportService.resetForTesting);

    test(
      'HTTP 200 with issueUrl and issueNumber → success=true, fields set',
      () async {
        IssueReportService.setHttpClientForTesting(
          MockClient(
            (_) async => http.Response(
              jsonEncode({
                'issueUrl': 'https://github.com/x/y/issues/42',
                'issueNumber': 42,
              }),
              200,
            ),
          ),
        );
        final result = await IssueReportService.reportWrongResult(
          barcode: '111222333',
          productName: 'Test Product',
          currentResult: 'halal',
          note: kNote,
          expectedResult: ExpectedResult.haram,
        );
        expect(result.success, isTrue);
        expect(result.issueUrl, 'https://github.com/x/y/issues/42');
        expect(result.issueNumber, 42);
      },
    );

    test('HTTP 200 with missing fields → success=true, fields null', () async {
      IssueReportService.setHttpClientForTesting(
        MockClient((_) async => http.Response(jsonEncode({}), 200)),
      );
      final result = await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        note: kNote,
        expectedResult: ExpectedResult.haram,
      );
      expect(result.success, isTrue);
      expect(result.issueUrl, isNull);
      expect(result.issueNumber, isNull);
    });

    test('HTTP 400 → success=false', () async {
      IssueReportService.setHttpClientForTesting(
        MockClient((_) async => http.Response('', 400)),
      );
      final result = await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        note: kNote,
        expectedResult: ExpectedResult.haram,
      );
      expect(result.success, isFalse);
    });

    test('HTTP 500 → success=false', () async {
      IssueReportService.setHttpClientForTesting(
        MockClient((_) async => http.Response('', 500)),
      );
      final result = await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        note: kNote,
        expectedResult: ExpectedResult.haram,
      );
      expect(result.success, isFalse);
    });

    test('network exception → success=false', () async {
      IssueReportService.setHttpClientForTesting(
        MockClient((_) async => throw Exception('network error')),
      );
      final result = await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        note: kNote,
        expectedResult: ExpectedResult.haram,
      );
      expect(result.success, isFalse);
    });

    test('malformed JSON body → success=false', () async {
      IssueReportService.setHttpClientForTesting(
        MockClient((_) async => http.Response('not-json', 200)),
      );
      final result = await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        note: kNote,
        expectedResult: ExpectedResult.haram,
      );
      expect(result.success, isFalse);
    });

    test('non-empty note is included in request body', () async {
      late http.Request captured;
      IssueReportService.setHttpClientForTesting(
        MockClient((req) async {
          captured = req;
          return http.Response(jsonEncode({}), 200);
        }),
      );
      await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        expectedResult: ExpectedResult.haram,
        note: 'Contains gelatin',
      );
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['note'], 'Contains gelatin');
    });

    test('too-short note is rejected without a network call', () async {
      var called = false;
      IssueReportService.setHttpClientForTesting(
        MockClient((_) async {
          called = true;
          return http.Response(jsonEncode({}), 200);
        }),
      );
      final result = await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        expectedResult: ExpectedResult.haram,
        note: 'bad',
      );
      expect(result.success, isFalse);
      expect(called, isFalse);
    });

    test('sends clientVersion and empty photoPaths (current client)', () async {
      late http.Request captured;
      IssueReportService.setHttpClientForTesting(
        MockClient((req) async {
          captured = req;
          return http.Response(jsonEncode({}), 200);
        }),
      );
      await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        expectedResult: ExpectedResult.requiresCert,
        note: kNote,
      );
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['clientVersion'], IssueReportService.clientVersion);
      expect(body['photoPaths'], isEmpty);
      expect(body['expectedResult'], 'requires_cert');
    });

    test('signed-in token is sent as bearer (anon key otherwise)', () async {
      late http.Request captured;
      IssueReportService.setHttpClientForTesting(
        MockClient((req) async {
          captured = req;
          return http.Response(jsonEncode({}), 200);
        }),
      );
      IssueReportService.fakeAccessToken = () => 'user-jwt';
      await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        expectedResult: ExpectedResult.haram,
        note: kNote,
      );
      expect(captured.headers['Authorization'], 'Bearer user-jwt');
    });

    test('expectedResult.value is sent in request body', () async {
      late http.Request captured;
      IssueReportService.setHttpClientForTesting(
        MockClient((req) async {
          captured = req;
          return http.Response(jsonEncode({}), 200);
        }),
      );
      await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        note: kNote,
        expectedResult: ExpectedResult.nonFood,
      );
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['expectedResult'], 'non_food');
    });

    test('photos are uploaded first and their paths sent', () async {
      AuthService.setCurrentUserForTesting(
        const User(
          id: 'uid-r',
          appMetadata: {},
          userMetadata: {},
          aud: 'authenticated',
          createdAt: '2024-01-01T00:00:00',
          isAnonymous: false,
        ),
      );
      UserUploadService.enableForTesting();
      final uploaded = <String>[];
      UserUploadService.fakeUpload = (path, _, _) async => uploaded.add(path);
      addTearDown(() {
        UserUploadService.resetForTesting();
        AuthService.resetForTesting();
      });
      final tmp = Directory.systemTemp.createTempSync('report_photos');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final photos = List.generate(
        4,
        (i) => File('${tmp.path}/p$i.jpg')..writeAsBytesSync([i]),
      );

      late http.Request captured;
      IssueReportService.setHttpClientForTesting(
        MockClient((req) async {
          captured = req;
          return http.Response(jsonEncode({}), 200);
        }),
      );
      final result = await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        expectedResult: ExpectedResult.haram,
        note: kNote,
        photos: photos,
      );
      expect(result.success, isTrue);
      // Capped at maxPhotos.
      expect(uploaded, hasLength(IssueReportService.maxPhotos));
      final body = jsonDecode(captured.body) as Map<String, dynamic>;
      expect(body['photoPaths'], uploaded);
      expect(uploaded.first, startsWith('uid-r/reports/'));
    });

    test('photos without sign-in fail without sending the report', () async {
      UserUploadService.enableForTesting();
      addTearDown(UserUploadService.resetForTesting);
      var called = false;
      IssueReportService.setHttpClientForTesting(
        MockClient((_) async {
          called = true;
          return http.Response(jsonEncode({}), 200);
        }),
      );
      final tmp = Directory.systemTemp.createTempSync('report_photos_anon');
      addTearDown(() => tmp.deleteSync(recursive: true));
      final result = await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        expectedResult: ExpectedResult.haram,
        note: kNote,
        photos: [
          File('${tmp.path}/a.jpg')..writeAsBytesSync([1]),
        ],
      );
      expect(result.success, isFalse);
      expect(called, isFalse);
    });

    test('anonymous caller sends the anon key as bearer', () async {
      late http.Request captured;
      IssueReportService.setHttpClientForTesting(
        MockClient((req) async {
          captured = req;
          return http.Response(jsonEncode({}), 200);
        }),
      );
      await IssueReportService.reportWrongResult(
        barcode: '111222333',
        productName: 'Test Product',
        currentResult: 'halal',
        expectedResult: ExpectedResult.haram,
        note: kNote,
      );
      expect(captured.headers['Authorization'], startsWith('Bearer '));
      expect(captured.headers['Authorization'], isNot('Bearer user-jwt'));
    });
  });
}
