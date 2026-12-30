import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/media_order.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/screens/album_screen.dart';
import 'package:photoview/screens/albums_screen.dart';
import 'package:photoview/screens/all_photos_screen.dart';
import 'package:photoview/screens/search_screen.dart';
import 'package:photoview/state/album_playlist.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/photos_below.dart';
import 'package:photoview/state/search_limit.dart';
import 'package:photoview/widgets/fullscreen_gallery.dart';
import 'package:photoview/widgets/media_grid.dart';

import 'support/localized_app.dart';

final _session = Session(
  endpoint: Uri.parse('http://host:8081/api/graphql'),
  token: 'tok',
  username: 'admin',
);

class _FixedAuth extends AuthNotifier {
  @override
  Future<Session?> build() async => _session;
}

PhotosSource _below(String? albumId) => (albumId: albumId, query: null);

AlbumRef _ref(String id) => AlbumRef(id: id, title: 'Album $id');

/// root (1 photo) > 2 (nothing of its own) > 2a (3 photos)
///                > 10 (250 photos)
class _Client extends PhotoviewClient {
  _Client() : super(_session);

  static const _sizes = {'root': 1, '2': 0, '2a': 3, '10': 250};
  final below = {
    'root': [_ref('10'), _ref('2')],
    '2': [_ref('2a')],
  };

  final asked = <String>[];
  final orders = <MediaOrder>{};

  /// Fails the first request for this album.
  String? failOnce;

  List<MediaItem> _media(String id, int limit, int offset) => [
    for (var i = offset; i < _sizes[id]! && i < offset + limit; i++)
      MediaItem(id: '$id-$i', type: MediaType.photo, title: '$id-$i.jpg'),
  ];

  @override
  Future<List<AlbumItem>> myAlbums() async => [
    for (final album in below['root']!)
      AlbumItem(id: album.id, title: album.title),
  ];

  @override
  Future<AlbumRef?> ownedParentAlbum(String albumId) async => _ref('root');

  /// Albums a search finds, as the server sends them: in no useful order,
  /// and with those inside a found one.
  bool truncated = false;

  @override
  Future<({List<FoundAlbum> albums, bool truncated})> albumsMatching(
    String query,
  ) async => (
    albums: const [
      FoundAlbum(id: '10', title: 'Album 10', path: '/p/b'),
      FoundAlbum(id: '2a', title: 'Album 2a', path: '/p/a/x'),
      FoundAlbum(id: '2', title: 'Album 2', path: '/p/a'),
    ],
    truncated: truncated,
  );

  @override
  Future<SearchResults> search(
    String query, {
    int? limitMedia,
    int? limitAlbums,
  }) async => SearchResults(
    query: query,
    albums: const [AlbumItem(id: '10', title: 'Album 10')],
  );

  @override
  Future<AlbumPage> album({
    required String albumId,
    required int limit,
    required int offset,
    MediaOrder order = MediaOrder.dateShotAscending,
  }) async => AlbumPage(
    title: 'Album $albumId',
    media: _media(albumId, limit, offset),
    subAlbums: [
      for (final album in below[albumId] ?? const <AlbumRef>[])
        AlbumItem(id: album.id, title: album.title),
    ],
  );

  @override
  Future<PlaylistPage> playlistPage({
    required String albumId,
    required int limit,
    required int offset,
    MediaOrder order = MediaOrder.dateShotAscending,
  }) async {
    asked.add('$albumId@$offset');
    orders.add(order);
    if (failOnce == albumId) {
      failOnce = null;
      throw const ApiException('gone', problem: ApiProblem.unreachable);
    }
    return PlaylistPage(
      media: _media(albumId, limit, offset),
      subAlbums: below[albumId] ?? const [],
    );
  }
}

List<Override> _overrides(_Client client) => [
  authProvider.overrideWith(_FixedAuth.new),
  clientProvider.overrideWithValue(client),
];

Future<void> _open(WidgetTester tester, _Client client, Widget home) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: _overrides(client),
      child: localizedApp(home: home),
    ),
  );
  // Not pumpAndSettle: the sign of more to come keeps turning.
  await _settle(tester);
}

