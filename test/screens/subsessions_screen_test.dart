import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mocktail/mocktail.dart';

import 'package:robotsix_chat_mobile/models/api_exception.dart';
import 'package:robotsix_chat_mobile/models/chat_session.dart';
import 'package:robotsix_chat_mobile/models/subsession.dart';
import 'package:robotsix_chat_mobile/screens/subsessions_screen.dart';
import 'package:robotsix_chat_mobile/services/api_service.dart';

class MockApiService extends Mock implements ApiService {}

const _expiredMessage = 'Session expired — log in again from Settings.';

const _watcher = Subsession(
  subsessionId: 'sub-1',
  kind: 'periodic',
  title: 'Watcher',
  status: 'running',
);

void main() {
  late MockApiService api;

  setUp(() {
    api = MockApiService();
  });

  void stubSessions(List<ChatSession> sessions) {
    when(() => api.listSessions()).thenAnswer((_) async => sessions);
  }

  void stubSubs(String sessionId, List<Subsession> subs) {
    when(() => api.listSubsessions(sessionId)).thenAnswer((_) async => subs);
  }

  Future<void> pumpScreen(WidgetTester tester) async {
    final app = MaterialApp(home: SubsessionsScreen(apiService: api));
    await tester.pumpWidget(app);
    await tester.pumpAndSettle();
  }

  Future<void> openCloseDialog(WidgetTester tester) async {
    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(PopupMenuItem<String>, 'Close'));
    await tester.pumpAndSettle();
    expect(find.text('Close subsession?'), findsOneWidget);
  }

  testWidgets('rows are sorted by lastActivityAt desc across sessions', (
    tester,
  ) async {
    stubSessions(const [
      ChatSession(sessionId: 's1', title: 'Chat One'),
      ChatSession(sessionId: 's2', title: 'Chat Two'),
    ]);
    stubSubs('s1', const [
      Subsession(subsessionId: 'a', title: 'Oldest', lastActivityAt: 100),
      Subsession(subsessionId: 'b', title: 'No activity'),
    ]);
    stubSubs('s2', const [
      Subsession(subsessionId: 'c', title: 'Newest', lastActivityAt: 300),
      Subsession(subsessionId: 'd', title: 'Middle', lastActivityAt: 200),
    ]);

    await pumpScreen(tester);

    expect(find.text('4 subsessions · 0 active'), findsOneWidget);
    const order = ['Newest', 'Middle', 'Oldest', 'No activity'];
    final ys = [for (final t in order) tester.getTopLeft(find.text(t)).dy];
    expect(ys, [...ys]..sort());
    expect(ys.toSet().length, ys.length);
  });

  testWidgets('parent title falls back to sessionId', (tester) async {
    stubSessions(const [ChatSession(sessionId: 'sess-xyz')]);
    stubSubs('sess-xyz', const [
      Subsession(subsessionId: 'a', title: 'Job', status: 'running'),
    ]);

    await pumpScreen(tester);

    expect(find.text('Task · running · sess-xyz'), findsOneWidget);
    expect(find.text('1 subsession · 1 active'), findsOneWidget);
  });

  testWidgets('a failing session still renders the other rows', (tester) async {
    const err = ApiException(500, 'kaboom');
    stubSessions(const [
      ChatSession(sessionId: 'bad', title: 'Broken'),
      ChatSession(sessionId: 'good', title: 'Healthy'),
    ]);
    when(() => api.listSubsessions('bad')).thenAnswer((_) => Future.error(err));
    stubSubs('good', const [Subsession(subsessionId: 'g', title: 'Survivor')]);

    await pumpScreen(tester);

    expect(find.text('Survivor'), findsOneWidget);
    expect(find.text('kaboom'), findsNothing);
    expect(find.text('1 subsession · 0 active'), findsOneWidget);
  });

  testWidgets('AuthException shows the session-expired message', (
    tester,
  ) async {
    const err = AuthException(401, 'unauthorized');
    when(() => api.listSessions()).thenAnswer((_) => Future.error(err));

    await pumpScreen(tester);

    expect(find.text(_expiredMessage), findsOneWidget);
    expect(find.text('unauthorized'), findsNothing);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('ApiException shows its message', (tester) async {
    const err = ApiException(500, 'Internal server error');
    when(() => api.listSessions()).thenAnswer((_) => Future.error(err));

    await pumpScreen(tester);

    expect(find.text('Internal server error'), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  group('close flow', () {
    setUp(() {
      stubSessions(const [ChatSession(sessionId: 's1')]);
      stubSubs('s1', const [_watcher]);
    });

    testWidgets('cancel does not call closeSubsession', (tester) async {
      await pumpScreen(tester);
      await openCloseDialog(tester);

      await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      await tester.pumpAndSettle();

      expect(find.text('Close subsession?'), findsNothing);
      verifyNever(() => api.closeSubsession(any()));
      verify(() => api.listSessions()).called(1);
    });

    testWidgets('confirm closes then refreshes', (tester) async {
      when(() => api.closeSubsession('sub-1')).thenAnswer((_) async {});

      await pumpScreen(tester);
      verify(() => api.listSessions()).called(1);
      await openCloseDialog(tester);

      await tester.tap(find.widgetWithText(FilledButton, 'Close'));
      await tester.pumpAndSettle();

      verify(() => api.closeSubsession('sub-1')).called(1);
      verify(() => api.listSessions()).called(1);
      expect(find.text('Closed "Watcher"'), findsOneWidget);
    });

    testWidgets('ApiException on close shows a failure snackbar', (
      tester,
    ) async {
      const err = ApiException(409, 'already closed');
      when(() => api.closeSubsession('sub-1')).thenAnswer((_) async {
        throw err;
      });

      await pumpScreen(tester);
      verify(() => api.listSessions()).called(1);
      await openCloseDialog(tester);

      await tester.tap(find.widgetWithText(FilledButton, 'Close'));
      await tester.pumpAndSettle();

      verify(() => api.closeSubsession('sub-1')).called(1);
      verifyNever(() => api.listSessions());
      expect(find.text('Close failed: already closed'), findsOneWidget);
    });
  });

  testWidgets('empty state is shown when there are no subsessions', (
    tester,
  ) async {
    stubSessions(const [ChatSession(sessionId: 's1')]);
    stubSubs('s1', const []);

    await pumpScreen(tester);

    expect(find.textContaining('No subsessions yet'), findsOneWidget);
  });

  testWidgets('tapping a row opens the details sheet with full metadata', (
    tester,
  ) async {
    final nowSec = DateTime.now().toUtc().millisecondsSinceEpoch / 1000;
    stubSessions(const [ChatSession(sessionId: 's1', title: 'Chat One')]);
    stubSubs('s1', [
      Subsession(
        subsessionId: 'a-very-long-id-that-truncates',
        kind: 'periodic',
        title: 'Watcher',
        status: 'running',
        runs: 3,
        maxRuns: 5,
        intervalSeconds: 7200,
        nextRunAt: nowSec + 1800,
        lastActivityAt: nowSec,
        modelLevel: 3,
        summary: 'The summary text',
        lastResult: 'last result text',
        error: 'an error',
        closeReason: 'manual close',
      ),
    ]);

    await pumpScreen(tester);
    await tester.tap(find.text('Watcher'));
    await tester.pumpAndSettle();

    // Top of the sheet is visible without scrolling.
    expect(find.text('Monitor · running · owner: Chat One'), findsOneWidget);
    expect(find.text('Kind'), findsOneWidget);

    // Scroll the sheet to reveal the remaining metadata lines.
    await tester.drag(find.byType(ListView).last, const Offset(0, -400));
    await tester.pumpAndSettle();

    expect(find.text('3 / 5'), findsOneWidget);
    expect(find.text('2.0 h'), findsOneWidget);
    expect(find.text('just now'), findsOneWidget);
    expect(find.text('Model level'), findsOneWidget);
    expect(find.text('The summary text'), findsOneWidget);
    expect(find.text('last result text'), findsOneWidget);
    expect(find.text('an error'), findsOneWidget);
    expect(find.text('manual close'), findsOneWidget);
  });

  testWidgets('popup Details action opens the details sheet', (tester) async {
    stubSessions(const [ChatSession(sessionId: 's1')]);
    stubSubs('s1', const [_watcher]);

    await pumpScreen(tester);
    await tester.tap(find.byType(PopupMenuButton<String>).first);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(PopupMenuItem<String>, 'Details'));
    await tester.pumpAndSettle();

    expect(find.text('Watcher'), findsWidgets);
  });

  testWidgets('renders kind labels and icons for every subsession kind', (
    tester,
  ) async {
    // The rows are rendered in a lazy ListView, so enlarge the test
    // viewport so every kind row is actually built before asserting.
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    stubSessions(const [ChatSession(sessionId: 's1')]);
    stubSubs('s1', const [
      Subsession(subsessionId: 'a', kind: 'periodic', title: 'Periodic'),
      Subsession(subsessionId: 'b', kind: 'wait_for_event', title: 'Event'),
      Subsession(subsessionId: 'c', kind: 'user_chat', title: 'Side'),
      Subsession(subsessionId: 'd', kind: 'on_close', title: 'OnClose'),
      Subsession(subsessionId: 'e', kind: 'evergoing', title: 'Ever'),
      Subsession(subsessionId: 'f', kind: 'root', title: 'Root'),
      Subsession(subsessionId: 'g', kind: 'parent', title: 'Parent'),
      Subsession(subsessionId: 'h', kind: 'task', title: 'Task'),
      Subsession(subsessionId: 'i', kind: 'custom', title: 'Custom'),
      Subsession(subsessionId: 'abcdefghijklmnop', kind: 'task', title: ''),
    ]);

    await pumpScreen(tester);

    expect(find.textContaining('Monitor ·'), findsOneWidget);
    expect(find.textContaining('Event watcher ·'), findsOneWidget);
    expect(find.textContaining('Side-chat ·'), findsOneWidget);
    expect(find.textContaining('On-close task ·'), findsOneWidget);
    expect(find.textContaining('Evergoing ·'), findsNWidgets(3));
    expect(find.textContaining('Task ·'), findsNWidgets(3));
    expect(find.text('abcdefghijkl…'), findsOneWidget);
  });

  testWidgets('Retry after an error reloads the list', (tester) async {
    const err = ApiException(503, 'down');
    when(() => api.listSessions()).thenAnswer((_) async => throw err);

    await pumpScreen(tester);
    expect(find.text('down'), findsOneWidget);

    stubSessions(const [ChatSession(sessionId: 's1')]);
    stubSubs('s1', const [
      Subsession(subsessionId: 'x', title: 'Recovered'),
    ]);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(find.text('Recovered'), findsOneWidget);
  });
}
