import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/models.dart';
import 'album_order.dart';
import 'auth.dart';
import 'library.dart';
import 'media_order.dart';

/// What of the albums is played.
enum PlayContent {
  photos,
  videos,
  both;

  bool includes(MediaItem item) => switch (this) {
    PlayContent.photos => item.type == MediaType.photo,
    PlayContent.videos => item.type == MediaType.video,
    PlayContent.both => true,
  };
}

/// The media of many albums, or of many places, arriving page by page.
///
/// In the order it arrives it can be played from the first page on, and
/// [media] grows while it plays. [shuffled] or [sortedBy], it is ready only
/// once everything is here: a shuffle of the first page would play the first
/// album first, and the first page in order is not the start of all of it.
class AlbumPlaylist extends ChangeNotifier {
  final bool shuffled;

  /// How to order everything once it is here, unless [shuffled].
  final Comparator<MediaItem>? sortedBy;

  bool get _waitsForAll => shuffled || sortedBy != null;

  /// Grows in place, only ever at the end, until [loading] is over.
  final List<MediaItem> media = [];

  /// Whether more may still come.
  bool get loading => _loading;
  bool _loading = true;

  /// Whether the search may have found more albums than the server sends.
  bool truncated = false;

  /// What cut the loading short, if anything did.
  Object? get error => _error;
  Object? _error;

  /// Completes, never with an error, once playing can start or is known to
  /// be impossible.
  Future<void> get ready => _ready.future;
  final _ready = Completer<void>();

  late final StreamSubscription<List<MediaItem>> _pages;

  AlbumPlaylist(
    Stream<List<MediaItem>> pages, {
    this.shuffled = false,
    this.sortedBy,
    Random? random,
  }) {
    _pages = pages.listen(
      (page) {
        if (page.isEmpty) return;
        media.addAll(page);
        if (!_waitsForAll) _markReady();
        notifyListeners();
      },
      onError: (Object error) {
        _error = error;
        _finish();
      },
      onDone: () {
        final order = sortedBy;
        if (shuffled) {
          media.shuffle(random);
        } else if (order != null) {
          media.sort(order);
        }
        _finish();
      },
      cancelOnError: true,
    );
  }

  void _finish() {
    _loading = false;
    _markReady();
    notifyListeners();
  }

  void _markReady() {
    if (!_ready.isCompleted) _ready.complete();
  }

  @override
  void dispose() {
    unawaited(_pages.cancel());
    super.dispose();
  }
}

/// The most media asked for at once. No thumbnail has to be made for it, so
/// this only bounds the size of one answer.
const playlistPageSize = 200;

typedef PlaylistLoader =
    AlbumPlaylist Function(
      String query, {
      required PlayContent content,
      required bool shuffled,
    });

/// Starts loading the media of every album a search finds.
final albumPlaylistProvider = Provider<PlaylistLoader>(
  (ref) => (query, {required content, required shuffled}) {
    final guarded = _onOneAccount(ref);

    late final AlbumPlaylist playlist;
    return playlist = AlbumPlaylist(
      searchedAlbumMedia(
        findAlbums: () async {
          final found = await guarded((c) => c.albumsMatching(query));
          playlist.truncated = found.truncated;
          return found.albums;
        },
        fetchPage: (albumId, offset) => guarded(
          (c) => c.playlistPage(
            albumId: albumId,
            limit: playlistPageSize,
            offset: offset,
          ),
        ),
        content: content,
      ),
      shuffled: shuffled,
    );
  },
);

typedef PlacesPlaylistLoader =
    AlbumPlaylist Function(
      List<String> mediaIds, {
      required PlayContent content,
      required bool shuffled,
    });

/// Starts loading the media behind map pins, to be played oldest first or
/// shuffled.
final placesPlaylistProvider = Provider<PlacesPlaylistLoader>(
  (ref) => (mediaIds, {required content, required shuffled}) {
    // One client throughout: ids of one account mean nothing to the next.
    final client = ref.requireClient;
    final shotAt = <String, DateTime>{};

    return AlbumPlaylist(
      placesMedia(
        mediaIds,
        fetch: (ids) => ref.guardedRead((current) {
          if (!identical(current, client)) {
            throw StateError('The account changed while loading');
          }
          return client.datedMediaList(ids);
        }),
        content: content,
        shotAt: shotAt,
      ),
      shuffled: shuffled,
      sortedBy: (a, b) => compareShotAt(shotAt[a.id], shotAt[b.id], a, b),
    );
  },
);

