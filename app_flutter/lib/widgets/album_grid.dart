import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/models.dart';
import '../l10n/app_localizations.dart';
import '../screens/album_screen.dart';
import '../state/media_layout.dart';
import 'protected_image.dart';

const _gridDelegate = SliverGridDelegateWithMaxCrossAxisExtent(
  maxCrossAxisExtent: 180,
  crossAxisSpacing: 16,
  mainAxisSpacing: 16,
  childAspectRatio: 0.85,
);

/// The albums of a screen, as tiles or as a list of titles — whichever the
/// user chose with the same button that switches the photos.
///
/// One choice for both: an album with sub-albums above its photos would
/// otherwise show tiles on top and a list below, and the upper levels of a
/// library, which hold nothing but albums, would not change at all.
class AlbumSliverGrid extends ConsumerWidget {
  final List<AlbumItem> albums;

  const AlbumSliverGrid({super.key, required this.albums});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // Tiles until the stored choice is read, as for the photos.
    final layout = ref.watch(mediaLayoutProvider).valueOrNull;

    if (layout == MediaLayout.list) {
      return SliverList.builder(
        itemCount: albums.length,
        itemBuilder: (context, index) => AlbumListRow(album: albums[index]),
      );
    }

    return SliverGrid.builder(
      gridDelegate: _gridDelegate,
      itemCount: albums.length,
      itemBuilder: (context, index) => AlbumTile(album: albums[index]),
    );
  }
}

class AlbumGrid extends StatelessWidget {
  final List<AlbumItem> albums;

  const AlbumGrid({super.key, required this.albums});

  @override
  Widget build(BuildContext context) {
    return GridView.builder(
      padding: EdgeInsets.zero,
      shrinkWrap: true,
      physics: const NeverScrollableScrollPhysics(),
      gridDelegate: _gridDelegate,
      itemCount: albums.length,
      itemBuilder: (context, index) => AlbumTile(album: albums[index]),
    );
  }
}

void _openAlbum(BuildContext context, AlbumItem album) {
  Navigator.of(context).push(
    MaterialPageRoute<void>(
      builder: (_) => AlbumScreen(albumId: album.id, title: album.title),
    ),
  );
}

class AlbumTile extends StatelessWidget {
  final AlbumItem album;

  const AlbumTile({super.key, required this.album});

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: () => _openAlbum(context, album),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: ProtectedImage(
                url: album.thumbnailUrl,
                blurhash: album.blurhash,
              ),
            ),
          ),
          const SizedBox(height: 6),
          Text(
            album.title,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            textAlign: TextAlign.center,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
        ],
      ),
    );
  }
}

/// One album as a row: a small cover and the whole title beside it.
///
/// Laid out like a photo's row, so albums and photos line up in one album,
/// with an arrow that says this row leads somewhere rather than opening a
/// picture.
class AlbumListRow extends StatelessWidget {
  final AlbumItem album;

  const AlbumListRow({super.key, required this.album});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return InkWell(
      onTap: () => _openAlbum(context, album),
      child: Padding(
        // The grid's sixteen-point frame around the list is the parent's;
        // the row only adds what the photo rows add.
        padding: const EdgeInsets.symmetric(vertical: 4),
        child: Row(
          children: [
            SizedBox.square(
              dimension: 56,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(4),
                child: ProtectedImage(
                  url: album.thumbnailUrl,
                  blurhash: album.blurhash,
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Text(
                album.title.isEmpty
                    ? AppLocalizations.of(context).untitledAlbum
                    : album.title,
                style: theme.textTheme.bodyMedium,
              ),
            ),
            Icon(Icons.chevron_right, color: theme.colorScheme.onSurfaceVariant),
          ],
        ),
      ),
    );
  }
}
