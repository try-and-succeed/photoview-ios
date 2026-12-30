import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/capabilities.dart';
import '../l10n/app_localizations.dart';
import '../state/album_order.dart';
import '../state/capabilities.dart';
import '../state/library.dart';
import '../widgets/scrollable_view.dart';
import '../widgets/album_grid.dart';
import '../widgets/album_scan.dart';
import '../widgets/async_states.dart';
import '../widgets/media_grid.dart';
import 'album_tree_screen.dart';
import 'all_photos_screen.dart';
import 'search_screen.dart';

class AlbumsScreen extends ConsumerWidget {
  const AlbumsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final albums = ref.watch(myAlbumsProvider);
    // The default while the stored choice is read, which is quick: waiting
    // for it would hold up the list for a preference.
    final order =
        ref.watch(albumOrderProvider).valueOrNull ?? AlbumOrder.titleAscending;

    // Gated on the query alone, not on the `showAlbumTree` preference. That
    // preference is a separate capability, so asking for it in the same
    // document as the search limit would make one missing field break the
    // other's read — and it means "show the tree sidebar" in the web client,
    // which is not obviously a statement about a phone.
    final showTree = ref.watch(hasCapabilityProvider(Capability.albumTree));

    // The root album this list leaves out, if there is one — the only way to
    // take in a folder made at the top of the root path. Absent while it is
    // being found and when finding it failed: the list works without it, and
    // pulling it down asks again. Without the previous answer, which a reload
    // keeps: after switching servers that is the other server's album, and
    // its id would scan whatever album has it here.
    final canScan = ref.watch(hasCapabilityProvider(Capability.scanner));
    final hiddenRoot = canScan
        ? ref.watch(hiddenRootAlbumProvider).unwrapPrevious().valueOrNull
        : null;
    final canScanNew = ref.watch(
      hasCapabilityProvider(Capability.scanAlbumNewSubAlbums),
    );

    return Scaffold(
      body: RefreshIndicator(
        // Awaited, or the spinner leaves before the answer arrives and the
        // gesture looks like it did nothing.
        onRefresh: () => ref.refresh(myAlbumsProvider.future),
        child: ScrollableView(
          // See the note in timeline_screen.dart: a short list would otherwise
          // refuse the pull-to-refresh gesture.
          physics: const AlwaysScrollableScrollPhysics(),
          slivers: [
            SliverAppBar(
              title: Text(AppLocalizations.of(context).albumsTitle),
              floating: true,
              snap: true,
              actions: [
                // The albums follow the same choice as the photos, so the top
                // level, which holds nothing else, needs the switch too.
                const MediaLayoutButton(),
                // Absent unless the server can answer for a whole level at
                // once. Walking album by album still works either way, so an
                // older server loses the shortcut, not the navigation.
                if (showTree)
                  IconButton(
                    icon: const Icon(Icons.account_tree_outlined),
                    tooltip: AppLocalizations.of(context).albumsTreeTooltip,
                    onPressed: () => showAlbumTree(context),
                  ),
                // The usual reason to scan the root: a folder was made at the
                // top. One tap, beside the button with the choice, because
                // that choice's other answer rescans the whole library.
                if (hiddenRoot != null && canScanNew)
                  IconButton(
                    icon: const Icon(Icons.create_new_folder_outlined),
                    tooltip: AppLocalizations.of(
                      context,
                    ).albumsScanRootNewTooltip,
                    onPressed: () =>
                        scanNewSubAlbums(context, ref, hiddenRoot.id),
                  ),
                if (hiddenRoot != null)
                  IconButton(
                    icon: const Icon(Icons.radar),
                    tooltip: AppLocalizations.of(context).albumsScanRootTooltip,
                    onPressed: () => askAlbumScan(context, ref, hiddenRoot.id),
                  ),
                IconButton(
                  icon: const Icon(Icons.search),
                  tooltip: MaterialLocalizations.of(context).searchFieldLabel,
                  onPressed: () => showPhotoviewSearch(context),
                ),
              ],
            ),
            ...albums.when(
              loading: () => [
                const SliverFillRemaining(
                  hasScrollBody: false,
                  child: Center(child: CircularProgressIndicator()),
                ),
              ],
              error: (error, _) => [
                SliverFillRemaining(
                  hasScrollBody: false,
                  child: ErrorMessage.forError(
                    error,
                    onRetry: () => ref.invalidate(myAlbumsProvider),
                  ),
                ),
              ],
              data: (data) => [
                if (data.isEmpty)
                  SliverFillRemaining(
                    hasScrollBody: false,
                    child: EmptyMessage(
                      message: AppLocalizations.of(context).albumsEmpty,
                      icon: Icons.photo_album_outlined,
                    ),
                  )
                else ...[
                  const SliverToBoxAdapter(child: BelowActions()),
                  SliverPadding(
                    padding: const EdgeInsets.all(16),
                    sliver: AlbumSliverGrid(albums: orderedAlbums(data, order)),
                  ),
                ],
              ],
            ),
          ],
        ),
      ),
    );
  }
}
