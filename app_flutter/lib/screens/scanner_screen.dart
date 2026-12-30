import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/models.dart';
import '../l10n/app_localizations.dart';
import '../l10n/error_messages.dart';
import '../state/scanner.dart';
import '../util/line_height.dart';
import '../widgets/async_states.dart';
import '../widgets/scrollable_view.dart';

/// Opens the scanner on [navigator].
///
/// Takes the navigator rather than a context because one caller is a SnackBar
/// action: by the time it is tapped, the screen that showed it may be gone,
/// and looking a Navigator up from its deactivated context would fail.
void showScanner(NavigatorState navigator) {
  navigator.push(
    MaterialPageRoute<void>(builder: (_) => const ScannerScreen()),
  );
}

/// What the scanner is working on, and a way to stop it.
class ScannerScreen extends ConsumerWidget {
  const ScannerScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final scanner = ref.watch(scannerProvider);
    final notifier = ref.read(scannerProvider.notifier);
    final l10n = AppLocalizations.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(l10n.scannerTitle),
        actions: [
          if (scanner.jobs.isNotEmpty)
            TextButton(
              onPressed: () => _cancelAll(context, ref),
              child: Text(l10n.scannerStopAll),
            ),
        ],
        // Above the list rather than in it, so it stays in view while the
        // queue is scrolled: during a scan of the whole library, how much is
        // left is the thing worth knowing, and the list is thousands long.
        bottom: scanner.jobs.isEmpty
            ? null
            : PreferredSize(
                // Taller with a large system font; the app bar would take the
                // difference from the title otherwise.
                preferredSize: Size.fromHeight(
                  max(
                    32,
                    lineHeight(
                          context,
                          Theme.of(context).textTheme.bodyMedium,
                        ) +
                        _QueueSummary.bottomGap,
                  ),
                ),
                child: _QueueSummary(
                  running: scanner.runningCount,
                  queued: scanner.queuedCount,
                ),
              ),
      ),
      body: RefreshIndicator(
        onRefresh: notifier.refresh,
        child: _body(context, scanner, notifier),
      ),
    );
  }

  Widget _body(
    BuildContext context,
    ScannerState scanner,
    ScannerNotifier notifier,
  ) {
    final l10n = AppLocalizations.of(context);
    final finding = scanner.findingFolders > 0;

    // Before the idle message and the first read alike: until the server has
    // walked the folders the queue stays empty, and "idle" right after the
    // user started a scan would say the tap did nothing.
    if (finding && scanner.jobs.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: const [SizedBox(height: 120), _FindingFolders(large: true)],
      );
    }

    if (scanner.isLoading && scanner.jobs.isEmpty) {
      return const Center(child: CircularProgressIndicator());
    }

    final error = scanner.error;
    if (error != null && scanner.jobs.isEmpty) {
      return ListView(
        children: [
          const SizedBox(height: 80),
          ErrorMessage.forError(error, onRetry: notifier.refresh),
        ],
      );
    }

    if (scanner.jobs.isEmpty) {
      return ListView(
        physics: const AlwaysScrollableScrollPhysics(),
        children: [
          const SizedBox(height: 120),
          EmptyMessage(message: l10n.scannerIdle, icon: Icons.radar),
        ],
      );
    }

    // A failed refresh keeps the jobs it had, so the list alone would go on
    // showing a snapshot that may be minutes old with nothing to say so. A
    // scan started while others run is still being walked, and its albums
    // are not in the list yet.
    final banners = [
      if (error != null)
        _StaleBanner(
          message: describeError(error, l10n),
          onRetry: notifier.refresh,
        ),
      if (finding) const _FindingFolders(),
    ];

    // With a draggable scrollbar, like the library's own lists: a scan of the
    // whole library queues thousands of albums, and swiping through them to
    // see how far it has got is no way to find out.
    return ScrollableView(
      physics: const AlwaysScrollableScrollPhysics(),
      slivers: [
        SliverList.builder(
          itemCount: scanner.jobs.length + banners.length + 1,
          itemBuilder: (context, index) => index < banners.length
              ? banners[index]
              : _row(
                  context,
                  index - banners.length,
                  scanner: scanner,
                  notifier: notifier,
                ),
        ),
      ],
    );
  }

  Widget _row(
    BuildContext context,
    int jobIndex, {
    required ScannerState scanner,
    required ScannerNotifier notifier,
  }) {
    final l10n = AppLocalizations.of(context);

    if (jobIndex == scanner.jobs.length) {
      return _ScannerNote(unlisted: scanner.unlistedCount);
    }

    final job = scanner.jobs[jobIndex];
    final stopping = scanner.stopping.contains(job.albumId);

    return ListTile(
      leading: _statusIcon(context, job.status, stopping),
      title: Text(
        job.albumTitle.isEmpty ? l10n.untitledAlbum : job.albumTitle,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
      ),
      subtitle: Text(_statusLabel(l10n, job.status, stopping)),
      trailing: stopping
          ? null
          : IconButton(
              icon: const Icon(Icons.stop_circle_outlined),
              tooltip: l10n.scannerStopAlbum,
              onPressed: () => notifier.cancel(job.albumId),
            ),
    );
  }

  static Widget _statusIcon(
    BuildContext context,
    ScannerJobStatus status,
    bool stopping,
  ) {
    final color = Theme.of(context).colorScheme.onSurfaceVariant;

    if (stopping) return Icon(Icons.hourglass_bottom, color: color);

    return switch (status) {
      ScannerJobStatus.running => const SizedBox(
        width: 24,
        height: 24,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      // An unrecognised status still means the scanner is busy with it.
      ScannerJobStatus.queued ||
      ScannerJobStatus.unknown => Icon(Icons.schedule, color: color),
    };
  }

  static String _statusLabel(
    AppLocalizations l10n,
    ScannerJobStatus status,
    bool stopping,
  ) {
    if (stopping) return l10n.scannerStopping;

    return switch (status) {
      ScannerJobStatus.running => l10n.scannerRunning,
      ScannerJobStatus.queued => l10n.scannerQueued,
      ScannerJobStatus.unknown => l10n.scannerBusy,
    };
  }

  Future<void> _cancelAll(BuildContext context, WidgetRef ref) async {
    final messenger = ScaffoldMessenger.of(context);
    final l10n = AppLocalizations.of(context);

    try {
      final cancelled = await ref.read(scannerProvider.notifier).cancelAll();
      messenger.showSnackBar(
        SnackBar(content: Text(l10n.scannerStoppedJobs(cancelled))),
      );
    } catch (error) {
      messenger.showSnackBar(
        SnackBar(content: Text(describeError(error, l10n))),
      );
    }
  }
}

