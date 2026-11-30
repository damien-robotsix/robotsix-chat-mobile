import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:robotsix_chat_mobile/main.dart';
import 'package:robotsix_chat_mobile/services/update_service.dart';

void main() {
  testWidgets('App starts and renders chat screen', (tester) async {
    await tester.pumpWidget(const RobotsixChatApp());

    // The app title should be visible in the AppBar.
    expect(find.text('robotsix-chat'), findsOneWidget);

    // The placeholder text should appear when no messages exist.
    expect(
      find.text('No messages yet.\nType below to start chatting.'),
      findsOneWidget,
    );

    // The settings gear icon should be present.
    expect(find.byIcon(Icons.settings), findsOneWidget);
  });

  Future<void> pumpUpdateDialog(
    WidgetTester tester, {
    String? downloadUrl,
  }) async {
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => Scaffold(
            body: Center(
              child: ElevatedButton(
                onPressed: () => showUpdateDialog(
                  context,
                  UpdateCheckResult(
                    status: UpdateStatus.updateAvailable,
                    currentVersion: '0.1.0',
                    latestVersion: '0.2.0',
                    apkDownloadUrl: downloadUrl,
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('update dialog dismisses via Later', (tester) async {
    await pumpUpdateDialog(tester);

    expect(find.text('Update Available'), findsOneWidget);
    expect(find.textContaining('Version 0.2.0 is available'), findsOneWidget);

    await tester.tap(find.text('Later'));
    await tester.pumpAndSettle();

    expect(find.text('Update Available'), findsNothing);
  });

  testWidgets('update dialog Install without a URL closes quietly', (
    tester,
  ) async {
    await pumpUpdateDialog(tester);

    await tester.tap(find.text('Install'));
    await tester.pumpAndSettle();

    expect(find.text('Update Available'), findsNothing);
    expect(find.text('Install Failed'), findsNothing);
  });

  testWidgets('update dialog Install failure surfaces the error dialog', (
    tester,
  ) async {
    await pumpUpdateDialog(
      tester,
      downloadUrl: 'https://example.com/app.apk',
    );

    await tester.tap(find.text('Install'));
    await tester.pumpAndSettle();

    expect(find.text('Install Failed'), findsOneWidget);
    expect(find.textContaining('Install failed'), findsOneWidget);

    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();

    expect(find.text('Install Failed'), findsNothing);
  });
}
