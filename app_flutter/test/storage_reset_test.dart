import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/api/trusted_certificates.dart';
import 'package:photoview/screens/welcome_screen.dart';
import 'package:photoview/state/auth.dart';

import 'support/localized_app.dart';

/// Secure storage whose key is gone, as after a restored backup: everything
/// fails, until it is emptied by a call that allows starting over — which is
/// how the Android plugin behaves.
class _KeylessStorage extends TestFlutterSecureStoragePlatform {
  _KeylessStorage(super.data);

  bool broken = true;
  int resets = 0;

  void _check() {
    if (broken) throw Exception('Failed to unwrap key');
  }

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async {
    _check();
    return super.read(key: key, options: options);
  }

  @override
  Future<Map<String, String>> readAll({
    required Map<String, String> options,
  }) async {
    _check();
    return super.readAll(options: options);
  }

  @override
  Future<void> write({
    required String key,
    required String value,
    required Map<String, String> options,
  }) async {
    _check();
    return super.write(key: key, value: value, options: options);
  }

  @override
  Future<void> deleteAll({required Map<String, String> options}) async {
    if (options['resetOnError'] != 'true') _check();
    broken = false;
    resets++;
    return super.deleteAll(options: options);
  }
}

/// Signs in without a server, but keeps the sign-in as the app does.
class _StoringAuth extends AuthNotifier {
  @override
  Future<Session?> build() async => null;

  @override
  Future<void> login({
    required String instance,
    required String username,
    required String password,
  }) => ref
      .read(sessionStoreProvider)
      .remember(
        SavedServer(
          endpoint: Uri.parse('$instance/api/graphql'),
          username: username,
          token: 'new',
          lastUsed: DateTime(2026, 12, 30),
        ),
      );
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Map<String, String> data;
  late _KeylessStorage storage;

  setUp(() {
    data = {'saved-servers': 'unreadable'};
    storage = _KeylessStorage(data);
    FlutterSecureStoragePlatform.instance = storage;
  });

  Future<void> signIn(WidgetTester tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [authProvider.overrideWith(_StoringAuth.new)],
        child: localizedApp(home: const WelcomeScreen()),
      ),
    );
    await tester.pumpAndSettle();
    final fields = find.byType(TextField);
    await tester.enterText(fields.at(0), 'http://192.168.0.5');
    await tester.enterText(fields.at(1), 'admin');
    await tester.enterText(fields.at(2), 'pw');
    await tester.ensureVisible(find.text('Connect'));
    await tester.tap(find.text('Connect'));
    await tester.pumpAndSettle();
  }

  Future<void> tapReset(WidgetTester tester) async {
    await tester.ensureVisible(find.text('Reset saved data'));
    await tester.tap(find.text('Reset saved data'));
    await tester.pumpAndSettle();
  }

  testWidgets('storage that stays unreadable can be reset, and the sign-in '
      'then goes through', (tester) async {
    await signIn(tester);
    expect(find.textContaining('Secure storage is unavailable'), findsOneWidget);

    await tapReset(tester);
    expect(storage.resets, 0, reason: 'asked first');
    await tester.tap(find.widgetWithText(FilledButton, 'Reset saved data'));
    await tester.pumpAndSettle();

    expect(storage.resets, 1);
    expect((await SessionStore().servers()).single.token, 'new');
    expect(find.textContaining('Secure storage is unavailable'), findsNothing);
  });

  testWidgets('declining the reset deletes nothing', (tester) async {
    await signIn(tester);
    await tapReset(tester);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    expect(storage.resets, 0);
    expect(data, {'saved-servers': 'unreadable'});
  });

  testWidgets('storage that works again meanwhile is not reset', (
    tester,
  ) async {
    // The Keystore can be briefly unavailable, shortly after boot above all.
    // What was saved is then still good.
    await signIn(tester);
    data['saved-servers'] =
        '[{"endpoint":"http://old/api/graphql","username":"bob",'
        '"token":"tok","lastUsed":"2026-09-12T19:00:00.000"}]';
    storage.broken = false;

    await tapReset(tester);
    await tester.tap(find.widgetWithText(FilledButton, 'Reset saved data'));
    await tester.pumpAndSettle();

    expect(storage.resets, 0);
    expect(
      [for (final s in await SessionStore().servers()) s.token],
      ['new', 'tok'],
    );
  });

  testWidgets('any other failure offers no reset', (tester) async {
    storage.broken = false;
    data.clear();
    await signIn(tester);
    expect(find.text('Reset saved data'), findsNothing);
  });

  test('a certificate that cannot be kept fails as unavailable storage', () {
    final certificate = TrustedCertificate(
      host: 'photoview.lan',
  port: 443,
      sha256: 'ab',
      subject: 's',
      issuer: 'i',
      validFrom: DateTime(2026),
      validTo: DateTime(2027),
    );
    expect(
      TrustedCertificateStore().trust(certificate),
      throwsA(isA<StorageUnavailable>()),
    );
  });
}
