import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/capabilities.dart';
import '../api/models.dart';
import 'album_tree.dart';
import 'auth.dart';
import 'capabilities.dart';
import 'library.dart';
import 'stale_response_guard.dart';

/// How often the queue is re-read while something is in it.
///
/// There is no subscription for the scanner, so this is polling.
const scannerPollInterval = Duration(seconds: 3);

/// How often it is re-read while the queue is empty.
///
/// Slower, but not stopped: a scan can be started from another device or by
/// the server's own schedule, and a screen that has given up polling would go
/// on claiming the scanner is idle while it is working. The provider is
/// auto-disposed and the poll pauses in the background, so this only runs
/// while someone is actually looking at it.
const scannerIdlePollInterval = Duration(seconds: 10);

/// What the scanner is doing, as far as the app has been told.
class ScannerState {
  final List<ScannerJob> jobs;

  /// Albums the user has asked to stop that are still in the queue.
  ///
  /// The server has no "cancelling" status: a queued job disappears at once,
  /// while a running one keeps going until it finishes the file it is on. This
  /// is the app's own memory of the request, so the row can say "stopping"
  /// instead of looking like the button did nothing.
  final Set<String> stopping;

  final bool isLoading;

  /// What went wrong last, kept as caught so the screen can word it.
  final Object? error;

  /// Scans this app asked for that the server has not answered yet.
  ///
  /// The server walks the album's directories before it answers, and queues
  /// nothing until that walk is done — for a whole library, minutes in which
  /// the queue is empty and the screen would claim the scanner is idle. The
  /// server reports no such phase, so this is the app's own knowledge, and
  /// only of the scans it started itself.
  final int findingFolders;

  /// Jobs running, and waiting — the latter including those a newer server
  /// counts without listing them in [jobs].
  final int runningCount;
  final int queuedCount;

  const ScannerState({
    this.jobs = const [],
    this.stopping = const {},
    this.isLoading = false,
    this.error,
    this.findingFolders = 0,
    this.runningCount = 0,
    this.queuedCount = 0,
  });

  bool get isIdle => jobs.isEmpty && runningCount + queuedCount == 0;

  /// Waiting jobs the server counted but did not list.
  int get unlistedCount {
    final listedQueued = jobs
        .where((j) => j.status != ScannerJobStatus.running)
        .length;
    final unlisted = queuedCount - listedQueued;
    return unlisted < 0 ? 0 : unlisted;
  }

  ScannerState copyWith({
    List<ScannerJob>? jobs,
    Set<String>? stopping,
    bool? isLoading,
    Object? error,
    bool clearError = false,
    int? findingFolders,
    int? runningCount,
    int? queuedCount,
  }) => ScannerState(
    jobs: jobs ?? this.jobs,
    stopping: stopping ?? this.stopping,
    isLoading: isLoading ?? this.isLoading,
    error: clearError ? null : (error ?? this.error),
    findingFolders: findingFolders ?? this.findingFolders,
    runningCount: runningCount ?? this.runningCount,
    queuedCount: queuedCount ?? this.queuedCount,
  );
}

