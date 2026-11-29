import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:halal_checker/localization/app_localizations.dart';
import 'package:halal_checker/services/auth_service.dart';
import 'package:halal_checker/widgets/attachment_picker.dart';
import 'package:halal_checker/widgets/report_sheets.dart';

const _fakeUser = User(
  id: 'test-uid',
  appMetadata: {},
  userMetadata: {},
  aud: 'authenticated',
  createdAt: '2024-01-01T00:00:00',
  isAnonymous: false,
);

Widget _host() => MaterialApp(
  localizationsDelegates: AppLocalizations.localizationsDelegates,
  supportedLocales: AppLocalizations.supportedLocales,
  locale: const Locale('en'),
  home: const Scaffold(
    body: ReportSheet(
      barcode: '123',
      productName: 'Gummies',
      currentResult: 'suspicious',
    ),
  ),
);

ElevatedButton _submitButton(WidgetTester tester) =>
    tester.widget<ElevatedButton>(find.byKey(const Key('report_submit')));

void main() {
  tearDown(() {
    AuthService.resetForTesting();
    fakePickAttachments = null;
  });

  testWidgets('offers suspicious and requires-cert options', (tester) async {
    await tester.pumpWidget(_host());
    expect(find.byKey(const Key('report_option_suspicious')), findsOneWidget);
    expect(
      find.byKey(const Key('report_option_requires_cert')),
      findsOneWidget,
    );
    // Current result label reflects the suspicious verdict.
    expect(find.text('Suspicious'), findsWidgets);
  });

  testWidgets('submit stays disabled until verdict + 10-char reason', (
    tester,
  ) async {
    await tester.pumpWidget(_host());
    expect(_submitButton(tester).onPressed, isNull);

    await tester.tap(find.byKey(const Key('report_option_halal')));
    await tester.pump();
    expect(_submitButton(tester).onPressed, isNull, reason: 'no reason yet');

    await tester.enterText(find.byKey(const Key('report_note_field')), 'short');
    await tester.pump();
    expect(_submitButton(tester).onPressed, isNull, reason: 'too short');

    await tester.enterText(
      find.byKey(const Key('report_note_field')),
      'Certified beef gelatin on the label',
    );
    await tester.pump();
    expect(_submitButton(tester).onPressed, isNotNull);
  });

  testWidgets('anonymous users see a sign-in prompt instead of photos', (
    tester,
  ) async {
    await tester.pumpWidget(_host());
    expect(find.byKey(const Key('report_photos_sign_in')), findsOneWidget);
    expect(find.byKey(const Key('report_add_photo')), findsNothing);
  });

  testWidgets('signed-in users can add at most 3 photos', (tester) async {
    AuthService.setCurrentUserForTesting(_fakeUser);
    final tmp = Directory.systemTemp.createTempSync('report_sheet_test');
    addTearDown(() => tmp.deleteSync(recursive: true));
    final files = List.generate(4, (i) {
      final f = File('${tmp.path}/p$i.jpg')..writeAsBytesSync([0, 1, 2]);
      return f;
    });
    final requested = <int>[];
    fakePickAttachments = ({required remaining, required allowPdf}) async {
      requested.add(remaining);
      return files.take(remaining).toList();
    };

    await tester.pumpWidget(_host());
    await tester.ensureVisible(find.byKey(const Key('report_add_photo')));
    await tester.tap(find.byKey(const Key('report_add_photo')));
    await tester.pump();

    expect(requested, [3]);
    expect(find.byType(Image), findsNWidgets(3));
    // Cap reached → add button disappears.
    expect(find.byKey(const Key('report_add_photo')), findsNothing);

    await tester.tap(find.byKey(const Key('report_photo_remove_0')));
    await tester.pump();
    expect(find.byType(Image), findsNWidgets(2));
    expect(find.byKey(const Key('report_add_photo')), findsOneWidget);
  });
}
