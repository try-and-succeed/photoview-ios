import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/capabilities.dart';
import '../l10n/app_localizations.dart';
import '../screens/scanner_screen.dart';
import '../state/capabilities.dart';
import '../state/scanner.dart';
import 'action_failure.dart';

/// Asks which scan to run on [albumId], where the server offers both;
/// otherwise starts the full one at once.
///
/// The quick one is for a year album that got a new month, or a root path
/// that got a new folder: it reads the album's own photos and takes in the
/// new folders, without going through every one that is there already.
///
/// Shared by an album's own screen and the album list, which scans the root
/// album the server leaves out of it.
Future<void> askAlbumScan(
  BuildContext context,
  WidgetRef ref,
  String albumId,
) async {
  if (!ref.read(hasCapabilityProvider(Capability.scanAlbumNewSubAlbums))) {
    return _scan(context, ref, albumId);
  }

  final l10n = AppLocalizations.of(context);
  final onlyNew = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l10n.albumScanTooltip),
      contentPadding: const EdgeInsets.symmetric(vertical: 16),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          ListTile(
            leading: const Icon(Icons.create_new_folder_outlined),
            title: Text(l10n.albumScanNew),
            subtitle: Text(l10n.albumScanNewHint),
            onTap: () => Navigator.of(context).pop(true),
          ),
          ListTile(
            leading: const Icon(Icons.account_tree_outlined),
            title: Text(l10n.albumScanAll),
            subtitle: Text(l10n.albumScanAllHint),
            onTap: () => Navigator.of(context).pop(false),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: Text(l10n.actionCancel),
        ),
      ],
    ),
  );

  if (onlyNew == null || !context.mounted) return;
  await _scan(context, ref, albumId, onlyNewSubAlbums: onlyNew);
}

/// Takes in only what is new in [albumId] — its own photos, and the folders
/// that are not albums yet — without asking first.
///
/// For the root album, where the choice of [askAlbumScan] has one answer
/// that is nearly always wanted and one that rescans the whole library. Only
/// offered where the server has [Capability.scanAlbumNewSubAlbums].
Future<void> scanNewSubAlbums(
  BuildContext context,
  WidgetRef ref,
  String albumId,
) => _scan(context, ref, albumId, onlyNewSubAlbums: true);

/// Starts a scan and points the user at the queue.
///
/// What gets queued are the album's sub-albums, so the queue will usually
/// not list the album by name — the message says so rather than leaving the
/// user to wonder whether anything happened.
Future<void> _scan(
  BuildContext context,
  WidgetRef ref,
  String albumId, {
  bool onlyNewSubAlbums = false,
}) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = AppLocalizations.of(context);

  // Captured before the await: the SnackBar outlives the screen, and its
  // action must not look a Navigator up from a context that is by then
  // deactivated.
  final navigator = Navigator.of(context);

  // At once, and until the server answers: it walks the folders before it
  // does, which takes minutes for a whole library, and a tap with nothing to
  // show for it gets tapped again.
  messenger.removeCurrentSnackBar();
  final finding = messenger.showSnackBar(
    SnackBar(
      content: Text(l10n.scannerFindingFolders),
      duration: const Duration(days: 1),
      action: SnackBarAction(
        label: l10n.actionShow,
        onPressed: () => showScanner(navigator),
      ),
    ),
  );

  // Closing a message that is gone already throws, or closes the one shown in
  // its place — and "Show" closes it, as does another scan.
  var findingShown = true;
  finding.closed.then((_) => findingShown = false);

  try {
    await ref
        .read(scannerProvider.notifier)
        .scanAlbum(albumId, onlyNewSubAlbums: onlyNewSubAlbums);

    // One message at a time: tapping twice otherwise queues two identical
    // answers, and a later failure waits behind them.
    messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            onlyNewSubAlbums ? l10n.albumScanNewStarted : l10n.albumScanStarted,
          ),
          action: SnackBarAction(
            label: l10n.actionShow,
            onPressed: () => showScanner(navigator),
          ),
        ),
      );
  } catch (error) {
    // The server is no longer walking anything for this request. Only this
    // message: another may have taken its place in the meantime.
    if (findingShown) finding.close();
    if (!context.mounted) return;

    // Never retried on its own: the server may already have accepted the
    // request, and a second one would run all the same. Accepting a
    // certificate is the user asking for exactly that, so that path — and
    // only that one — tries again.
    await showActionFailure(
      context,
      ref,
      error: error,
      message: l10n.albumScanFailed,
      retry: () =>
          _scan(context, ref, albumId, onlyNewSubAlbums: onlyNewSubAlbums),
    );
  }
}
