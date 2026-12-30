import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/models.dart';
import '../l10n/app_localizations.dart';
import '../state/library.dart';
import '../state/media_layout.dart';
import '../state/photos_below.dart';
import '../widgets/async_states.dart';
import '../widgets/load_more.dart';
import '../widgets/media_grid.dart';
import '../widgets/play_albums.dart';
import '../widgets/scrollable_view.dart';

/// The line above the albums of a screen: see or play everything from here
/// down. [albumId] is null for the whole library.
class BelowActions extends StatelessWidget {
  final String? albumId;

  /// Set to go through every album this search finds instead.
  final String? query;

  final String? title;

  /// Whether to offer [AllPhotosScreen]. Without sub-albums it would only
  /// repeat the album.
  final bool showAllPhotos;

  final EdgeInsets padding;

  const BelowActions({
    super.key,
    this.albumId,
    this.title,
    this.showAllPhotos = true,
  }) : query = null,
       padding = const EdgeInsets.fromLTRB(8, 8, 8, 0);

  /// For the heading of the albums a search found, which has its own padding.
  const BelowActions.search({super.key, required String this.query})
    : albumId = null,
      title = query,
      showAllPhotos = true,
      padding = EdgeInsets.zero;

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: Wrap(
      alignment: WrapAlignment.end,
      children: [
        if (showAllPhotos)
          TextButton.icon(
            icon: const Icon(Icons.photo_library_outlined),
            label: Text(AppLocalizations.of(context).allPhotos),
            onPressed: () {
              // Or the keyboard of the search field is back on the way back.
              FocusManager.instance.primaryFocus?.unfocus();
              Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => AllPhotosScreen(
                    albumId: albumId,
                    query: query,
                    title: title,
                  ),
                ),
              );
            },
          ),
        if (query case final query?)
          PlayAlbumsButton(query: query)
        else
          PlayAlbumsButton.below(albumId: albumId),
      ],
    ),
  );
}

/// Every photo and video of an album, or of the albums a search finds, and of
/// all albums below, album by album, loaded while scrolling.
class AllPhotosScreen extends ConsumerWidget {
  /// Null for the whole library, unless there is a [query].
  final String? albumId;
  final String? query;
  final String? title;

  const AllPhotosScreen({super.key, this.albumId, this.query, this.title});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final provider = photosBelowProvider((albumId: albumId, query: query));
    final photos = ref.watch(provider);
    final loaded = photos.valueOrNull;
    final list = ref.watch(mediaLayoutProvider).valueOrNull == MediaLayout.list;

    void reload() {
      // The top level starts from the album list, which may be what failed or
      // what has changed.
      if (albumId == null && query == null) ref.invalidate(myAlbumsProvider);
      ref.invalidate(provider);
    }