class ScannerNotifier extends AutoDisposeNotifier<ScannerState>
    with StaleResponseGuard {
  Timer? _timer;
  AppLifecycleListener? _lifecycle;
  bool _foreground = true;

  @override
  ScannerState build() {
    ref.watch(sessionProvider);

    // A rebuild keeps this notifier, so a queue read already under way against
    // the previous server would otherwise hand the new session that server's
    // album names.
    beginGeneration(ref);

    _lifecycle = AppLifecycleListener(
      onStateChange: (lifecycle) {
        _foreground =
            lifecycle == AppLifecycleState.resumed ||
            lifecycle == AppLifecycleState.inactive;

        // Polling a server the user cannot see is pure cost, so it stops when
        // the app goes away and picks up again when it comes back.
        if (_foreground) {
          _reschedule();
        } else {
          _timer?.cancel();
        }
      },
    );

    ref.onDispose(() {
      _timer?.cancel();
      _lifecycle?.dispose();

      // A server switch rebuilds this notifier; a link held for the old
      // server's queue would otherwise keep it alive for nothing.
      _whileScanning?.close();
      _whileScanning = null;
    });

    Future.microtask(refresh);
    return const ScannerState(isLoading: true);
  }

  /// Numbers each [refresh], so only the latest one may touch the state.
  int _latestRefresh = 0;

  Future<void> refresh() async {
    final generation = this.generation;
    final serverId = ref.read(sessionProvider)?.serverId;

    // The poll timer, pull-to-refresh and the refresh after a stop can all be
    // out at once, and answers need not come back in order. [movedOn] only
    // tells sessions apart; an older read landing last would put back the
    // queue as it was before the stop, and schedule a second poll.
    final request = ++_latestRefresh;
    bool superseded() => movedOn(generation) || request != _latestRefresh;

    try {
      final queue = await _readQueue(serverId);
      if (superseded()) return;
      final jobs = queue.jobs;

      // Forget a stop request once its album has left the queue, so the label
      // does not outlive the job it belonged to.
      final present = jobs.map((j) => j.albumId).toSet();
      final wasScanning = !state.isIdle;

      state = state.copyWith(
        jobs: jobs,
        stopping: state.stopping.intersection(present),
        isLoading: false,
        clearError: true,
        runningCount: queue.running,
        queuedCount: queue.queued,
      );

      _pollUntilIdle(!state.isIdle);
      if (wasScanning && state.isIdle) _libraryChanged();
    } on UnsupportedFieldException catch (failure) {
      // This server does not have the scanner after all. Record it so the
      // entry points disappear, and stop polling: a field that does not exist
      // will not start existing, so repeating the request every few seconds
      // only burns battery.
      //
      // Cancelled, not merely left unscheduled — a poll queued by an earlier
      // successful refresh is still pending and would fire regardless.
      if (!superseded()) _timer?.cancel();

      if (serverId != null) {
        await ref.read(capabilityDowngradeProvider)(serverId, failure);
      }

      if (superseded()) return;
      state = state.copyWith(isLoading: false, error: failure);
      return;
    } catch (error) {
      if (superseded()) return;
      state = state.copyWith(isLoading: false, error: error);
    }

    _reschedule();
  }

  /// Reads the queue in the shape this server has.
  ///
  /// The shape the capabilities name, and on a refusal that shows the server
  /// has the other one, that one. The newer shape replaced the older outright,
  /// and a server updated after its capabilities were stored would otherwise
  /// lose the scanner screen until they are checked again: a stored answer is
  /// kept until a call proves it wrong. A refusal of the newer shape is such
  /// proof, and is recorded; one of the older shape is left to the next probe,
  /// which asks about the newer one whenever it is not known.
  Future<ScannerQueue> _readQueue(String? serverId) async {
    if (ref.read(hasCapabilityProvider(Capability.scannerQueueCounts))) {
      try {
        return await ref.guardedRead((c) => c.scannerQueueWithCounts());
      } on UnsupportedFieldException catch (failure) {
        if (failure.type != 'ScannerQueueItem') rethrow;
        if (serverId != null) {
          await ref.read(capabilityDowngradeProvider)(serverId, failure);
        }
        return ScannerQueue.listed(
          await ref.guardedRead((c) => c.scannerQueue()),
        );
      }
    }

    try {
      return ScannerQueue.listed(
        await ref.guardedRead((c) => c.scannerQueue()),
      );
    } on UnsupportedFieldException catch (failure) {
      if (failure.type != 'ScannerQueueStatus') rethrow;
      return ref.guardedRead((c) => c.scannerQueueWithCounts());
    }
  }

  /// Queues [albumId] and its sub-albums.
  ///
  /// Never retried on failure — see `PhotoviewClient._mutate`. The caller is
  /// told what happened and can ask again deliberately.
  ///
  /// Held alive for the whole call — see [_keptAlive]. The album screen starts
  /// a scan with a bare `ref.read`, which creates no listener, so without it
  /// this provider is torn down while the request is in flight; and
  /// `scanAlbum` waits for minutes (see [scanAlbumTimeout]), so that is the
  /// ordinary case rather than a race.
  ///
  /// A second request for an album whose scan is still being requested joins
  /// the first instead of sending another. The button stays tappable while the
  /// request is out, and the server runs a repeated request to completion even
  /// though it deduplicates the queue.
  ///
  /// Every mutation below belongs to the session it was started in. A server
  /// switch rebuilds this same notifier, and album ids are only unique per
  /// server: without that, a scan of album 3 on the new server would join the
  /// old server's request and never be sent, and an old answer would be
  /// written into the new server's state.
  ///
  /// [onlyNewSubAlbums] takes in only what is new — see
  /// [Capability.scanAlbumNewSubAlbums]. The two kinds of scan of one album
  /// do not join each other: they queue different work.
  Future<String?> scanAlbum(String albumId, {bool onlyNewSubAlbums = false}) {
    final generation = this.generation;
    final key = (generation, albumId, onlyNewSubAlbums);
    final pending = _scansRequested[key];
    if (pending != null) return pending;
    final serverId = ref.read(sessionProvider)?.serverId;

    final request = _keptAlive(() async {
      final String? message;

      // Counted only for requests actually sent: one that joins a pending
      // request above is the same walk on the server.
      state = state.copyWith(findingFolders: state.findingFolders + 1);
      try {
        message = await ref.guardedRead(
          (c) => c.scanAlbum(albumId, onlyNewSubAlbums: onlyNewSubAlbums),
        );
      } on UnsupportedFieldException catch (failure) {
        // The cache said this server knows the argument, and it does not — a
        // server rolled back, most likely. Recorded so the choice is no
        // longer offered; the user is told, and the plain scan is one tap
        // away. Not sent on their behalf: they asked for less than that.
        if (serverId != null) {
          await ref.read(capabilityDowngradeProvider)(serverId, failure);
        }
        rethrow;
      } finally {
        // A server switch rebuilds the state from scratch, so an old
        // session's request has nothing left to take away.
        if (!movedOn(generation)) {
          state = state.copyWith(findingFolders: state.findingFolders - 1);
        }
      }
      if (!movedOn(generation)) await refresh();
      return message;
    });

    // Forgotten once answered, whichever way. whenComplete runs only after
    // the entry is stored, even for a request that fails straight away; the
    // derived future is ignored because the caller handles the error.
    _scansRequested[key] = request;
    request.whenComplete(() {
      if (identical(_scansRequested[key], request)) {
        _scansRequested.remove(key);
      }
    }).ignore();

    return request;
  }

  /// Scan requests still waiting for the server, by session, album and kind.
  final Map<(int, String, bool), Future<String?>> _scansRequested = {};

  /// Holds this notifier alive while the server has work to do.
  ///
  /// A scan started from an album screen is a `ref.read`, which leaves nobody
  /// watching: without this the notifier is disposed the moment the request
  /// comes back, polling stops, and the end of the scan is never noticed. It
  /// is exactly then that what the library shows has gone out of date. The
  /// link is dropped once the queue empties, and polling pauses on its own
  /// while the app is in the background.
  KeepAliveLink? _whileScanning;

  void _pollUntilIdle(bool scanning) {
    if (scanning) {
      _whileScanning ??= ref.keepAlive();
      return;
    }

    _whileScanning?.close();
    _whileScanning = null;
  }

  /// A scan has ended, so what was read before it may no longer be true.
  ///
  /// Albums are dropped whole — a file deleted on disk stayed on screen until
  /// the user signed out, because nothing ever asked the server again — and so
  /// is the album list, whose covers and members change with it. The album
  /// tree is read again in place, so it stays as far unfolded as it was.
  ///
  /// The timeline and the people list are deliberately left alone: both are
  /// paginated, both would jump back to the top under a user who may be deep
  /// in them, and both can be pulled down to refresh. A scan of the benchmark
  /// library runs for minutes, so it ends at no predictable moment.
  void _libraryChanged() {
    ref.invalidate(albumProvider);
    ref.invalidate(myAlbumsProvider);
    // Only one that is there: reading it would load a tree nobody opened.
    if (ref.exists(albumTreeProvider)) {
      unawaited(ref.read(albumTreeProvider.notifier).reload());
    }
  }

  /// Asks the server to stop one album's job.
  ///
  /// Held alive like [scanAlbum]: the user can close the scanner screen the
  /// moment they press stop.
  Future<void> cancel(String albumId) => _keptAlive(() async {
    final generation = this.generation;
    state = state.copyWith(stopping: {...state.stopping, albumId});

    try {
      final accepted = await ref.guardedRead(
        (c) => c.cancelScanJob(albumId),
      );
      if (movedOn(generation)) return;

      // False means the server had no job under that album id — the usual
      // answer once it has already finished, and the answer for an album whose
      // sub-albums are the queued ones. Leaving the row marked "stopping"
      // would claim a request the server never took.
      if (!accepted) {
        state = state.copyWith(
          stopping: {...state.stopping}..remove(albumId),
        );
      }
    } catch (error) {
      if (movedOn(generation)) return;
      state = state.copyWith(
        stopping: {...state.stopping}..remove(albumId),
        error: error,
      );
      return;
    }

    await refresh();
  });

  /// Asks the server to stop everything, returning how many jobs it cancelled.
  ///
  /// Held alive like [scanAlbum].
  Future<int> cancelAll() => _keptAlive(() async {
    final generation = this.generation;
    final ids = state.jobs.map((j) => j.albumId).toSet();
    state = state.copyWith(stopping: {...state.stopping, ...ids});

    try {
      final cancelled = await ref.guardedRead((c) => c.cancelAllScanJobs());
      if (!movedOn(generation)) await refresh();
      return cancelled;
    } catch (error) {
      // Still reported to the caller, who asked; just not into the state of a
      // session that never made the request.
      if (!movedOn(generation)) {
        state = state.copyWith(
          stopping: {...state.stopping}..removeAll(ids),
          error: error,
        );
      }
      rethrow;
    }
  });

  /// Runs [action] with this provider held alive until it has finished.
  ///
  /// For every mutation that ends in [refresh]. If the last listener goes away
  /// while the request is out, this auto-disposed provider is torn down and
  /// the `onDispose` that cancels the poll timer runs; the `refresh()` at the
  /// end would then schedule a new timer that nothing will ever cancel —
  /// measured at two extra queue reads in the twenty seconds after a scan,
  /// going on for as long as the app lives.
  Future<T> _keptAlive<T>(Future<T> Function() action) async {
    final link = ref.keepAlive();
    try {
      return await action();
    } finally {
      link.close();
    }
  }

  void _reschedule() {
    _timer?.cancel();

    // Polling a server the user cannot see is the case worth stopping for.
    if (!_foreground) return;

    _timer = Timer(
      state.isIdle ? scannerIdlePollInterval : scannerPollInterval,
      refresh,
    );
  }
}

final scannerProvider =
    AutoDisposeNotifierProvider<ScannerNotifier, ScannerState>(
      ScannerNotifier.new,
    );
