import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/client.dart';
import '../api/media_files.dart';
import '../l10n/app_localizations.dart';
import '../l10n/error_messages.dart';
import '../state/auth.dart';
import '../state/sync_pairs.dart';
import '../sync/sync_folders.dart';
import '../sync/sync_pair.dart';
import '../sync/sync_runner.dart';
import '../util/formatting.dart';
import '../widgets/async_states.dart';
import '../widgets/download_button.dart' show mediaFileFetcherProvider;

enum _Phase { readingServer, readingFolder, ready, running, done }

/// Copies the files of one pair onto the phone.
///
/// First reads what the server has and what the folder holds, and says what
/// a run would do — what to copy and, where the pair deletes, every file it
/// would delete. Nothing changes before "Start". The run keeps the screen on
/// and can be stopped; files already there are skipped, so starting again
/// carries on where it stopped.
class SyncRunScreen extends ConsumerStatefulWidget {
  final SyncPair pair;

  const SyncRunScreen({super.key, required this.pair});

  @override
  ConsumerState<SyncRunScreen> createState() => _SyncRunScreenState();
}

class _SyncRunScreenState extends ConsumerState<SyncRunScreen> {
  late SyncPair _pair = widget.pair;
  _Phase _phase = _Phase.readingServer;
  Object? _error;
  int _albums = 0;
  int _found = 0;
  LocalTree? _local;
  SyncPlan? _plan;
  SyncProgress? _progress;
  SyncOutcome? _outcome;
  DownloadCancellation _cancellation = DownloadCancellation();

  /// Shared by the list and its scrollbar, which needs it to know what it
  /// scrolls.
  final _scroll = ScrollController();
  late final Future<void> Function(bool) _screenAwake = ref.read(
    screenAwakeProvider,
  );

  /// When the progress on screen was last redrawn: a fast network reports
  /// far more often than is worth a rebuild.
  final _sinceRefresh = Stopwatch()..start();

  @override
  void initState() {
    super.initState();
    _prepare();
  }

  @override
  void dispose() {
    _cancellation.cancel();
    _scroll.dispose();
    _screenAwake(false).catchError((_) {});
    super.dispose();
  }

  void _awake(bool on) => _screenAwake(on).catchError((_) {});

  Future<void> _prepare() async {
    final client = ref.read(clientProvider);
    final folders = ref.read(syncFoldersProvider);
    _cancellation = DownloadCancellation();
    setState(() {
      _phase = _Phase.readingServer;
      _error = null;
      _albums = 0;
      _found = 0;
    });
    _awake(true);
    try {
      if (client == null) throw const UnauthorizedException();
      if (!await folders.hasAccess(_pair.folderUri)) {
        throw const FolderAccessLost();
      }
      final remote = await collectRemoteFiles(
        client,
        _pair,
        isCancelled: () => !mounted,
        onProgress: (albums, files) {
          if (!mounted || _sinceRefresh.elapsedMilliseconds < 150) return;
          _sinceRefresh.reset();
          setState(() {
            _albums = albums;
            _found = files;
          });
        },
      );
      if (!mounted) return;
      setState(() => _phase = _Phase.readingFolder);
      final local = await folders.list(_pair.folderUri);
      if (!mounted) return;
      setState(() {
        _local = local;
        _plan = planSync(pair: _pair, remote: remote, local: local.entries);
        _phase = _Phase.ready;
      });
    } catch (error) {
      if (!mounted) return;
      await _reportExpiredSignIn(error);
      if (!mounted) return;
      setState(() => _error = error);
    } finally {
      _awake(false);
    }
  }

  Future<void> _reportExpiredSignIn(Object error) async {
    if (error is! UnauthorizedException) return;
    final session = ref.read(sessionProvider);
    if (session != null) {
      await ref.read(authProvider.notifier).sessionExpired(session);
    }
  }

