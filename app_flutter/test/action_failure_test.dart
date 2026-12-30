import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/trusted_certificates.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/widgets/action_failure.dart';

import 'support/localized_app.dart';

final _endpoint = Uri.parse('https://photoview.lan/api/graphql');

final _certificate = TrustedCertificate(
  host: 'photoview.lan',
  port: 443,
  sha256: 'bb' * 32,
  subject: 'CN=photoview.lan',
  issuer: 'CN=Caddy Local Authority',
  validFrom: DateTime.utc(2026, 9, 21, 15),
  // Twelve hours, as Caddy's internal CA issues them — which is why a session
  // that worked in the evening fails on the next thing tapped in the morning.
  validTo: DateTime.utc(2026, 9, 22, 3),
);

class _RecordingStore extends TrustedCertificateStore {
  final trusted = <TrustedCertificate>[];

  @override
  Future<void> trust(TrustedCertificate certificate) async {
    trusted.add(certificate);
  }
}

/// Holds the write open, so the screen can be left while it is in flight.
class _SlowStore extends TrustedCertificateStore {
  final finished = Completer<void>();
  final asked = <TrustedCertificate>[];

  @override
  Future<void> trust(TrustedCertificate certificate) {
    asked.add(certificate);
    return finished.future;
  }
}

class _UnwritableStore extends TrustedCertificateStore {
  @override
  Future<void> trust(TrustedCertificate certificate) async {
    throw StateError('secure storage is full');
  }
}

/// A screen with one button, which fails the way an action does.
class _Harness extends ConsumerWidget {
  final Object error;
  final VoidCallback? onRetry;
  final Future<TrustedCertificate?> Function(Uri) probe;
  final Future<bool> Function(BuildContext, TrustedCertificate, {bool replacesTrusted}) confirm;

  final bool retryAnyError;

  const _Harness({
    required this.error,
    required this.probe,
    required this.confirm,
    this.onRetry,
    this.retryAnyError = false,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) => Scaffold(
    body: Center(
      child: ElevatedButton(
        onPressed: () => showActionFailure(
          context,
          ref,
          error: error,
          message: (description) => 'Scan failed: $description',
          retry: onRetry,
          retryAnyError: retryAnyError,
          probe: probe,
          confirm: confirm,
        ),
        child: const Text('act'),
      ),
    ),
  );
}

Future<void> _pump(
  WidgetTester tester, {
  required Object error,
  required TrustedCertificateStore store,
  VoidCallback? onRetry,
  Future<TrustedCertificate?> Function(Uri)? probe,
  bool accept = true,
}) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [trustedCertificatesProvider.overrideWithValue(store)],
      child: localizedApp(
        home: _Harness(
          error: error,
          onRetry: onRetry,
          probe: probe ?? (_) async => _certificate,
          confirm: (_, _, {bool replacesTrusted = false}) async => accept,
        ),
      ),
    ),
  );
}

