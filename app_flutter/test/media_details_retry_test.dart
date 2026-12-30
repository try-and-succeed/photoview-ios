import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/library.dart';
import 'package:photoview/widgets/fullscreen_gallery.dart';
import 'package:photoview/widgets/media_details_sheet.dart';

import 'support/localized_app.dart';

final _session = Session(
  endpoint: Uri.parse('http://host:8081/api/graphql'),
  token: 'tok',
  username: 'admin',
);

const _photo = MediaItem(id: '1', type: MediaType.photo, title: 'a.jpg');
const _video = MediaItem(id: '2', type: MediaType.video, title: 'clip.mp4');

/// Answers for one photo's details, failing the first [failures] times.
class _FlakyClient extends PhotoviewClient {
  _FlakyClient({this.failures = 0}) : super(_session);

  int failures;
  int requests = 0;

  /// Holds the answers back.
  Future<void>? hold;

  @override
  Future<MediaDetails> mediaDetails(String mediaId) async {
    requests++;
    await hold;
    if (failures > 0) {
      failures--;
      throw const ApiException(
        'gone',
        problem: ApiProblem.unreachable,
        detail: 'gone',
      );
    }
    return MediaDetails(
      media: mediaId == '1' ? _photo : _video,
      title: 'answered.jpg',
    );
  }
}

class _FixedAuth extends AuthNotifier {
  @override
  Future<Session?> build() async => _session;
}

void main() {
  group('the details of a photo', () {
    late _FlakyClient client;
    late ProviderContainer container;

    Future<void> start({int failures = 0}) async {
      client = _FlakyClient(failures: failures);
      container = ProviderContainer(
        overrides: [
          authProvider.overrideWith(_FixedAuth.new),
          clientProvider.overrideWithValue(client),
        ],
      );
      addTearDown(container.dispose);
      await container.read(authProvider.future);
    }

    /// Opens the photo, as a gallery page does, and leaves it again.
    Future<AsyncValue<MediaDetails>> visit() async {
      final page = container.listen(mediaDetailsProvider('1'), (_, _) {});
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final seen = page.read();
      page.close();
      await Future<void>.delayed(const Duration(milliseconds: 10));
      return seen;
    }

    test('are asked for again after a failure', () async {
      // The failure used to be kept until the next sign-in: the photo stayed
      // a thumbnail, with no details and no download.
      await start(failures: 1);

      expect((await visit()).hasError, isTrue);
      expect((await visit()).value?.title, 'answered.jpg');
    });

    test('are kept once they are there', () async {
      await start();

      await visit();
      await visit();

      expect(client.requests, 1);
    });

    test('arrive for someone who only waits for them, without watching, as '
        'sharing does', () async {
      await start(failures: 1);
      final answers = Completer<void>();
      client.hold = answers.future;

      final failed = container.read(mediaDetailsProvider('1').future);
      final outcome = expectLater(failed, throwsA(isA<ApiException>()));
      await Future<void>.delayed(const Duration(milliseconds: 10));
      answers.complete();
      await outcome;
      await Future<void>.delayed(const Duration(milliseconds: 10));

      final details = await container.read(mediaDetailsProvider('1').future);
      expect(details.title, 'answered.jpg');
    });
  });

  Future<_FlakyClient> pump(WidgetTester tester, Widget home) async {
    final client = _FlakyClient(failures: 1);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith(_FixedAuth.new),
          clientProvider.overrideWithValue(client),
        ],
        child: localizedApp(home: home),
      ),
    );
    await tester.pumpAndSettle();
    return client;
  }

  testWidgets('the details sheet offers a retry', (tester) async {
    await pump(
      tester,
      const Scaffold(
        body: MediaDetailsSheet(
          media: [_photo],
          initialIndex: 0,
          showPreview: false,
        ),
      ),
    );
    expect(find.text('Loading…'), findsNothing);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();

    expect(find.text('answered.jpg'), findsOneWidget);
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('a video whose details failed offers a retry', (tester) async {
    final client = await pump(
      tester,
      Builder(
        builder: (context) => TextButton(
          onPressed: () => showFullscreenGallery(
            context,
            media: const [_video],
            initialIndex: 0,
          ),
          child: const Text('open'),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Retry'));
    // The gallery first waits whether a second tap makes it a zoom.
    await tester.pump(const Duration(milliseconds: 500));
    await tester.pumpAndSettle();

    expect(client.requests, 2);
    expect(find.text('Retry'), findsNothing);
  });
}
