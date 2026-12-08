import 'package:flutter_riverpod/flutter_riverpod.dart';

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
  Future<void> save(SyncPair pair) async {
    final current = await future;
    final previous = current.where((p) => p.id == pair.id).firstOrNull;
    final updated = [
      if (previous == null) pair,
      for (final p in current) p.id == pair.id ? pair : p,
    ];
    await _store(updated);
    if (previous != null && previous.folderUri != pair.folderUri) {
      await _releaseUnused(previous.folderUri, updated);
    }
  }

  /// Forgets [pair]. The files already copied stay where they are.
  Future<void> remove(SyncPair pair) async {
    final updated = [
      for (final p in await future)
        if (p.id != pair.id) p,
    ];
    await _store(updated);
    await _releaseUnused(pair.folderUri, updated);
  }

  Future<void> _store(List<SyncPair> pairs) async {
    final serverId = _serverId;
    if (serverId == null) return;
    state = AsyncData(pairs);
    await ref.read(settingsStoreProvider).setSyncPairs(serverId, [
      for (final pair in pairs) pair.toJson(),
    ]);
  }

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