void main() {
  testWidgets('an ordinary failure is just reported', (tester) async {
    await _pump(
      tester,
      error: const ApiException('Connection failed', problem: ApiProblem.unreachable),
      store: _RecordingStore(),
    );

    await tester.tap(find.text('act'));
    await tester.pumpAndSettle();

    expect(find.textContaining('Scan failed:'), findsOneWidget);
    expect(
      find.text('Review certificate'),
      findsNothing,
      reason: 'there is no certificate to look at',
    );
  });

  testWidgets('an untrusted certificate can be reviewed from the message', (
    tester,
  ) async {
    final store = _RecordingStore();
    var retried = 0;

    await _pump(
      tester,
      error: CertificateNotTrustedException(_endpoint),
      store: store,
      onRetry: () => retried++,
    );

    await tester.tap(find.text('act'));
    await tester.pumpAndSettle();

    // The whole point: the action that failed offers the way out, instead of
    // leaving the user on a screen whose contents still look fine.
    expect(find.text('Review certificate'), findsOneWidget);

    await tester.tap(find.text('Review certificate'));
    await tester.pumpAndSettle();

    expect(store.trusted.single.sha256, _certificate.sha256);
    expect(retried, 1, reason: 'the scan is tried again once it can work');
  });

  testWidgets('declining the certificate says so and retries nothing', (
    tester,
  ) async {
    final store = _RecordingStore();
    var retried = 0;

    await _pump(
      tester,
      error: CertificateNotTrustedException(_endpoint),
      store: store,
      onRetry: () => retried++,
      accept: false,
    );

    await tester.tap(find.text('act'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review certificate'));
    await tester.pumpAndSettle();

    expect(store.trusted, isEmpty);
    expect(retried, 0);
    expect(find.textContaining('not accepted'), findsOneWidget);
  });

  testWidgets('a certificate that cannot be stored is not reported as trusted', (
    tester,
  ) async {
    var retried = 0;

    await _pump(
      tester,
      error: CertificateNotTrustedException(_endpoint),
      store: _UnwritableStore(),
      onRetry: () => retried++,
    );

    await tester.tap(find.text('act'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review certificate'));
    await tester.pumpAndSettle();

    expect(retried, 0, reason: 'retrying would fail the same way');
    expect(find.textContaining('Could not trust this certificate'), findsOneWidget);
  });

  testWidgets('nothing to show is worth one more attempt', (tester) async {
    var retried = 0;

    // A probe that finds nothing means the certificate validates on its own
    // now, or the host is unreachable — the next attempt settles which.
    await _pump(
      tester,
      error: CertificateNotTrustedException(_endpoint),
      store: _RecordingStore(),
      onRetry: () => retried++,
      probe: (_) async => null,
    );

    await tester.tap(find.text('act'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review certificate'));
    await tester.pumpAndSettle();

    expect(retried, 1);
  });

  testWidgets('a screen left while the decision is stored is not retried', (
    tester,
  ) async {
    // Storing takes a moment, and the user can back out of the album in it.
    // The retry would then run against a context whose screen is gone, and
    // throw before reaching its own `mounted` check.
    final store = _SlowStore();
    var retried = 0;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [trustedCertificatesProvider.overrideWithValue(store)],
        child: localizedApp(
          home: _Harness(
            error: CertificateNotTrustedException(_endpoint),
            onRetry: () => retried++,
            probe: (_) async => _certificate,
            confirm: (_, _, {bool replacesTrusted = false}) async => true,
          ),
        ),
      ),
    );

    await tester.tap(find.text('act'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review certificate'));
    await tester.pump();

    // The screen goes away while the write is still in flight. The same
    // overrides stay in place: Riverpod refuses to have their number change
    // under a scope that is being rebuilt rather than replaced.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [trustedCertificatesProvider.overrideWithValue(store)],
        child: localizedApp(
          home: const Scaffold(body: Center(child: Text('gone'))),
        ),
      ),
    );
    store.finished.complete();
    await tester.pumpAndSettle();

    expect(
      store.asked,
      hasLength(1),
      reason: 'the decision is stored regardless — other screens need it',
    );
    expect(retried, 0, reason: 'nothing to retry on a screen that is gone');
    expect(
      find.textContaining('cannot be tried again from here'),
      findsOneWidget,
      reason: 'said, not silently skipped',
    );
  });

  testWidgets('a retry tapped after its screen was left says it cannot run', (
    tester,
  ) async {
    // The message outlives the screen; the retry cannot. A button that does
    // nothing would be taken for one that worked.
    final store = _RecordingStore();
    var retried = 0;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [trustedCertificatesProvider.overrideWithValue(store)],
        child: localizedApp(
          home: _Harness(
            error: Exception('offline'),
            onRetry: () => retried++,
            retryAnyError: true,
            probe: (_) async => null,
            confirm: (_, _, {bool replacesTrusted = false}) async => true,
          ),
        ),
      ),
    );
    await tester.tap(find.text('act'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [trustedCertificatesProvider.overrideWithValue(store)],
        child: localizedApp(
          home: const Scaffold(body: Center(child: Text('gone'))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(retried, 0);
    expect(
      find.textContaining('cannot be tried again from here'),
      findsOneWidget,
    );
  });

  testWidgets('a certificate review tapped after its screen was left says so', (
    tester,
  ) async {
    final store = _RecordingStore();
    var retried = 0;

    await tester.pumpWidget(
      ProviderScope(
        overrides: [trustedCertificatesProvider.overrideWithValue(store)],
        child: localizedApp(
          home: _Harness(
            error: CertificateNotTrustedException(_endpoint),
            onRetry: () => retried++,
            probe: (_) async => _certificate,
            confirm: (_, _, {bool replacesTrusted = false}) async => true,
          ),
        ),
      ),
    );
    await tester.tap(find.text('act'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(
      ProviderScope(
        overrides: [trustedCertificatesProvider.overrideWithValue(store)],
        child: localizedApp(
          home: const Scaffold(body: Center(child: Text('gone'))),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Review certificate'));
    await tester.pumpAndSettle();

    expect(retried, 0);
    expect(
      find.textContaining('cannot be tried again from here'),
      findsOneWidget,
    );
  });

  testWidgets('a retry for any failure runs while its screen is there', (
    tester,
  ) async {
    var retried = 0;
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          trustedCertificatesProvider.overrideWithValue(_RecordingStore()),
        ],
        child: localizedApp(
          home: _Harness(
            error: Exception('offline'),
            onRetry: () => retried++,
            retryAnyError: true,
            probe: (_) async => null,
            confirm: (_, _, {bool replacesTrusted = false}) async => true,
          ),
        ),
      ),
    );
    await tester.tap(find.text('act'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(retried, 1);
  });

  testWidgets('a second failure replaces the first instead of queueing', (
    tester,
  ) async {
    await _pump(
      tester,
      error: const ApiException('Connection failed', problem: ApiProblem.unreachable),
      store: _RecordingStore(),
    );

    await tester.tap(find.text('act'));
    await tester.pump();
    await tester.tap(find.text('act'));
    await tester.pump();

    // Two identical messages in a queue is what made a failed scan look like a
    // successful one: the answer on screen belonged to an earlier tap.
    expect(find.textContaining('Scan failed:'), findsOneWidget);

    await tester.pumpAndSettle();
  });
}
