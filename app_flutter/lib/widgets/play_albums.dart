import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../l10n/app_localizations.dart';
import '../l10n/error_messages.dart';
import '../state/album_playlist.dart';
import 'fullscreen_gallery.dart';

/// Plays many albums and everything below them.
class PlayAlbumsButton extends ConsumerWidget {
  /// Set to play every album this search finds — all of them, not just the
  /// ones the search limit lets on screen.
  final String? query;

  /// Without a [query]: the album to start from, or null for the library.
  final String? albumId;

  const PlayAlbumsButton({super.key, required String this.query})
    : albumId = null;

  const PlayAlbumsButton.below({super.key, required this.albumId})
    : query = null;

  @override
  Widget build(BuildContext context, WidgetRef ref) => TextButton.icon(
    icon: const Icon(Icons.play_arrow),
    label: Text(AppLocalizations.of(context).playAlbums),
    onPressed: () => _play(context, ref),
  );

  Future<void> _play(BuildContext context, WidgetRef ref) async {
    // The keyboard of the search field would cover the choice.
    FocusManager.instance.primaryFocus?.unfocus();

    final l10n = AppLocalizations.of(context);
    await playCollected(
      context,
      inOrderLabel: l10n.playAlbumsByAlbum,
      nothingToPlay: l10n.playAlbumsNothing,
      start: (choice) => switch (query) {
        final query? => ref.read(albumPlaylistProvider)(
          query,
          content: choice.content,
          shuffled: choice.shuffled,
        ),
        null => ref.read(belowPlaylistProvider)(
          albumId,
          content: choice.content,
          shuffled: choice.shuffled,
        ),
      },
    );
  }
}

typedef PlayChoice = ({PlayContent content, bool shuffled});

/// Asks what to play and in which order, collects it and plays it.
///
/// [inOrderLabel] names the order that is not shuffled; [nothingToPlay] is
/// said when nothing of the chosen kind turns up.
Future<void> playCollected(
  BuildContext context, {
  required String inOrderLabel,
  required String nothingToPlay,
  required AlbumPlaylist Function(PlayChoice choice) start,
}) async {
  final choice = await showModalBottomSheet<PlayChoice>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    builder: (_) => _PlayOptions(inOrderLabel: inOrderLabel),
  );
  if (choice == null || !context.mounted) return;

  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  void say(String message) =>
      messenger.showSnackBar(SnackBar(content: Text(message)));

  final AlbumPlaylist playlist;
  try {
    playlist = start(choice);
  } catch (error) {
    say(describeError(error, l10n));
    return;
  }

  try {
    final ready = await showDialog<bool>(
      context: context,
      builder: (_) => _Collecting(playlist: playlist),
    );
    if (ready != true || !context.mounted) return;

    // Part of a shuffle or of a sorted list is not the whole of it, so there
    // a failure ends it. In the order it arrives, what is here can be played.
    final error = playlist.error;
    final wholeOnly = playlist.shuffled || playlist.sortedBy != null;
    if (error != null && (wholeOnly || playlist.media.isEmpty)) {
      say(describeError(error, l10n));
      return;
    }
    if (playlist.media.isEmpty) {
      say(nothingToPlay);
      return;
    }
    if (playlist.truncated) {
      say(l10n.searchMoreThanShown(PhotoviewClient.maxAlbumCandidates));
    }

    await showFullscreenGallery(
      context,
      media: playlist.media,
      initialIndex: 0,
      showAlbumLink: true,
      playlist: playlist,
    );
  } finally {
    playlist.dispose();
  }
}

class _PlayOptions extends StatefulWidget {
  final String inOrderLabel;

  const _PlayOptions({required this.inOrderLabel});

  @override
  State<_PlayOptions> createState() => _PlayOptionsState();
}

class _PlayOptionsState extends State<_PlayOptions> {
  var _shuffled = false;
  var _content = PlayContent.both;

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final heading = Theme.of(context).textTheme.titleSmall;

    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(l10n.playAlbumsOrder, style: heading),
            const SizedBox(height: 8),
            SegmentedButton<bool>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(value: false, label: Text(widget.inOrderLabel)),
                ButtonSegment(value: true, label: Text(l10n.playAlbumsShuffled)),
              ],
              selected: {_shuffled},
              onSelectionChanged: (picked) =>
                  setState(() => _shuffled = picked.single),
            ),
            const SizedBox(height: 16),
            Text(l10n.playAlbumsContent, style: heading),
            const SizedBox(height: 8),
            SegmentedButton<PlayContent>(
              showSelectedIcon: false,
              segments: [
                ButtonSegment(
                  value: PlayContent.photos,
                  label: Text(l10n.syncPairPhotos),
                ),
                ButtonSegment(
                  value: PlayContent.videos,
                  label: Text(l10n.syncPairVideos),
                ),
                ButtonSegment(
                  value: PlayContent.both,
                  label: Text(l10n.playAlbumsBoth),
                ),
              ],
              selected: {_content},
              onSelectionChanged: (picked) =>
                  setState(() => _content = picked.single),
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              icon: const Icon(Icons.play_arrow),
              label: Text(l10n.slideshowStart),
              onPressed: () => Navigator.of(
                context,
              ).pop((content: _content, shuffled: _shuffled)),
            ),
          ],
        ),
      ),
    );
  }
}

/// Up until [playlist] can be played; pops true then, and null when the user
/// does not want to wait.
class _Collecting extends StatefulWidget {
  final AlbumPlaylist playlist;

  const _Collecting({required this.playlist});

  @override
  State<_Collecting> createState() => _CollectingState();
}

class _CollectingState extends State<_Collecting> {
  @override
  void initState() {
    super.initState();
    unawaited(_closeWhenReady());
  }

  Future<void> _closeWhenReady() async {
    await widget.playlist.ready;
    // Not while it is already closing after a tap on Cancel: the pop would
    // take the search screen with it.
    if (mounted && (ModalRoute.of(context)?.isCurrent ?? false)) {
      Navigator.of(context).pop(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);

    return AlertDialog(
      content: Row(
        children: [
          const CircularProgressIndicator(),
          const SizedBox(width: 24),
          Expanded(
            child: ListenableBuilder(
              listenable: widget.playlist,
              builder: (_, _) =>
                  Text(l10n.playAlbumsLoading(widget.playlist.media.length)),
            ),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
      ],
    );
  }
}
