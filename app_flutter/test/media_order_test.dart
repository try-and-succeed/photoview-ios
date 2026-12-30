import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/media_order.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/library.dart';
import 'package:photoview/state/media_order.dart' show mediaOrderProvider;

final _session = Session(
  endpoint: Uri.parse('http://host:8081/api/graphql'),
  token: 'tok',
  username: 'admin',
);

class _FixedAuth extends AuthNotifier {
  @override
  Future<Session?> build() async => _session;
}

MediaItem _photo(int i) =>
    MediaItem(id: '$i', type: MediaType.photo, title: '$i.jpg');

/// An album of [size] photos, answered a page at a time, that notes the
/// order and offset of every request.
class _PagedClient extends PhotoviewClient {
  _PagedClient(this.size, {this.repeatAtEdge = false}) : super(_session);

  final int size;

  /// Starts each later page with the previous page's last photo, as when two
  /// photos with the same date swap places between two requests.
  final bool repeatAtEdge;

  final requests = <({int offset, MediaOrder order})>[];

  /// Holds the answers to requests made from now on.
  Future<void>? hold;

  @override
  Future<AlbumPage> album({
    required String albumId,
    required int limit,
    required int offset,
    MediaOrder order = MediaOrder.dateShotAscending,
  }) async {
    requests.add((offset: offset, order: order));
    await hold;
    final start = repeatAtEdge && offset > 0 ? offset - 1 : offset;
    final end = (start + limit).clamp(0, size);
    return AlbumPage(
      title: 'Urlaub',
      media: [for (var i = start; i < end; i++) _photo(i)],
      subAlbums: const [],
    );
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late ProviderContainer container;

  Future<_PagedClient> open(
    int size, {
    Map<String, String> stored = const {},
    bool repeatAtEdge = false,
  }) async {
    // A copy: the mock writes into the map it is given.
    FlutterSecureStorage.setMockInitialValues({...stored});
    final client = _PagedClient(size, repeatAtEdge: repeatAtEdge);
    container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(_FixedAuth.new),
        clientProvider.overrideWithValue(client),
      ],
    );
    addTearDown(container.dispose);
    await container.read(authProvider.future);
    container.listen(albumProvider('7'), (_, _) {});
    return client;
  }

  test('without a stored choice the album comes oldest first', () async {
    final client = await open(3);
    await container.read(albumProvider('7').future);

    expect(client.requests.single.order, MediaOrder.dateShotAscending);
  });

  test('every page is asked for in the stored order', () async {
    final client = await open(250, stored: {'media-order': 'titleDescending'});
    await container.read(albumProvider('7').future);
    await container.read(albumProvider('7').notifier).loadMore();

    expect(client.requests, [
      (offset: 0, order: MediaOrder.titleDescending),
      (offset: 200, order: MediaOrder.titleDescending),
    ]);
    expect(container.read(albumProvider('7')).value!.media, hasLength(250));
  });

  test('a new choice loads the album again from the first page', () async {
    final client = await open(3);
    await container.read(albumProvider('7').future);

    await container
        .read(mediaOrderProvider.notifier)
        .choose(MediaOrder.dateShotDescending);
    await container.read(albumProvider('7').future);

    expect(client.requests.last, (
      offset: 0,
      order: MediaOrder.dateShotDescending,
    ));
    expect(
      await FlutterSecureStorage().read(key: 'media-order'),
      'dateShotDescending',
    );
  });

  test('scrolling during a refresh adds no page to the old list', () async {
    final client = await open(600);
    await container.read(albumProvider('7').future);

    final answers = Completer<void>();
    client.hold = answers.future;
    container.invalidate(albumProvider('7'));
    final refreshed = container.read(albumProvider('7').future);
    final loading = container.read(albumProvider('7').notifier).loadMore();
    answers.complete();
    await refreshed;
    await loading;

    expect([for (final r in client.requests) r.offset], [0, 0]);
    expect(container.read(albumProvider('7')).value!.media, hasLength(200));
  });

  test('a photo that comes again across a page edge shows once', () async {
    await open(250, repeatAtEdge: true);
    await container.read(albumProvider('7').future);
    await container.read(albumProvider('7').notifier).loadMore();

    final ids = [
      for (final item in container.read(albumProvider('7')).value!.media)
        item.id,
    ];
    expect(ids, hasLength(250));
    expect(ids.toSet(), hasLength(250));
  });

  test('each order names the server column and direction', () {
    expect(MediaOrder.dateShotAscending.argument, {
      'order_by': 'date_shot',
      'order_direction': 'ASC',
    });
    expect(MediaOrder.dateShotDescending.argument, {
      'order_by': 'date_shot',
      'order_direction': 'DESC',
    });
    expect(MediaOrder.titleAscending.argument, {
      'order_by': 'title',
      'order_direction': 'ASC',
    });
    expect(MediaOrder.titleDescending.argument, {
      'order_by': 'title',
      'order_direction': 'DESC',
    });
    expect(MediaOrder.byName('bogus'), isNull);
  });
}