/// Says that what is below it may be out of date, and offers to try again.
class _StaleBanner extends StatelessWidget {
  final String message;
  final Future<void> Function() onRetry;

  const _StaleBanner({required this.message, required this.onRetry});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);

    return Container(
      margin: const EdgeInsets.fromLTRB(16, 12, 16, 4),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.errorContainer,
        borderRadius: BorderRadius.circular(12),
      ),
      child: Row(
        children: [
          Expanded(
            child: Text(
              l10n.scannerRefreshFailed(message),
              style: theme.textTheme.bodySmall?.copyWith(
                color: theme.colorScheme.onErrorContainer,
              ),
            ),
          ),
          TextButton(onPressed: onRetry, child: Text(l10n.actionRetry)),
        ],
      ),
    );
  }
}

/// Says the server is still walking the folders of a scan this app started.
///
/// [large] for the empty screen, where it stands in for the idle message;
/// otherwise a row above the queue.
class _FindingFolders extends StatelessWidget {
  final bool large;

  const _FindingFolders({this.large = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final message = AppLocalizations.of(context).scannerFindingFolders;

    if (large) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 32),
        child: Column(
          children: [
            const CircularProgressIndicator(),
            const SizedBox(height: 24),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyLarge,
            ),
          ],
        ),
      );
    }

    return ListTile(
      leading: const SizedBox(
        width: 24,
        height: 24,
        child: CircularProgressIndicator(strokeWidth: 2),
      ),
      title: Text(message),
    );
  }
}

/// How many jobs are left, and how many of them run and wait.
///
/// The server's own counts where it has them, which take in the waiting jobs
/// it does not list; otherwise counted from the list — see [ScannerQueue].
class _QueueSummary extends StatelessWidget {
  final int running;
  final int queued;

  static const bottomGap = 8.0;

  const _QueueSummary({required this.running, required this.queued});

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 0, 16, bottomGap),
      child: Align(
        alignment: AlignmentDirectional.centerStart,
        child: Text(
          AppLocalizations.of(
            context,
          ).scannerJobsLeft(running + queued, running, queued),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
          style: Theme.of(context).textTheme.bodyMedium,
        ),
      ),
    );
  }
}

/// Explains the one thing about this screen that is not self-evident, after
/// saying how many waiting jobs the list leaves out, if any.
///
/// A newer server lists only the first waiting jobs of a long queue; without
/// this line the list would seem to end where the scan does not.
class _ScannerNote extends StatelessWidget {
  final int unlisted;

  const _ScannerNote({this.unlisted = 0});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 24, 16, 32),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          if (unlisted > 0) ...[
            Text(
              l10n.scannerMoreQueued(unlisted),
              style: theme.textTheme.bodyMedium,
            ),
            const SizedBox(height: 16),
          ],
          Text(
            l10n.scannerNote,
            style: theme.textTheme.bodySmall?.copyWith(
              color: theme.colorScheme.onSurfaceVariant,
            ),
          ),
        ],
      ),
    );
  }
}
