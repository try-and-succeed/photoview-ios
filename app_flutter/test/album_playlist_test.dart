import 'dart:async';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:latlong2/latlong.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/media_order.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/screens/places_screen.dart';
import 'package:photoview/state/album_playlist.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/library.dart';
import 'package:photoview/widgets/fullscreen_gallery.dart';
import 'package:photoview/widgets/play_albums.dart';

import 'support/localized_app.dart';

final _session = Session(
  endpoint: Uri.parse('http://host:8081/api/graphql'),
  token: 'tok',
  username: 'admin',
);

MediaItem _photo(String id) => MediaItem(id: id, type: MediaType.photo);
MediaItem _video(String id) => MediaItem(id: id, type: MediaType.video);

/// A library where the search finds a sub-album on its own too, as the real
/// server does: the word is in its path.
class _Client extends PhotoviewClient {
  _Client() : super(_session);

  final asked = <String>[];

  @override
  Future<({List<FoundAlbum> albums, bool truncated})> albumsMatching(
    String query,
  ) async => (
    albums: const [
      FoundAlbum(id: 'eve', title: 'Eve', path: '/p/Xmas 2019/Eve'),
      FoundAlbum(id: '2020', title: 'Xmas 2020', path: '/p/Xmas 2020'),
      FoundAlbum(id: '2019', title: 'Xmas 2019', path: '/p/Xmas 2019'),
    ],
    truncated: false,
  );

  @override
  Future<PlaylistPage> playlistPage({
    required String albumId,
    required int limit,
    required int offset,
    MediaOrder order = MediaOrder.dateShotAscending,
  }) async {
    asked.add('$albumId@$offset');
    return switch (albumId) {
      '2019' => PlaylistPage(
        media: [_photo('a'), _video('b')],
        subAlbums: const [
          AlbumRef(id: 'food', title: 'food'),
          AlbumRef(id: 'eve', title: 'Eve'),
        ],
      ),
      'eve' => PlaylistPage(media: [_photo('c')]),
      'food' => PlaylistPage(media: [_photo('d')]),
      _ => PlaylistPage(media: [_photo('e')]),
    };
  }
}

Future<List<String>> _ids(_Client client, PlayContent content) async => [
  await for (final page in searchedAlbumMedia(
    findAlbums: () async => (await client.albumsMatching('xmas')).albums,
    fetchPage: (id, offset) =>
        client.playlistPage(albumId: id, limit: 200, offset: offset),
    content: content,
  ))
    for (final item in page) item.id,
];

