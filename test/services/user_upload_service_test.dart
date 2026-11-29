import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:halal_checker/services/auth_service.dart';
import 'package:halal_checker/services/user_upload_service.dart';

const _fakeUser = User(
  id: 'uid-1',
  appMetadata: {},
  userMetadata: {},
  aud: 'authenticated',
  createdAt: '2024-01-01T00:00:00',
  isAnonymous: false,
);

void main() {
  late Directory tmp;

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('user_upload_test');
  });

  tearDown(() {
    UserUploadService.resetForTesting();
    AuthService.resetForTesting();
    tmp.deleteSync(recursive: true);
  });

  File file(String name, [List<int> bytes = const [1, 2, 3]]) =>
      File('${tmp.path}/$name')..writeAsBytesSync(bytes);

  group('UserUploadService.mimeTypeFor', () {
    test('maps supported extensions (case-insensitive)', () {
      expect(UserUploadService.mimeTypeFor('a.jpg'), 'image/jpeg');
      expect(UserUploadService.mimeTypeFor('a.JPEG'), 'image/jpeg');
      expect(UserUploadService.mimeTypeFor('a.png'), 'image/png');
      expect(UserUploadService.mimeTypeFor('a.webp'), 'image/webp');
      expect(UserUploadService.mimeTypeFor('doc.pdf'), 'application/pdf');
    });

    test('returns null for unsupported or missing extensions', () {
      expect(UserUploadService.mimeTypeFor('a.gif'), isNull);
      expect(UserUploadService.mimeTypeFor('noext'), isNull);
    });
  });

  group('UserUploadService.isSignedIn', () {
    test('reflects the current user', () {
      expect(UserUploadService.isSignedIn, isFalse);
      AuthService.setCurrentUserForTesting(_fakeUser);
      expect(UserUploadService.isSignedIn, isTrue);
    });
  });

  group('UserUploadService.uploadAll', () {
    test('empty list returns no paths without any checks', () async {
      expect(
        await UserUploadService.uploadAll(UserUploadFolder.reports, const []),
        isEmpty,
      );
    });

    test('throws when Supabase is not configured', () async {
      expect(
        () => UserUploadService.uploadAll(UserUploadFolder.reports, [
          file('a.jpg'),
        ]),
        throwsStateError,
      );
    });

    test('throws when not signed in', () async {
      UserUploadService.enableForTesting();
      expect(
        () => UserUploadService.uploadAll(UserUploadFolder.reports, [
          file('a.jpg'),
        ]),
        throwsStateError,
      );
    });

    test('rejects unsupported file types', () async {
      UserUploadService.enableForTesting();
      AuthService.setCurrentUserForTesting(_fakeUser);
      UserUploadService.fakeUpload = (_, _, _) async {};
      expect(
        () => UserUploadService.uploadAll(UserUploadFolder.feedback, [
          file('anim.gif'),
        ]),
        throwsArgumentError,
      );
    });

    test(
      'uploads each file under {uid}/{folder}/ with its content type',
      () async {
        UserUploadService.enableForTesting();
        AuthService.setCurrentUserForTesting(_fakeUser);
        final uploads = <(String, Uint8List, String)>[];
        UserUploadService.fakeUpload = (path, bytes, mime) async {
          uploads.add((path, bytes, mime));
        };

        final paths = await UserUploadService.uploadAll(
          UserUploadFolder.feedback,
          [
            file('photo.JPG', [9, 9]),
            file('label.pdf'),
          ],
        );

        expect(paths, hasLength(2));
        expect(paths[0], matches(RegExp(r'^uid-1/feedback/\d+_0\.jpg$')));
        expect(paths[1], matches(RegExp(r'^uid-1/feedback/\d+_1\.pdf$')));
        expect(uploads.map((u) => u.$1), paths);
        expect(uploads[0].$2, [9, 9]);
        expect(uploads[0].$3, 'image/jpeg');
        expect(uploads[1].$3, 'application/pdf');
      },
    );

    test('report uploads go to the reports folder', () async {
      UserUploadService.enableForTesting();
      AuthService.setCurrentUserForTesting(_fakeUser);
      UserUploadService.fakeUpload = (_, _, _) async {};
      final paths = await UserUploadService.uploadAll(
        UserUploadFolder.reports,
        [file('a.png')],
      );
      expect(paths.single, startsWith('uid-1/reports/'));
    });
  });
}
