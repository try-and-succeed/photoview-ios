import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/session.dart' show AccountChangedException;
import '../sync/sync_folders.dart';
import '../sync/sync_pair.dart';
import 'auth.dart';
import 'search_limit.dart' show settingsStoreProvider;

/// The album and folder pairs of the signed-in account, newest first.
class SyncPairsNotifier extends AsyncNotifier<List<SyncPair>> {
  String? _serverId;

  @override
  Future<List<SyncPair>> build() async {
    final serverId = _serverId = ref.watch(sessionProvider)?.serverId;
    if (serverId == null) return const [];
    final stored = await ref.read(settingsStoreProvider).syncPairs(serverId);
    return [for (final json in stored) ?SyncPair.fromJson(json)];
  }

  /// Adds [pair], or replaces the pair with its id. When a replaced pair
  /// leaves a folder no pair uses any more, its permission is given back.
  Future<void> save(SyncPair pair) => _change(
    (current) => [
      if (!current.any((p) => p.id == pair.id)) pair,
      for (final p in current) p.id == pair.id ? pair : p,
    ],
  );

  /// Forgets [pair]. The files already copied stay where they are.
  Future<void> remove(SyncPair pair) => _change(
    (current) => [
      for (final p in current)
        if (p.id != pair.id) p,
    ],
  );

  /// The end of the queue of changes.
  Future<void> _queue = Future.value();

  /// Runs [action] after every change queued before it, whether or not that
  /// one failed, and only while the same account is signed in.
  Future<void> _serialized(Future<void> Function(String serverId) action) {
    final serverId = _serverId;
    final result = _queue.then((_) async {
      if (serverId == null) return;
      if (serverId != _serverId) throw const AccountChangedException();
      await action(serverId);
    });
    _queue = result.then<void>((_) {}, onError: (Object _) {});
    return result;
  }

  /// Stores what [update] makes of the pairs, and shows it only once it is
  /// stored: a change that failed must not look done, nor be stored along
  /// with the next one. One change at a time, so each builds on the last.
  Future<void> _change(
    List<SyncPair> Function(List<SyncPair> current) update,
  ) => _serialized((serverId) async {
    final current = await future;
    final updated = update(current);
    await ref.read(settingsStoreProvider).setSyncPairs(serverId, [
      for (final pair in updated) pair.toJson(),
    ]);
    if (serverId == _serverId) state = AsyncData(updated);
    for (final uri in {for (final pair in current) pair.folderUri}) {
      await _releaseUnused(uri, updated);
    }
  });

  /// Gives back the permission for [uri], a folder picked in a form that was
  /// then left, unless a pair uses it. After any change under way, which may
  /// be the one that saves a pair with it.
  Future<void> releaseDraft(String uri) =>
      _serialized((_) async => _releaseUnused(uri, await future));

  /// Gives back the permission for [uri] unless a pair of this account
  /// still uses it. A pair of another account using the same folder asks
  /// for it again when it runs.
  Future<void> _releaseUnused(String uri, List<SyncPair> pairs) async {
    if (pairs.any((p) => p.folderUri == uri)) return;
    try {
      await ref.read(syncFoldersProvider).release(uri);
    } catch (_) {
      // Giving back a permission is tidying up; the pair is gone either way.
    }
  }
}

final syncPairsProvider =
    AsyncNotifierProvider<SyncPairsNotifier, List<SyncPair>>(
      SyncPairsNotifier.new,
    );