  Future<void> _start() async {
    final plan = _plan;
    final local = _local;
    final session = ref.read(sessionProvider);
    if (plan == null || local == null || session == null) return;

    final fetcher = ref.read(mediaFileFetcherProvider);
    final folders = ref.read(syncFoldersProvider);
    final pairs = ref.read(syncPairsProvider.notifier);
    setState(() {
      _phase = _Phase.running;
      _progress = null;
    });
    _awake(true);
    final outcome = await runSync(
      plan: plan,
      pair: _pair,
      local: local,
      session: session,
      fetcher: fetcher,
      folders: folders,
      cancellation: _cancellation,
      onProgress: (progress) {
        _progress = progress;
        if (!mounted || _sinceRefresh.elapsedMilliseconds < 150) return;
        _sinceRefresh.reset();
        setState(() {});
      },
    );
    _awake(false);

    final stoppedBy = outcome.stoppedBy;
    if (stoppedBy != null) await _reportExpiredSignIn(stoppedBy);
    if (stoppedBy == null) {
      _pair = _pair.copyWith(lastRun: DateTime.now());
      try {
        await pairs.save(_pair);
      } catch (_) {
        // Only the date of the last run is lost; the files are copied.
      }
    }
    if (!mounted) return;
    setState(() {
      _outcome = outcome;
      _phase = _Phase.done;
    });
  }

  /// Lets the user pick the folder again when it can no longer be reached,
  /// and starts over with it.
  Future<void> _pickFolderAgain() async {
    final l10n = AppLocalizations.of(context);
    try {
      final folder = await ref.read(syncFoldersProvider).pick();
      if (folder == null || !mounted) return;
      _pair = _pair.copyWith(folderUri: folder.uri, folderLabel: folder.label);
      await ref.read(syncPairsProvider.notifier).save(_pair);
      if (mounted) await _prepare();
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(describeError(error, l10n))),
      );
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final running = _phase == _Phase.running;