Future<void> _settle(WidgetTester tester) async {
  for (var i = 0; i < 12; i++) {
    await tester.pump(const Duration(milliseconds: 50));
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  Future<ProviderContainer> container(_Client client, String? albumId) async {
    final container = ProviderContainer(overrides: _overrides(client));
    addTearDown(container.dispose);
    await container.read(authProvider.future);
    container.listen(photosBelowProvider(_below(albumId)), (_, _) {});
    return container;
  }

  test('goes through the library once, albums in natural order', () async {
    final client = _Client();
    final c = await container(client, null);
    var data = await c.read(photosBelowProvider(_below(null)).future);
    expect(data.media, hasLength(1), reason: 'only the first page at first');

    while (data.hasMore) {
      await c.read(photosBelowProvider(_below(null)).notifier).loadMore();
      data = c.read(photosBelowProvider(_below(null))).value!;
    }

    expect(client.asked, ['root@0', '2@0', '2a@0', '10@0', '10@200']);
    expect(data.albums.map((a) => (a.album.id, a.start)), [
      ('root', 0),
      ('2a', 1),
      ('10', 4),
    ]);
    expect(data.media.map((m) => m.id).toSet(), hasLength(254));
  });

  test('keeps to the chosen orders', () async {
    FlutterSecureStorage.setMockInitialValues({
      'media-order': 'titleDescending',
      'album-order': 'titleDescending',
    });
    final client = _Client();
    final c = await container(client, 'root');
    await c.read(photosBelowProvider(_below('root')).future);
    await c.read(photosBelowProvider(_below('root')).notifier).loadMore();

    expect(client.asked, ['root@0', '10@0']);
    expect(client.orders, {MediaOrder.titleDescending});
  });

  test('a failure keeps what is there and goes on from there', () async {
    final client = _Client()..failOnce = '2a';
    final c = await container(client, 'root');
    await c.read(photosBelowProvider(_below('root')).future);
    final notifier = c.read(photosBelowProvider(_below('root')).notifier);

    await notifier.loadMore();
    var data = c.read(photosBelowProvider(_below('root'))).value!;
    expect(data.error, isA<ApiException>());
    expect(data.media, hasLength(1));

    await notifier.loadMore();
    data = c.read(photosBelowProvider(_below('root'))).value!;
    expect(data.error, isNull);
    expect(data.media, hasLength(4));
    expect(client.asked, ['root@0', '2@0', '2a@0', '2a@0']);
  });

  test('albums that contain each other do not go round for ever', () async {
    final client = _Client()..below['2a'] = [_ref('root')];
    final c = await container(client, null);
    final playlist = c.read(belowPlaylistProvider)(
      null,
      content: PlayContent.both,
      shuffled: true,
    );
    addTearDown(playlist.dispose);
    await playlist.ready;

    expect(playlist.error, isNull);
    expect(playlist.media, hasLength(254));
  });

  testWidgets('the album list leads to everything below it', (tester) async {
    await _open(tester, _Client(), const AlbumsScreen());
    expect(find.text('Play all'), findsOneWidget);

    await tester.tap(find.text('All photos'));
    await _settle(tester);

    expect(find.byType(AllPhotosScreen), findsOneWidget);
    expect(find.text('Album root'), findsOneWidget);
    expect(find.text('Album 2a'), findsOneWidget);
    expect(find.text('Album 2'), findsNothing, reason: 'it holds no photos');
    expect(find.byType(MediaThumbnail), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('more is loaded only when scrolling comes near', (tester) async {
    final client = _Client();
    await _open(tester, client, const AllPhotosScreen(albumId: 'root'));
    expect(client.asked.last, '10@0');

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -20000));
    await _settle(tester);
    expect(client.asked.last, '10@200');
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('the gallery pages on into the next album', (tester) async {
    await _open(tester, _Client(), const AllPhotosScreen(albumId: 'root'));
    await tester.tap(find.byType(MediaThumbnail).at(1));
    await _settle(tester);

    final gallery = tester.widget<FullscreenGallery>(
      find.byType(FullscreenGallery),
    );
    expect(gallery.media[gallery.initialIndex].id, '2a-0');
    expect(gallery.media.length, greaterThan(4));
  });

  testWidgets('follows the switch to the list', (tester) async {
    await _open(tester, _Client(), const AllPhotosScreen(albumId: 'root'));
    await tester.tap(find.byType(MediaLayoutButton));
    await _settle(tester);

    expect(find.byType(MediaThumbnail), findsNothing);
    expect(find.byType(MediaListRow), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('an album without sub-albums only offers to play', (
    tester,
  ) async {
    await _open(
      tester,
      _Client(),
      const AlbumScreen(albumId: '2a', title: 'Album 2a'),
    );
    expect(find.text('Play all'), findsOneWidget);
    expect(find.text('All photos'), findsNothing);
  });

  Future<void> search(WidgetTester tester, _Client client) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          ..._overrides(client),
          searchLimitProvider.overrideWith(
            (ref) async => const SearchLimit(
              value: 10,
              source: SearchLimitSource.device,
            ),
          ),
        ],
        child: localizedApp(home: const SearchScreen()),
      ),
    );
    await tester.enterText(find.byType(TextField), '2019 aida');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await _settle(tester);
  }

  testWidgets('a search leads to all photos of every album it finds', (
    tester,
  ) async {
    final client = _Client();
    await search(tester, client);
    expect(find.text('Play all'), findsOneWidget);

    await tester.tap(find.text('All photos'));
    await _settle(tester);

    expect(find.text('All photos · 2019 aida'), findsOneWidget);
    // Not just the one album on the search screen, by path, each once.
    expect(client.asked, ['2@0', '2a@0', '10@0']);
    expect(find.text('Album 2a'), findsOneWidget);
    expect(find.byType(MediaThumbnail), findsWidgets);
    expect(find.textContaining('More than'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('says so when the server may know more albums', (tester) async {
    await _open(
      tester,
      _Client()..truncated = true,
      const AllPhotosScreen(query: 'urlaub'),
    );
    expect(find.textContaining('More than'), findsOneWidget);
  });

  testWidgets('heading and actions fit a narrow phone with large text', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearAllTestValues);

    await search(tester, _Client());
    expect(find.text('All photos'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
