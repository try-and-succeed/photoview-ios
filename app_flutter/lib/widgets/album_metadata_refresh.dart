import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../l10n/app_localizations.dart';
import '../l10n/error_messages.dart';
import '../state/album_metadata.dart';
import 'action_failure.dart';

/// Explains when reading an album's date and EXIF data again is needed, and
/// does it if the user goes on.
///
/// A scan reads them only from files it has not seen before, so a date
/// changed on disk afterwards never reaches the server otherwise.
Future<void> askAlbumMetadataRefresh(
  BuildContext context,
  WidgetRef ref,
  String albumId,
) async {
  final l10n = AppLocalizations.of(context);
  final go = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(l10n.albumMetadataRefresh),
      content: Text(l10n.albumMetadataRefreshHint),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.actionCancel),
        ),
        FilledButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.albumMetadataRefreshStart),
        ),
      ],
    ),
  );

  if (go != true || !context.mounted) return;
  await _refresh(context, ref, albumId);
}

Future<void> _refresh(
  BuildContext context,
  WidgetRef ref,
  String albumId,
) async {
  final messenger = ScaffoldMessenger.of(context);
  final l10n = AppLocalizations.of(context);

  // Until the server answers, which can take minutes: a tap with nothing to
  // show for it gets tapped again.
  messenger.removeCurrentSnackBar();
  final running = messenger.showSnackBar(
    SnackBar(
      content: Text(l10n.albumMetadataRefreshRunning),
      duration: const Duration(days: 1),
    ),
  );

  // Closing a message that is gone already throws, or closes the one shown in
  // its place.
  var runningShown = true;
  running.closed.then((_) => runningShown = false);

  try {
    final result = await ref
        .read(albumMetadataProvider.notifier)
        .refresh(albumId);

    // Shown even when the album was left meanwhile: the messenger sits above
    // the navigator, and the user is waiting for this answer.
    messenger
      ..removeCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            result.failed == 0
                ? l10n.albumMetadataRefreshDone(result.refreshed)
                : l10n.albumMetadataRefreshDoneWithFailures(
                    result.refreshed,
                    result.failed,
                  ),
          ),
        ),
      );
  } catch (error) {
    if (runningShown) running.close();
    if (!context.mounted) {
      // The album was left meanwhile: said all the same, without the way out
      // that needs the screen.
      messenger.showSnackBar(
        SnackBar(
          content: Text(
            l10n.albumMetadataRefreshFailed(describeError(error, l10n)),
          ),
        ),
      );
      return;
    }

    // Never retried on its own: the server may have finished the work while
    // the answer was lost, and a second run costs the same time again.
    // Accepting a certificate is the user asking for exactly that, so that
    // path — and only that one — runs it again.
    await showActionFailure(
      context,
      ref,
      error: error,
      message: l10n.albumMetadataRefreshFailed,
      retry: () => _refresh(context, ref, albumId),
    );
  }
}