    return PopScope(
      // Back stops a run rather than leaving it going with nothing on screen
      // to stop it; a second Back leaves once it has stopped.
      canPop: !running,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(_cancellation.cancel);
      },
      child: Scaffold(
        appBar: AppBar(title: Text(_pair.albumTitle)),
        body: _body(context, l10n),
      ),
    );
  }

  Widget _body(BuildContext context, AppLocalizations l10n) {
    final error = _error;
    if (error != null) {
      if (error is FolderAccessLost) {
        return Center(
          child: Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const Icon(Icons.folder_off_outlined, size: 48),
                const SizedBox(height: 16),
                Text(l10n.syncFolderLost, textAlign: TextAlign.center),
                const SizedBox(height: 16),
                FilledButton.tonal(
                  onPressed: _pickFolderAgain,
                  child: Text(l10n.syncChooseFolderAgain),
                ),
              ],
            ),
          ),
        );
      }
      return ErrorMessage.forError(error, onRetry: _prepare);
    }

    final theme = Theme.of(context);
    final children = <Widget>[
      Text('→ ${_pair.folderLabel}', style: theme.textTheme.titleSmall),
      const SizedBox(height: 16),
    ];

    switch (_phase) {
      case _Phase.readingServer:
        children.addAll([
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(l10n.syncReadingServer(_albums, _found)),
        ]);
      case _Phase.readingFolder:
        children.addAll([
          const LinearProgressIndicator(),
          const SizedBox(height: 8),
          Text(l10n.syncReadingFolder),
        ]);
      case _Phase.ready:
        children.addAll(_planView(context, l10n, _plan!));
      case _Phase.running:
        children.addAll(_progressView(l10n));
      case _Phase.done:
        children.addAll(_outcomeView(context, l10n, _outcome!));
    }

    // A scrollbar kept on screen and draggable: the list of files to delete,
    // or of those that failed, can run to thousands.
    return Scrollbar(
      controller: _scroll,
      interactive: true,
      thumbVisibility: true,
      child: ListView(
        controller: _scroll,
        padding: const EdgeInsets.all(16),
        children: children,
      ),
    );
  }

  List<Widget> _planView(
    BuildContext context,
    AppLocalizations l10n,
    SyncPlan plan,
  ) {
    final theme = Theme.of(context);
    if (plan.copies.isEmpty && plan.deletions.isEmpty) {
      return [
        Text(l10n.syncPlanUnchanged(plan.unchanged)),
        const SizedBox(height: 16),
        Text(l10n.syncPlanNothing, style: theme.textTheme.titleMedium),
        if (plan.leftovers.isNotEmpty) ...[
          const SizedBox(height: 16),
          Align(
            alignment: AlignmentDirectional.centerEnd,
            child: FilledButton(onPressed: _start, child: Text(l10n.syncStart)),
          ),
        ],
      ];
    }
    return [
      Text(l10n.syncPlanCopy(plan.copies.length, formatBytes(plan.bytesToCopy))),
      const SizedBox(height: 4),
      Text(l10n.syncPlanUnchanged(plan.unchanged)),
      if (plan.deletions.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text(
          l10n.syncPlanDelete(plan.deletions.length),
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
        const SizedBox(height: 4),
        for (final deletion in plan.deletions)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(deletion.path, style: theme.textTheme.bodySmall),
          ),
      ],
      const SizedBox(height: 24),
      Align(
        alignment: AlignmentDirectional.centerEnd,
        child: FilledButton.icon(
          icon: const Icon(Icons.sync),
          onPressed: _start,
          label: Text(l10n.syncStart),
        ),
      ),
    ];
  }

  List<Widget> _progressView(AppLocalizations l10n) {
    final progress = _progress;
    final bytesTotal = progress?.bytesTotal ?? 0;
    return [
      LinearProgressIndicator(value: progress?.fraction),
      const SizedBox(height: 8),
      if (progress != null)
        Text(
          l10n.syncProgressFiles(
            progress.filesDone,
            progress.filesTotal,
            formatBytes(progress.bytesDone),
            formatBytes(bytesTotal),
          ),
        ),
      if (progress?.current case final current?) ...[
        const SizedBox(height: 4),
        Text(current, style: Theme.of(context).textTheme.bodySmall),
      ],
      const SizedBox(height: 24),
      Align(
        alignment: AlignmentDirectional.centerEnd,
        child: TextButton(
          onPressed: _cancellation.isCancelled
              ? null
              : () => setState(_cancellation.cancel),
          child: Text(
            _cancellation.isCancelled ? l10n.downloadStopping : l10n.actionCancel,
          ),
        ),
      ),
    ];
  }

  List<Widget> _outcomeView(
    BuildContext context,
    AppLocalizations l10n,
    SyncOutcome outcome,
  ) {
    final theme = Theme.of(context);
    final stoppedBy = outcome.stoppedBy;
    return [
      Text(
        stoppedBy == null
            ? l10n.syncDone(outcome.copied, outcome.deleted)
            : l10n.syncStopped(outcome.copied, outcome.deleted),
        style: theme.textTheme.titleMedium,
      ),
      if (stoppedBy != null && stoppedBy is! DownloadCancelledException) ...[
        const SizedBox(height: 8),
        Text(
          describeError(stoppedBy, l10n),
          style: TextStyle(color: theme.colorScheme.error),
        ),
      ],
      if (outcome.failures.isNotEmpty) ...[
        const SizedBox(height: 16),
        Text(
          l10n.syncFailures(outcome.failures.length),
          style: theme.textTheme.titleSmall?.copyWith(
            color: theme.colorScheme.error,
          ),
        ),
        for (final failure in outcome.failures)
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 2),
            child: Text(
              '${failure.path}: ${describeError(failure.error, l10n)}',
              style: theme.textTheme.bodySmall,
            ),
          ),
      ],
      const SizedBox(height: 24),
      Wrap(
        alignment: WrapAlignment.end,
        spacing: 8,
        children: [
          TextButton(onPressed: _prepare, child: Text(l10n.syncAgain)),
          FilledButton(
            onPressed: () => Navigator.of(context).maybePop(),
            child: Text(l10n.actionClose),
          ),
        ],
      ),
    ];
  }
}