    return Scaffold(
      appBar: AppBar(
        title: Text(
          title == null ? l10n.allPhotos : '${l10n.allPhotos} · $title',
        ),
        actions: const [MediaLayoutButton()],
      ),
      body: RefreshIndicator(
        onRefresh: () {
          reload();
          return ref.read(provider.future);
        },
        child: LoadMoreOnScroll(
          // Not after a failure: being near the end would ask again at once,
          // and again. The retry below does.
          hasMore: loaded != null && loaded.hasMore && loaded.error == null,
          onLoadMore: () => ref.read(provider.notifier).loadMore(),
          child: LayoutBuilder(
            builder: (context, constraints) => ScrollableView(
              // See the note in timeline_screen.dart: a short list would
              // otherwise refuse the pull-to-refresh gesture.
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: photos.when(
                loading: () => [
                  const SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(child: CircularProgressIndicator()),
                  ),
                ],
                error: (error, _) => [
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: ErrorMessage.forError(error, onRetry: reload),
                  ),
                ],
                data: (data) => [
                  if (data.truncated)
                    SliverToBoxAdapter(
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                        child: Text(
                          l10n.searchMoreThanShown(
                            PhotoviewClient.maxAlbumCandidates,
                          ),
                        ),
                      ),
                    ),
                  if (data.media.isEmpty && !data.hasMore)
                    SliverFillRemaining(
                      hasScrollBody: false,
                      child: EmptyMessage(message: l10n.playAlbumsNothing),
                    )
                  else
                    _PhotoRows(
                      data: data,
                      width: constraints.maxWidth,
                      list: list,
                    ),
                  if (data.error case final error?)
                    SliverToBoxAdapter(
                      child: ErrorMessage.forError(
                        error,
                        onRetry: () => ref.read(provider.notifier).loadMore(),
                      ),
                    )
                  else if (data.hasMore)
                    SliverToBoxAdapter(
                      child: LoadMoreIndicator(
                        onLoadMore: () => ref.read(provider.notifier).loadMore(),
                      ),
                    ),
                  const SliverToBoxAdapter(child: SizedBox(height: 24)),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// One line on screen: an album's name, or [count] media from [start] on.
typedef _Row = ({AlbumRef? album, int start, int count});

/// All albums as one lazy list of lines. A heading and a grid sliver per
/// album would be laid out on every frame, however far off screen, and a
/// library can have thousands of albums.
class _PhotoRows extends StatelessWidget {
  static const _gap = 4.0;
  static const _maxTile = 140.0;

  final PhotosBelowData data;
  final double width;
  final bool list;

  const _PhotoRows({
    required this.data,
    required this.width,
    required this.list,
  });

  @override
  Widget build(BuildContext context) {
    final media = data.media;
    // As many tiles to a row as in [MediaSliverGrid].
    final inner = width - 2 * _gap;
    final columns = list
        ? 1
        : (inner / (_maxTile + _gap)).ceil().clamp(1, 1000);
    final tile = (inner - (columns - 1) * _gap) / columns;

    final rows = <_Row>[];
    for (var i = 0; i < data.albums.length; i++) {
      final (:album, :start) = data.albums[i];
      final end = i + 1 < data.albums.length
          ? data.albums[i + 1].start
          : media.length;
      rows.add((album: album, start: start, count: 0));
      for (var at = start; at < end; at += columns) {
        final left = end - at;
        rows.add((
          album: null,
          start: at,
          count: left < columns ? left : columns,
        ));
      }
    }

    final style = Theme.of(context).textTheme.titleMedium!;
    final headerHeight =
        28 +
        MediaQuery.textScalerOf(context).scale(style.fontSize!) *
            (style.height ?? 1.5);

    Widget header(AlbumRef album) => Container(
      height: headerHeight,
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 8),
      alignment: AlignmentDirectional.centerStart,
      child: Text(
        album.title.isEmpty
            ? AppLocalizations.of(context).untitledAlbum
            : album.title,
        style: style,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
    );

    if (list) {
      return SliverList.builder(
        itemCount: rows.length,
        itemBuilder: (context, index) => switch (rows[index].album) {
          final album? => header(album),
          null => MediaListRow(
            media: media,
            index: rows[index].start,
            albumLinkInGallery: true,
          ),
        },
      );
    }

    // With known heights, dragging the scrollbar far does not have to build
    // everything in between.
    return SliverVariedExtentList.builder(
      itemCount: rows.length,
      itemExtentBuilder: (index, _) => index >= rows.length
          ? null
          : rows[index].album != null
          ? headerHeight
          : tile + _gap,
      itemBuilder: (context, index) {
        final row = rows[index];
        if (row.album case final album?) return header(album);
        return Padding(
          padding: const EdgeInsets.fromLTRB(_gap, 0, _gap, _gap),
          child: Row(
            spacing: _gap,
            children: [
              for (var i = 0; i < row.count; i++)
                SizedBox.square(
                  dimension: tile,
                  child: MediaThumbnail(
                    media: media,
                    index: row.start + i,
                    albumLinkInGallery: true,
                  ),
                ),
            ],
          ),
        );
      },
    );
  }
}
