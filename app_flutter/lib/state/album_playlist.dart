import 'dart:async';
import 'dart:math';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/models.dart';
import 'auth.dart';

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

/// The media of many albums, arriving page by page.
///
/// In album order it can be played from the first page on, and [media] grows
/// while it plays. [shuffled], it is ready only once everything is here: a
/// shuffle of the first page would play the first album first.
class AlbumPlaylist extends ChangeNotifier {
  final bool shuffled;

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
    Random? random,
  }) {
    _pages = pages.listen(
      (page) {
        if (page.isEmpty) return;
        media.addAll(page);
        if (!shuffled) _markReady();
        notifyListeners();
      },
      onError: (Object error) {
        _error = error;
        _finish();
      },
      onDone: () {
        if (shuffled) media.shuffle(random);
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
    // One client throughout: ids of one account mean nothing to the next.
    final client = ref.requireClient;

    Future<T> guarded<T>(Future<T> Function(PhotoviewClient c) run) =>
        ref.guardedRead((current) {
          if (!identical(current, client)) {
            throw StateError('The account changed while loading');
          }
          return run(client);
        });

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
  final found = [...await findAlbums()]
    ..sort((a, b) => _comparePaths(a.path, b.path));

  final visited = <String>{};
  // A page can repeat an item when two share a date across its edge.
  final played = <String>{};

  // A stack rather than recursion, the next album last.
  final waiting = [for (final album in found.reversed) album.id];

  while (waiting.isNotEmpty) {
    final albumId = waiting.removeLast();
    if (!visited.add(albumId)) continue;

    var offset = 0;
    while (true) {
      final page = await fetchPage(albumId, offset);

      if (offset == 0) {
        final below = [...page.subAlbums]
          ..sort((a, b) => _comparePaths(a.title, b.title));
        waiting.addAll(below.reversed.map((album) => album.id));
      }

      // Also when nothing is left of it: a cancelled stream ends here.
      yield [
        for (final item in page.media)
          if (content.includes(item) && played.add(item.id)) item,
      ];

      if (page.media.length < playlistPageSize) break;
      offset += page.media.length;
    }
  }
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
