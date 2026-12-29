import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/models.dart';
import 'album_order.dart';
import 'album_playlist.dart';
import 'auth.dart';
import 'media_order.dart';
import 'stale_response_guard.dart';

/// Where an album's media start in [PhotosBelowData.media].
typedef AlbumStart = ({AlbumRef album, int start});

/// The media of an album and everything below it, as far as loaded.
class PhotosBelowData {
  /// All of it in one list, so the gallery pages on from album to album.
  final List<MediaItem> media;

  /// The albums that hold any of [media], in the same order.
  final List<AlbumStart> albums;

  final bool hasMore;
  final bool loadingMore;

  /// What cut the loading short. The rest can still be asked for.
  final Object? error;

  const PhotosBelowData({
    this.media = const [],
    this.albums = const [],
    this.hasMore = true,
    this.loadingMore = false,
    this.error,
  });
}

/// Loads an album and what is below it, or the whole library for null, one
/// album page at a time.
class PhotosBelowNotifier
    extends AutoDisposeFamilyAsyncNotifier<PhotosBelowData, String?>
    with StaleResponseGuard {
  late AlbumWalk _walk;

  @override
  Future<PhotosBelowData> build(String? albumId) async {
    beginGeneration(ref);
    final generation = this.generation;

    // Everything watched before the first await, as in the album itself.
    final mediaOrder = ref.watch(mediaOrderProvider.future);
    final albumOrder = ref.watch(albumOrderProvider.future);

    final walk = await ref.guarded(
      (_) async => walkBelow(
        ref,
        albumId,
        mediaOrder: await mediaOrder,
        albumOrder: await albumOrder,
      ),
    );
    if (!movedOn(generation)) _walk = walk;
    return _next(const PhotosBelowData(), walk, generation);
  }

  /// [current] with the next page that holds anything. Albums that only hold
  /// other albums are passed over, as they add nothing to look at.
  Future<PhotosBelowData> _next(
    PhotosBelowData current,
    AlbumWalk walk,
    int generation,
  ) async {
    while (!movedOn(generation)) {
      final page = await walk.next();
      if (page == null) break;
      if (page.media.isEmpty) continue;

      return PhotosBelowData(
        media: [...current.media, ...page.media],
        albums: [
          ...current.albums,
          if (current.albums.lastOrNull?.album.id != page.album.id)
            (album: page.album, start: current.media.length),
        ],
        hasMore: !walk.isDone,
      );
    }
    return PhotosBelowData(
      media: current.media,
      albums: current.albums,
      hasMore: false,
    );
  }

  /// Loads on, also after a failure: the walk stands where it failed.
  Future<void> loadMore() async {
    if (state.isLoading) return;
    final current = state.valueOrNull;
    if (current == null || !current.hasMore || current.loadingMore) return;

    final generation = this.generation;
    state = AsyncData(
      PhotosBelowData(
        media: current.media,
        albums: current.albums,
        loadingMore: true,
      ),
    );

    PhotosBelowData next;
    try {
      next = await _next(current, _walk, generation);
    } catch (error) {
      // What is there stays: it may be a long way down.
      next = PhotosBelowData(
        media: current.media,
        albums: current.albums,
        error: error,
      );
    }
    if (movedOn(generation)) return;
    state = AsyncData(next);
  }
}

final photosBelowProvider = AsyncNotifierProvider.autoDispose
    .family<PhotosBelowNotifier, PhotosBelowData, String?>(
      PhotosBelowNotifier.new,
    );
