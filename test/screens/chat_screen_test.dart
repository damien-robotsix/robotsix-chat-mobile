import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:robotsix_chat_mobile/models/chat_message.dart';
import 'package:robotsix_chat_mobile/screens/chat_screen.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() {
    SharedPreferences.setMockInitialValues({});
    FlutterSecureStorage.setMockInitialValues({});
  });

  group('parseHistoryEntries', () {
    test('maps role and content to ChatMessage models', () {
      final messages = parseHistoryEntries([
        {'role': 'user', 'content': 'hello'},
        {'role': 'assistant', 'content': 'hi there'},
      ]);

      expect(messages, hasLength(2));
      expect(messages[0], isA<ChatMessage>());
      expect(messages[0].text, 'hello');
      expect(messages[0].isUser, isTrue);
      expect(messages[1].text, 'hi there');
      expect(messages[1].isUser, isFalse);
    });

    test('defaults missing role to user and missing content to empty', () {
      final messages = parseHistoryEntries([<String, dynamic>{}]);

      expect(messages, hasLength(1));
      expect(messages.single.text, '');
      expect(messages.single.isUser, isTrue);
    });

    test('seeds sequential ids from startId', () {
      final messages = parseHistoryEntries([
        {'role': 'user', 'content': 'a'},
        {'role': 'assistant', 'content': 'b'},
      ], startId: 5);

      expect(messages.map((m) => m.id).toList(), ['5', '6']);
    });

    test('returns an empty list for empty history', () {
      expect(parseHistoryEntries([]), isEmpty);
    });
  });

  testWidgets(
    'home screen renders the chat title, empty state, '
    'input, and settings action',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
      await tester.pumpAndSettle();

      // AppBar carries the app name.
      expect(find.widgetWithText(AppBar, 'robotsix-chat'), findsOneWidget);
      expect(find.byIcon(Icons.settings), findsOneWidget);

      // Drawer menu icon is present.
      expect(find.byIcon(Icons.menu), findsOneWidget);

      // Empty conversation state.
      expect(
        find.widgetWithText(
          Center,
          'No messages yet.\nType below to start chatting.',
        ),
        findsOneWidget,
      );

      // Message input and send action.
      expect(
        find.widgetWithText(TextField, 'Type a message...'),
        findsOneWidget,
      );
      expect(find.byIcon(Icons.send), findsOneWidget);
    },
  );

  testWidgets('session bar is shown (no session state)', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await tester.pumpAndSettle();

    expect(find.text('No session'), findsOneWidget);
  });

  testWidgets('drawer is present with sessions header', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await tester.pumpAndSettle();

    // Open the drawer
    final scaffoldState = tester.state<ScaffoldState>(find.byType(Scaffold));
    scaffoldState.openDrawer();
    await tester.pumpAndSettle();

    expect(find.text('Sessions'), findsOneWidget);
  });

  testWidgets('sending a message without a backend shows an error bubble', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'hello robot');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();

    expect(find.text('hello robot'), findsOneWidget);
    expect(
      find.text('No base URL configured. Open Settings to configure.'),
      findsOneWidget,
    );
  });

  testWidgets('sending with a configured backend surfaces a server error', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      'api_base_url': 'https://chat.example.com',
    });
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await tester.pumpAndSettle();

    await tester.enterText(find.byType(TextField), 'hello');
    await tester.tap(find.byIcon(Icons.send));
    await tester.pumpAndSettle();

    expect(find.textContaining('Server error'), findsWidgets);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('creating a session without a backend is a no-op', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: ChatScreen()));
    await tester.pumpAndSettle();

    final scaffoldState = tester.state<ScaffoldState>(find.byType(Scaffold));
    scaffoldState.openDrawer();
    await tester.pumpAndSettle();

    await tester.tap(find.text('Create one'));
    await tester.pumpAndSettle();

    expect(find.text('No session'), findsOneWidget);
  });
}