/// The media of [mediaIds], [playlistPageSize] at a time, each once. Notes in
/// [shotAt] when each was taken, for the order they are played in.
Stream<List<MediaItem>> placesMedia(
  List<String> mediaIds, {
  required Future<List<DatedMedia>> Function(List<String> ids) fetch,
  required PlayContent content,
  required Map<String, DateTime> shotAt,
}) async* {
  final unique = mediaIds.toSet().toList();
  for (var start = 0; start < unique.length; start += playlistPageSize) {
    final page = await fetch(
      unique.sublist(start, min(start + playlistPageSize, unique.length)),
    );
    for (final dated in page) {
      shotAt[dated.item.id] = dated.shotAt;
    }
    // Also when nothing is left of it: a cancelled stream ends here.
    yield [
      for (final dated in page)
        if (content.includes(dated.item)) dated.item,
    ];
  }
}

/// Oldest first; what has no date comes last, and ties go by id so the
/// order is the same each time.
int compareShotAt(DateTime? a, DateTime? b, MediaItem left, MediaItem right) {
  final undatedA = a == null || a.year <= 1;
  final undatedB = b == null || b.year <= 1;
  if (undatedA != undatedB) return undatedA ? 1 : -1;
  if (!undatedA && !undatedB) {
    final order = a.compareTo(b);
    if (order != 0) return order;
  }
  return left.id.compareTo(right.id);
}

/// The media of the found albums and everything below them, album by album:
/// an album's own first, then each of its sub-albums.
///
/// The albums go by their path on the server, so an album always comes before
/// the ones inside it. That matters because the search finds those too — their
/// path holds the word — and each album must be played once, in its place.
Stream<List<MediaItem>> searchedAlbumMedia({
  required Future<List<FoundAlbum>> Function() findAlbums,
  required Future<PlaylistPage> Function(String albumId, int offset) fetchPage,
  required PlayContent content,
}) async* {
  yield* _mediaOf(_walkOf(await findAlbums(), fetchPage), content);
}

AlbumWalk _walkOf(
  List<FoundAlbum> found,
  Future<PlaylistPage> Function(String albumId, int offset) fetchPage, {
  bool truncated = false,
}) {
  final byPath = [...found]..sort((a, b) => _comparePaths(a.path, b.path));

  return AlbumWalk(
    [for (final album in byPath) AlbumRef(id: album.id, title: album.title)],
    fetchPage: fetchPage,
    arrange: (albums) =>
        [...albums]..sort((a, b) => _comparePaths(a.title, b.title)),
    truncated: truncated,
  );
}

/// A walk through every album a search finds and everything below them, the
/// albums in the order [albumPlaylistProvider] plays them.
Future<AlbumWalk> walkFound(
  Ref ref,
  String query, {
  required MediaOrder mediaOrder,
}) async {
  final guarded = _onOneAccount(ref);
  final found = await guarded((c) => c.albumsMatching(query));

  return _walkOf(
    found.albums,
    (id, offset) => guarded(
      (c) => c.playlistPage(
        albumId: id,
        limit: playlistPageSize,
        offset: offset,
        order: mediaOrder,
      ),
    ),
    truncated: found.truncated,
  );
}

Stream<List<MediaItem>> _mediaOf(AlbumWalk walk, PlayContent content) async* {
  while (true) {
    final page = await walk.next();
    if (page == null) return;
    // Also when nothing is left of it: a cancelled stream ends here.
    yield [
      for (final item in page.media)
        if (content.includes(item)) item,
    ];
  }
}

/// Goes through albums and everything below them, a page at a time: an
/// album's own media first, then each of its sub-albums. Every album and
/// every item comes once.
class AlbumWalk {
  final Future<PlaylistPage> Function(String albumId, int offset) fetchPage;

  /// Puts the sub-albums of one album in order.
  final List<AlbumRef> Function(List<AlbumRef> albums) arrange;

  /// Whether the server may know more albums than the walk starts from.
  final bool truncated;

  /// A stack rather than recursion, the next album last.
  final List<AlbumRef> _waiting;
  final _visited = <String>{};

  /// A page can repeat an item when two share a date across its edge.
  final _seen = <String>{};

  /// The album whose pages are being read, and how far.
  AlbumRef? _current;
  var _offset = 0;

