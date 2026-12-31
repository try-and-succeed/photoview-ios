import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/media_proxy.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/library.dart';
import 'package:photoview/widgets/fullscreen_gallery.dart';

import 'support/localized_app.dart';

final _session = Session(
  endpoint: Uri.parse('http://host:8081/api/graphql'),
  token: 'tok',
  username: 'admin',
);

final _video = MediaItem(id: '1', type: MediaType.video, title: 'clip.mp4');

/// A proxy that cannot start — a port that will not bind, a session that
/// ended under it, or media the instance does not own.
class _FailingProxy extends MediaProxy {
  @override
  Future<Uri> serve(Session session, String mediaUrl) async {
    throw StateError('no server today');
  }
}

/// A proxy that takes its time, as opening the first port may.
class _SlowProxy extends MediaProxy {
  int served = 0;

  @override
  Future<Uri> serve(Session session, String mediaUrl) {
    served++;
    return Completer<Uri>().future;
  }
}

Future<void> _openVideo(WidgetTester tester, MediaProxy proxy) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWithValue(_session),
        mediaProxyProvider.overrideWithValue(proxy),
        mediaDetailsProvider.overrideWith(
          (ref, id) async => MediaDetails(
            media: _video,
            title: 'clip.mp4',
            videoWebUrl: '/api/photo/clip.mp4',
          ),
        ),
      ],
      child: localizedApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () => showFullscreenGallery(
              context,
              media: [_video],
              initialIndex: 0,
            ),
            child: const Text('open'),
          ),
        ),
      ),
    ),
  );

  await tester.tap(find.text('open'));
  // Not pumpAndSettle: a video still being prepared shows a spinner.
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

void main() {
  testWidgets('a player that cannot be prepared says so', (tester) async {
    // The failure used to happen before the try around the playing, so it
    // reached nobody: the spinner turned on and nothing was ever said.
    await _openVideo(tester, _FailingProxy());

    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(find.textContaining('Could not play video'), findsOneWidget);
  });

  testWidgets('a video is prepared once, however often the page is drawn', (
    tester,
  ) async {
    // Each further player went on playing unseen, heard but not stoppable.
    final proxy = _SlowProxy();
    await _openVideo(tester, proxy);

    // Its details are read again, as after a scan or a metadata refresh.
    final container = ProviderScope.containerOf(
      tester.element(find.byType(FullscreenGallery)),
    );
    for (var i = 0; i < 3; i++) {
      container.invalidate(mediaDetailsProvider);
      await tester.pump();
      await tester.pump();
    }

    expect(proxy.served, 1);
  });
}
