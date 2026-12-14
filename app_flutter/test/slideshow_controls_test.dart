import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/media_proxy.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/api/settings_store.dart';
import 'package:photoview/state/album_playlist.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/library.dart';
import 'package:photoview/state/search_limit.dart' show settingsStoreProvider;
import 'package:photoview/widgets/fullscreen_gallery.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

import 'support/localized_app.dart';

final _session = Session(
  endpoint: Uri.parse('http://host:8081/api/graphql'),
  token: 'tok',
  username: 'admin',
);

const _photo1 = MediaItem(id: '1', type: MediaType.photo);
const _video2 = MediaItem(id: '2', type: MediaType.video);
const _photo3 = MediaItem(id: '3', type: MediaType.photo);

/// A player that does as told and ends when the test says so.
class _Player extends VideoPlayerPlatform {
  final calls = <String>[];
  final _events = <int, StreamController<VideoEvent>>{};

  void end() =>
      _events.values.last.add(VideoEvent(eventType: VideoEventType.completed));

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _events.length;
    _events[id] = StreamController<VideoEvent>()
      ..add(
        VideoEvent(
          eventType: VideoEventType.initialized,
          duration: const Duration(minutes: 1),
          size: const Size(160, 90),
        ),
      );
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId]!.stream;

  @override
  Future<void> play(int playerId) async => calls.add('play');

  @override
  Future<void> pause(int playerId) async => calls.add('pause');

  @override
  Future<void> dispose(int playerId) async {}

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async {}

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async =>
      const Duration(seconds: 1);

  @override
  Widget buildView(int playerId) => const SizedBox.expand();
}

class _Proxy extends MediaProxy {
  @override
  Future<Uri> serve(Session session, String mediaUrl) async =>
      Uri.parse('http://localhost/clip.mp4');
}

class _Settings extends SettingsStore {
  int? seconds;

  @override
  Future<int?> slideshowSeconds() async => seconds;

  @override
  Future<void> setSlideshowSeconds(int? value) async => seconds = value;
}

Future<_Settings> _open(
  WidgetTester tester,
  List<MediaItem> media, {
  bool asPlaylist = false,
}) async {
  final settings = _Settings();
  AlbumPlaylist? playlist;
  if (asPlaylist) {
    playlist = AlbumPlaylist(Stream.value(media));
    addTearDown(playlist.dispose);
    await tester.pump();
  }

  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWithValue(_session),
        mediaProxyProvider.overrideWithValue(_Proxy()),
        settingsStoreProvider.overrideWithValue(settings),
        screenAwakeProvider.overrideWithValue((_) async {}),
        mediaDetailsProvider.overrideWith(
          (ref, id) async => MediaDetails(
            media: _photo1,
            title: id,
            videoWebUrl: '/api/photo/clip.mp4',
          ),
        ),
      ],
      child: localizedApp(
        home: FullscreenGallery(
          media: playlist?.media ?? media,
          initialIndex: 0,
          playlist: playlist,
        ),
      ),
    ),
  );
  await _settle(tester);
  return settings;
}

/// Not `pumpAndSettle`: a playing video keeps asking for frames.
Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

Future<void> _showControls(WidgetTester tester) async {
  await tester.tapAt(const Offset(400, 200));
  await _settle(tester);
}

Future<void> _swipe(WidgetTester tester) async {
  await tester.fling(
    find.byType(FullscreenGallery),
    const Offset(-400, 0),
    1500,
  );
  await _settle(tester);
}

void main() {
  late _Player player;
  setUp(() => VideoPlayerPlatform.instance = player = _Player());

  testWidgets('a video plays to its end, then it goes on', (tester) async {
    await _open(tester, [_photo1, _video2, _photo3], asPlaylist: true);

    await tester.pump(const Duration(seconds: 5));
    await _settle(tester);
    expect(find.text('2 / 3'), findsOneWidget);

    await tester.pump(const Duration(seconds: 30));
    await _settle(tester);
    expect(find.text('2 / 3'), findsOneWidget, reason: 'still playing');

    player.end();
    await _settle(tester);
    expect(find.text('3 / 3'), findsOneWidget);
  });

  testWidgets('pausing pauses the video, going on resumes it', (tester) async {
    await _open(tester, [_video2, _photo3], asPlaylist: true);
    expect(player.calls.last, 'play');

    await _showControls(tester);
    await tester.tap(find.byTooltip('Stop slideshow'));
    await _settle(tester);
    expect(player.calls.last, 'pause');

    await tester.tap(find.byTooltip('Start slideshow'));
    await _settle(tester);
    expect(player.calls.last, 'play');
    expect(find.text('1 / 2'), findsOneWidget);
  });

  testWidgets('a swipe gives the new picture its full time', (tester) async {
    await _open(tester, const [
      _photo1,
      _photo3,
      MediaItem(id: '4', type: MediaType.photo),
    ]);
    await tester.tap(find.byTooltip('Start slideshow'));
    await _settle(tester);

    await tester.pump(const Duration(seconds: 3));
    await _swipe(tester);
    expect(find.text('2 / 3'), findsOneWidget);

    await tester.pump(const Duration(seconds: 3));
    await _settle(tester);
    expect(find.text('2 / 3'), findsOneWidget, reason: 'its time is not up');

    await tester.pump(const Duration(seconds: 2));
    await _settle(tester);
    expect(find.text('3 / 3'), findsOneWidget);
  });

  testWidgets('a video swiped to is not cut off', (tester) async {
    await _open(tester, [_photo1, _video2, _photo3]);
    await tester.tap(find.byTooltip('Start slideshow'));
    await _settle(tester);

    await _swipe(tester);
    await tester.pump(const Duration(seconds: 30));
    await _settle(tester);
    expect(find.text('2 / 3'), findsOneWidget);

    player.end();
    await _settle(tester);
    expect(find.text('3 / 3'), findsOneWidget);
  });

  testWidgets('the time per picture is changed from the slideshow', (
    tester,
  ) async {
    final settings = await _open(tester, [_photo1, _photo3]);
    expect(find.byTooltip('Seconds per picture'), findsNothing);

    await tester.tap(find.byTooltip('Start slideshow'));
    await _settle(tester);
    await _showControls(tester);
    await tester.tap(find.byTooltip('Seconds per picture'));
    await _settle(tester);

    await tester.pump(const Duration(seconds: 20));
    await _settle(tester);
    expect(find.text('1 / 2'), findsOneWidget, reason: 'waits for the answer');

    await tester.tap(find.text('10'));
    await _settle(tester);
    expect(settings.seconds, 10);

    await tester.pump(const Duration(seconds: 6));
    await _settle(tester);
    expect(find.text('1 / 2'), findsOneWidget);
    await tester.pump(const Duration(seconds: 4));
    await _settle(tester);
    expect(find.text('2 / 2'), findsOneWidget);
  });

  testWidgets('every button fits on a narrow phone', (tester) async {
    tester.view.physicalSize = const Size(360, 760);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    await _open(tester, [
      for (var i = 0; i < 3400; i++)
        MediaItem(id: '$i', type: MediaType.photo),
    ], asPlaylist: true);
    expect(tester.takeException(), isNull);
    expect(find.text('1 / 3400'), findsOneWidget);
  });
}