  AlbumWalk(
    List<AlbumRef> albums, {
    required this.fetchPage,
    required this.arrange,
    this.truncated = false,
  }) : _waiting = [...albums.reversed];

  bool get isDone =>
      _current == null && _waiting.every((a) => _visited.contains(a.id));

  /// The next page, possibly without media, or null at the end.
  ///
  /// A failure changes nothing, so calling again asks for the same page.
  Future<({AlbumRef album, List<MediaItem> media})?> next() async {
    while (_current == null) {
      if (_waiting.isEmpty) return null;
      final album = _waiting.removeLast();
      if (_visited.add(album.id)) _current = album;
    }

    final album = _current!;
    final page = await fetchPage(album.id, _offset);

    if (_offset == 0) _waiting.addAll(arrange(page.subAlbums).reversed);
    if (page.media.length < playlistPageSize) {
      _current = null;
      _offset = 0;
    } else {
      _offset += page.media.length;
    }

    return (
      album: album,
      media: [
        for (final item in page.media)
          if (_seen.add(item.id)) item,
      ],
    );
  }
}

/// A walk through [albumId] and everything below it, or through the whole
/// library for null.
Future<AlbumWalk> walkBelow(
  Ref ref,
  String? albumId, {
  required MediaOrder mediaOrder,
  required AlbumOrder albumOrder,
}) async {
  final guarded = _onOneAccount(ref);

  final List<AlbumRef> start;
  if (albumId != null) {
    // Its name comes from the server too, for the heading.
    final page = await guarded(
      (c) => c.album(albumId: albumId, limit: 1, offset: 0),
    );
    start = [AlbumRef(id: albumId, title: page.title)];
  } else {
    final albums = await ref.read(myAlbumsProvider.future);
    // The root album the list leaves out can hold photos of its own. A
    // failure to find it is asked about again rather than remembered.
    if (ref.read(hiddenRootAlbumProvider).hasError) {
      ref.invalidate(hiddenRootAlbumProvider);
    }
    final root = await ref.read(hiddenRootAlbumProvider.future);
    // The listed albums as well, though they are below the root: the walk
    // takes each once, wherever it meets it first.
    start = [
      ?root,
      ...orderedAlbumRefs([
        for (final album in albums) AlbumRef(id: album.id, title: album.title),
      ], albumOrder),
    ];
  }

  return AlbumWalk(
    start,
    fetchPage: (id, offset) => guarded(
      (c) => c.playlistPage(
        albumId: id,
        limit: playlistPageSize,
        offset: offset,
        order: mediaOrder,
      ),
    ),
    arrange: (albums) => orderedAlbumRefs(albums, albumOrder),
  );
}

typedef BelowPlaylistLoader =
    AlbumPlaylist Function(
      String? albumId, {
      required PlayContent content,
      required bool shuffled,
    });

/// Starts loading an album and everything below it, or the whole library for
/// null, in the order [walkBelow] shows it.
final belowPlaylistProvider = Provider<BelowPlaylistLoader>((ref) {
  Stream<List<MediaItem>> media(String? albumId, PlayContent content) async* {
    final walk = await walkBelow(
      ref,
      albumId,
      mediaOrder: await ref.read(mediaOrderProvider.future),
      albumOrder: await ref.read(albumOrderProvider.future),
    );
    yield* _mediaOf(walk, content);
  }

  return (albumId, {required content, required shuffled}) =>
      AlbumPlaylist(media(albumId, content), shuffled: shuffled);
});

/// Runs requests with today's client only: ids of one account mean nothing to
/// the next.
Future<T> Function<T>(Future<T> Function(PhotoviewClient c) run) _onOneAccount(
  Ref ref,
) {
  final client = ref.requireClient;

  return <T>(run) => ref.guardedRead((current) {
    if (!identical(current, client)) {
      throw StateError('The account changed while loading');
    }
    return run(client);
  });
}

/// Folder by folder, ignoring case. Compared as plain text, "A 2/x" would
/// come between "A" and "A/x", as a space sorts before a slash.
int _comparePaths(String a, String b) {
  final left = a.toLowerCase().split(RegExp(r'[/\\]'));
  final right = b.toLowerCase().split(RegExp(r'[/\\]'));
  for (var i = 0; i < left.length && i < right.length; i++) {
    final order = left[i].compareTo(right[i]);
    if (order != 0) return order;
  }
  return left.length.compareTo(right.length);
}