Future<void> _openPlaylist(WidgetTester tester, AlbumPlaylist playlist) async {
  addTearDown(playlist.dispose);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        sessionProvider.overrideWithValue(_session),
        // No video URL: such a video counts as one that cannot be played.
        mediaDetailsProvider.overrideWith(
          (ref, id) async => MediaDetails(media: _photo(id), title: id),
        ),
        screenAwakeProvider.overrideWithValue((_) async {}),
      ],
      child: localizedApp(
        home: FullscreenGallery(
          media: playlist.media,
          initialIndex: 0,
          playlist: playlist,
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

Future<void> _slide(WidgetTester tester) async {
  await tester.pump(const Duration(seconds: 5));
  await tester.pumpAndSettle();
}

void main() {
  group('searchedAlbumMedia', () {
    test('plays each album once, followed by what is inside it', () async {
      final client = _Client();
      expect(await _ids(client, PlayContent.both), ['a', 'b', 'c', 'd', 'e']);
      expect(client.asked, ['2019@0', 'eve@0', 'food@0', '2020@0']);
    });

    test('keeps to photos or videos', () async {
      expect(await _ids(_Client(), PlayContent.photos), ['a', 'c', 'd', 'e']);
      expect(await _ids(_Client(), PlayContent.videos), ['b']);
    });

    test('reads an album to its last page, repeating nothing', () async {
      final offsets = <int>[];
      final pages = await searchedAlbumMedia(
        findAlbums: () async => const [FoundAlbum(id: '1', title: 'x')],
        fetchPage: (_, offset) async {
          offsets.add(offset);
          return PlaylistPage(
            media: offset == 0
                ? [for (var i = 0; i < playlistPageSize; i++) _photo('$i')]
                : [_photo('${playlistPageSize - 1}'), _photo('last')],
          );
        },
        content: PlayContent.both,
      ).toList();

      expect(offsets, [0, playlistPageSize]);
      expect(pages.last.map((m) => m.id), ['last']);
    });
  });

  group('AlbumPlaylist', () {
    test('in order is ready with the first media, not before', () async {
      final pages = StreamController<List<MediaItem>>();
      final playlist = AlbumPlaylist(pages.stream);
      addTearDown(playlist.dispose);
      var ready = false;
      unawaited(playlist.ready.then((_) => ready = true));

      pages.add([]);
      await pumpEventQueue();
      expect(ready, isFalse);

      pages.add([_photo('1')]);
      await pumpEventQueue();
      expect(ready, isTrue);
      expect(playlist.loading, isTrue);
    });

    test('shuffled is ready once all is here, and mixes all of it', () async {
      final pages = StreamController<List<MediaItem>>();
      final playlist = AlbumPlaylist(
        pages.stream,
        shuffled: true,
        random: Random(1),
      );
      addTearDown(playlist.dispose);
      var ready = false;
      unawaited(playlist.ready.then((_) => ready = true));

      final all = [for (var i = 0; i < 50; i++) '$i'];
      pages.add([for (final id in all) _photo(id)]);
      await pumpEventQueue();
      expect(ready, isFalse);

      await pages.close();
      await pumpEventQueue();
      expect(ready, isTrue);
      final ids = [for (final item in playlist.media) item.id];
      expect(ids, unorderedEquals(all));
      expect(ids, isNot(all));
    });

    test('a failure ends the waiting and keeps what came', () async {
      final pages = StreamController<List<MediaItem>>();
      final playlist = AlbumPlaylist(pages.stream);
      addTearDown(playlist.dispose);
      pages
        ..add([_photo('1')])
        ..addError(StateError('gone'));

      await pumpEventQueue();
      expect(playlist.loading, isFalse);
      expect(playlist.error, isStateError);
      expect(playlist.media, hasLength(1));
    });
  });

  group('places', () {
    DatedMedia dated(MediaItem item, DateTime shotAt) =>
        (item: item, shotAt: shotAt);

    test('fetches in pages, each id once, and notes the dates', () async {
      final asked = <int>[];
      final shotAt = <String, DateTime>{};
      final ids = [for (var i = 0; i < playlistPageSize + 5; i++) '$i', '0'];

      final pages = await placesMedia(
        ids,
        fetch: (page) async {
          asked.add(page.length);
          return [
            for (final id in page)
              dated(id == '3' ? _video(id) : _photo(id), DateTime.utc(2020)),
          ];
        },
        content: PlayContent.photos,
        shotAt: shotAt,
      ).toList();

      expect(asked, [playlistPageSize, 5]);
      final played = [for (final page in pages) ...page];
      expect(played, hasLength(playlistPageSize + 4));
      expect(played.map((m) => m.id), isNot(contains('3')));
      expect(shotAt, hasLength(playlistPageSize + 5));
    });

    test('sorted, waits for all and plays oldest first, undated last', () async {
      final pages = StreamController<List<MediaItem>>();
      final shotAt = {
        'new': DateTime.utc(2024),
        'old': DateTime.utc(2001),
        'none': DateTime.utc(0),
        'mid': DateTime.utc(2010),
      };
      final playlist = AlbumPlaylist(
        pages.stream,
        sortedBy: (a, b) => compareShotAt(shotAt[a.id], shotAt[b.id], a, b),
      );
      addTearDown(playlist.dispose);
      var ready = false;
      unawaited(playlist.ready.then((_) => ready = true));

      pages.add([_photo('new'), _photo('none'), _photo('old')]);
      await pumpEventQueue();
      expect(ready, isFalse);

      pages.add([_photo('mid')]);
      await pages.close();
      await pumpEventQueue();
      expect(ready, isTrue);
      expect(playlist.media.map((m) => m.id), ['old', 'mid', 'new', 'none']);
    });

    test('only the pins inside the part on screen', () {
      PlacesMarker pin(String id, double lat, double lng) => PlacesMarker(
        mediaId: id,
        mediaTitle: id,
        thumbnail: const Thumbnail(url: 'u', width: 1, height: 1),
        latitude: lat,
        longitude: lng,
      );
      final bounds = LatLngBounds(const LatLng(47, 7), const LatLng(55, 15));

      expect(
        markersIn([
          pin('berlin', 52.5, 13.4),
          pin('paris', 48.9, 2.35),
          pin('munich', 48.1, 11.6),
        ], bounds),
        ['berlin', 'munich'],
      );
    });
  });

  testWidgets('playing starts by itself and waits for the rest', (
    tester,
  ) async {
    final pages = StreamController<List<MediaItem>>();
    final playlist = AlbumPlaylist(pages.stream);
    pages.add([_photo('1'), _photo('2')]);
    await tester.pump();
    await _openPlaylist(tester, playlist);
    expect(find.text('1 / 2 …'), findsOneWidget);

    await _slide(tester);
    expect(find.text('2 / 2 …'), findsOneWidget);
    await _slide(tester);
    expect(find.text('2 / 2 …'), findsOneWidget, reason: 'more is coming');

    pages.add([_photo('3')]);
    await tester.pumpAndSettle();
    expect(find.text('3 / 3 …'), findsOneWidget);

    unawaited(pages.close());
    await tester.pumpAndSettle();
    await _slide(tester);
    expect(find.text('1 / 3'), findsOneWidget, reason: 'from the start');
  });

  testWidgets('a video is shown, and one that fails does not stop it', (
    tester,
  ) async {
    final playlist = AlbumPlaylist(
      Stream.value([_photo('1'), _video('2'), _photo('3')]),
    );
    await tester.pump();
    await _openPlaylist(tester, playlist);

    await _slide(tester);
    expect(find.text('2 / 3'), findsOneWidget);
    await _slide(tester);
    expect(find.text('3 / 3'), findsOneWidget);
  });

  testWidgets('the button asks, collects and plays what was chosen', (
    tester,
  ) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          sessionProvider.overrideWithValue(_session),
          clientProvider.overrideWithValue(_Client()),
          mediaDetailsProvider.overrideWith(
            (ref, id) async => MediaDetails(media: _photo(id), title: id),
          ),
          screenAwakeProvider.overrideWithValue((_) async {}),
        ],
        child: localizedApp(
          home: const Scaffold(body: PlayAlbumsButton(query: 'xmas')),
        ),
      ),
    );

    await tester.tap(find.text('Play all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Shuffled'));
    await tester.tap(find.text('Photos'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Start slideshow'));
    await tester.pumpAndSettle();

    expect(find.byType(FullscreenGallery), findsOneWidget);
    expect(find.text('1 / 4'), findsOneWidget);
  });
}
