import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:robotsix_chat_mobile/screens/settings_screen.dart';
import 'package:robotsix_chat_mobile/services/api_service.dart';
import 'package:robotsix_chat_mobile/services/auth_provider.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  testWidgets('server URL field is rendered exactly once', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();

    final urlFieldFinder = find.byKey(const Key('server_url_field'));
    expect(urlFieldFinder, findsOneWidget);

    final urlField = tester.widget<TextField>(urlFieldFinder);
    expect(urlField.controller!.text, 'https://chat.example.com');
  });

  testWidgets('shows not-authenticated state by default', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Not authenticated'), findsOneWidget);
    expect(find.text('Log in with SSO'), findsOneWidget);
    expect(find.text('Log out'), findsNothing);
  });

  testWidgets('does not show free-form API token field', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();

    expect(find.text('API Token'), findsNothing);
    expect(find.text('Clear Token'), findsNothing);
    expect(
      find.byIcon(Icons.logout),
      findsNothing,
    ); // not shown when logged out
  });

  testWidgets('save and check-for-updates buttons are present', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Check for Updates'), findsOneWidget);
    expect(find.text('Save'), findsOneWidget);
  });

  testWidgets('saving the base URL persists it and returns to the opener', (
    tester,
  ) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => Navigator.push(
                context,
                MaterialPageRoute<void>(
                  builder: (_) => const SettingsScreen(),
                ),
              ),
              child: const Text('open settings'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open settings'));
    await tester.pumpAndSettle();

    await tester.enterText(
      find.byKey(const Key('server_url_field')),
      'https://new.example.com',
    );
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();

    expect(find.text('open settings'), findsOneWidget);
    expect(find.text('Settings saved'), findsOneWidget);
    expect(await ApiService.getBaseUrl(), 'https://new.example.com');

    // Re-opening the screen restores the saved URL into the field.
    final urlField = find.byKey(const Key('server_url_field'));
    await tester.tap(find.text('open settings'));
    await tester.pumpAndSettle();
    final textField = tester.widget<TextField>(urlField);
    expect(textField.controller!.text, 'https://new.example.com');
  });

  testWidgets('login without a URL shows a prompt', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();

    await tester.enterText(find.byKey(const Key('server_url_field')), '');
    await tester.tap(find.text('Log in with SSO'));
    await tester.pumpAndSettle();

    expect(find.text('Enter a Backend Base URL first.'), findsOneWidget);
  });

  testWidgets('login reports when the SSO page cannot be opened', (
    tester,
  ) async {
    const channel = MethodChannel('plugins.flutter.io/url_launcher');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async => false);
    addTearDown(() {
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
          .setMockMethodCallHandler(channel, null);
    });

    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Log in with SSO'));
    await tester.pumpAndSettle();

    expect(find.text('Could not open the login page.'), findsOneWidget);
    expect(await ApiService.getBaseUrl(), 'https://chat.example.com');
  });

  testWidgets('logging out clears the stored subject token', (tester) async {
    FlutterSecureStorage.setMockInitialValues({'oidc_subject_token': 'a.b.c'});
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();

    expect(find.text('Authenticated'), findsOneWidget);

    await tester.tap(find.text('Log out'));
    await tester.pumpAndSettle();
    expect(find.text('Clear your stored credentials?'), findsOneWidget);

    await tester.tap(find.widgetWithText(FilledButton, 'Log out'));
    await tester.pumpAndSettle();

    expect(find.text('Logged out.'), findsOneWidget);
    expect(await OidcTokenExchangeAuthProvider.getSubjectToken(), isNull);
  });

  testWidgets('checking for updates reports a failure snackbar', (
    tester,
  ) async {
    PackageInfo.setMockInitialValues(
      appName: 'test',
      packageName: 'com.test',
      version: '0.1.0',
      buildNumber: '1',
      buildSignature: 'test',
      installerStore: 'test',
    );
    await tester.pumpWidget(const MaterialApp(home: SettingsScreen()));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Check for Updates'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Update check failed'), findsOneWidget);
  });
}
