import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/screens/welcome_screen.dart';
import 'package:photoview/state/auth.dart';

import 'support/localized_app.dart';

SavedServer _server(String host, {String? token}) => SavedServer(
  endpoint: Uri.parse('http://$host/api/graphql'),
  username: 'admin',
  token: token,
  lastUsed: DateTime(2026, 6, 1),
);

/// A store whose read can be held open, to see what the screen shows meanwhile.
class _SlowStore extends SessionStore {
  final List<SavedServer> saved;
  final Future<void> until;

  _SlowStore(this.saved, this.until);

  @override
  Future<List<SavedServer>> servers() async {
    await until;
    return List.of(saved);
  }
}

/// Accepts the password `right` and nothing else, without a server.
class _PasswordCheckingAuth extends AuthNotifier {
  @override
  Future<Session?> build() async => null;

  @override
  Future<void> login({
    required String instance,
    required String username,
    required String password,
  }) async {
    if (password != 'right') throw Exception('wrong password');
  }
}

Future<void> _pumpWelcome(WidgetTester tester, SessionStore store) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [sessionStoreProvider.overrideWithValue(store)],
      child: localizedApp(home: const WelcomeScreen()),
    ),
  );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  testWidgets('waits for the stored servers instead of showing the form', (
    tester,
  ) async {
    final gate = Completer<void>();
    addTearDown(() {
      if (!gate.isCompleted) gate.complete();
    });

    await _pumpWelcome(tester, _SlowStore([_server('a', token: 't')], gate.future));
    await tester.pump();

    // While the secure store is still being read, the sign-in form must not
    // flash up: the user would start typing into something about to vanish.
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.text('Instance'), findsNothing);

    gate.complete();
    await tester.pumpAndSettle();

    expect(find.text('a'), findsOneWidget);
    expect(find.text('Instance'), findsNothing);
  });

  testWidgets('lists a signed-out server and says it needs a password', (
    tester,
  ) async {
    final store = SessionStore();
    await store.remember(_server('a', token: 't'));
    await store.dropToken(_server('a').id);

    await _pumpWelcome(tester, store);
    await tester.pumpAndSettle();

    expect(find.text('a'), findsOneWidget);
    expect(
      find.textContaining('Password required'),
      findsOneWidget,
      reason: 'the entry stays, but says what is missing',
    );
  });

  testWidgets('tapping a signed-out server prefills the sign-in form', (
    tester,
  ) async {
    final store = SessionStore();
    await store.remember(_server('a', token: 't'));
    await store.dropToken(_server('a').id);

    await _pumpWelcome(tester, store);
    await tester.pumpAndSettle();

    await tester.tap(find.text('a'));
    await tester.pumpAndSettle();

    // The address and the user name come back filled in, so only the password
    // is left to type — and the endpoint is the address the user typed, not
    // the resolved GraphQL URL.
    final fields = tester.widgetList<TextField>(find.byType(TextField));
    final values = fields.map((f) => f.controller?.text).toList();

    expect(values, contains('http://a'));
    expect(values, contains('admin'));
    expect(find.text('Password'), findsOneWidget);
  });

  group('password manager', () {
    /// What the form told the platform's autofill so far: `true` for "save
    /// these", `false` for "drop them".
    List<bool> finished(WidgetTester tester) => [
      for (final call in tester.testTextInput.log)
        if (call.method == 'TextInput.finishAutofillContext')
          call.arguments as bool,
    ];

    Future<void> pumpForm(WidgetTester tester, SessionStore store) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionStoreProvider.overrideWithValue(store),
            authProvider.overrideWith(_PasswordCheckingAuth.new),
          ],
          child: localizedApp(home: const WelcomeScreen()),
        ),
      );
      await tester.pumpAndSettle();
    }

    Future<void> signIn(WidgetTester tester, String password) async {
      await tester.enterText(find.byType(TextField).at(0), 'http://a');
      await tester.enterText(find.byType(TextField).at(1), 'admin');
      await tester.enterText(find.byType(TextField).at(2), password);
      await tester.ensureVisible(find.text('Connect'));
      await tester.tap(find.text('Connect'));
      await tester.pumpAndSettle();
    }

    testWidgets('user name and password are filled as one', (tester) async {
      await pumpForm(tester, SessionStore());

      // No cancel when the form goes away: a successful sign-in disposes it
      // while the password manager is showing its save dialog.
      final group = tester.widget<AutofillGroup>(find.byType(AutofillGroup));
      expect(group.onDisposeAction, AutofillContextAction.commit);

      final fields = find.descendant(
        of: find.byType(AutofillGroup),
        matching: find.byType(TextField),
      );
      final hints = tester
          .widgetList<TextField>(fields)
          .map((f) => f.autofillHints)
          .toList();
      expect(hints, contains(const [AutofillHints.username]));
      expect(hints, contains(const [AutofillHints.password]));
    });

    testWidgets('an accepted sign-in is offered for saving', (tester) async {
      await pumpForm(tester, SessionStore());
      await signIn(tester, 'right');

      expect(finished(tester), [true]);
    });

    testWidgets('a rejected password is not offered for saving', (
      tester,
    ) async {
      final store = SessionStore();
      await store.remember(_server('a', token: 't'));
      await pumpForm(tester, store);

      await tester.tap(find.text('Another server'));
      await tester.pumpAndSettle();
      await signIn(tester, 'wrong');

      expect(finished(tester), isEmpty);

      // Going back drops it before the form goes away. The form's own commit
      // that follows finds nothing left to save.
      await tester.ensureVisible(find.text('Back to saved servers'));
      await tester.tap(find.text('Back to saved servers'));
      await tester.pumpAndSettle();
      expect(finished(tester).first, isFalse);
    });
  });

  testWidgets('a server with a token is opened rather than prefilled', (
    tester,
  ) async {
    final store = SessionStore();
    await store.remember(_server('a', token: 't'));

    await _pumpWelcome(tester, store);
    await tester.pumpAndSettle();

    expect(find.textContaining('Password required'), findsNothing);
    expect(find.text('Instance'), findsNothing);
  });
}
