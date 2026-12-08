import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';

import '../l10n/app_localizations.dart';
import '../l10n/error_messages.dart';
import '../state/sync_pairs.dart';
import '../sync/sync_folders.dart';
import '../sync/sync_pair.dart';
import '../widgets/async_states.dart';
import 'sync_run_screen.dart';

/// The pairs of album and phone folder of this account, to copy again, edit
/// or forget.
class SyncPairsScreen extends ConsumerWidget {
  const SyncPairsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);
    final pairs = ref.watch(syncPairsProvider);

    return Scaffold(
      appBar: AppBar(title: Text(l10n.syncTitle)),
      body: pairs.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (error, _) => ErrorMessage.forError(
          error,
          onRetry: () => ref.invalidate(syncPairsProvider),
        ),
        data: (pairs) => pairs.isEmpty
            ? EmptyMessage(
                message: l10n.syncPairsEmpty,
                icon: Icons.phone_android,
              )
            : ListView(
                children: [
                  for (final pair in pairs) SyncPairTile(pair: pair),
                ],
              ),
      ),
    );
  }
}

/// One pair: a tap copies, the menu edits or forgets it.
class SyncPairTile extends ConsumerWidget {
  final SyncPair pair;

  const SyncPairTile({super.key, required this.pair});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l10n = AppLocalizations.of(context);

    return ListTile(
      leading: const Icon(Icons.phone_android),
      title: Text(pair.albumTitle),
      subtitle: Text(describeSyncPair(pair, l10n)),
      onTap: () => Navigator.of(context).push(
        MaterialPageRoute<void>(builder: (_) => SyncRunScreen(pair: pair)),
      ),
      trailing: PopupMenuButton<bool>(
        onSelected: (edit) => edit
            ? Navigator.of(context).push(
                MaterialPageRoute<void>(
                  builder: (_) => SyncPairEditScreen(pair: pair, isNew: false),
                ),
              )
            : removeSyncPair(context, ref, pair),
        itemBuilder: (context) => [
          PopupMenuItem(
            value: true,
            child: ListTile(
              leading: const Icon(Icons.edit_outlined),
              title: Text(l10n.syncPairEdit),
            ),
          ),
          PopupMenuItem(
            value: false,
            child: ListTile(
              leading: const Icon(Icons.delete_outline),
              title: Text(l10n.syncPairRemove),
            ),
          ),
        ],
      ),
    );
  }
}

/// Asks whether to forget [pair] and does, returning whether it is gone.
///
/// Only the pair: the files already copied stay in the folder.
Future<bool> removeSyncPair(
  BuildContext context,
  WidgetRef ref,
  SyncPair pair,
) async {
  final l10n = AppLocalizations.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final notifier = ref.read(syncPairsProvider.notifier);
  final confirmed = await showDialog<bool>(
    context: context,
    builder: (context) => AlertDialog(
      content: Text(
        l10n.syncPairRemoveQuestion(pair.albumTitle, pair.folderLabel),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(false),
          child: Text(l10n.actionCancel),
        ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(true),
          child: Text(l10n.syncPairRemove),
        ),
      ],
    ),
  );
  if (confirmed != true) return false;
  try {
    await notifier.remove(pair);
    return true;
  } catch (error) {
    messenger.showSnackBar(
      SnackBar(content: Text(l10n.syncPairNotSaved(describeError(error, l10n)))),
    );
    return false;
  }
}

/// The folder, what is copied and when it last was, in one line.
String describeSyncPair(SyncPair pair, AppLocalizations l10n) {
  final types = pair.photos && pair.videos
      ? l10n.syncPairTypesBoth
      : pair.photos
      ? l10n.syncPairPhotos
      : l10n.syncPairVideos;
  final lastRun = pair.lastRun;
  return [
    '→ ${pair.folderLabel}',
    types,
    if (pair.nameFilter.trim().isNotEmpty) '“${pair.nameFilter.trim()}”',
    if (pair.subAlbums) l10n.syncPairSubAlbums,
    if (pair.deleteMissing) l10n.syncPairDeletes,
    lastRun == null
        ? l10n.syncPairNeverRun
        : l10n.syncPairLastRun(DateFormat.yMd().add_Hm().format(lastRun)),
  ].join(' · ');
}

/// Opens copying for an album: with no pair for it yet, the form for a new
/// one; otherwise a choice between its pairs and another folder.
Future<void> openAlbumSync(
  BuildContext context,
  WidgetRef ref, {
  required String albumId,
  required String albumTitle,
}) async {
  final navigator = Navigator.of(context);
  final messenger = ScaffoldMessenger.of(context);
  final l10n = AppLocalizations.of(context);
  final List<SyncPair> pairs;
  try {
    pairs = [
      for (final pair in await ref.read(syncPairsProvider.future))
        if (pair.albumId == albumId) pair,
    ];
  } catch (error) {
    if (!context.mounted) return;
    // Read again on the next tap, rather than failing for good.
    ref.invalidate(syncPairsProvider);
    messenger.showSnackBar(SnackBar(content: Text(describeError(error, l10n))));
    return;
  }
  // The album may have been left while the pairs were read.
  if (!context.mounted) return;

  void openNew() => navigator.push(
    MaterialPageRoute<void>(
      builder: (_) => SyncPairEditScreen(
        pair: SyncPair(
          id: DateTime.now().microsecondsSinceEpoch.toString(),
          albumId: albumId,
          albumTitle: albumTitle,
          folderUri: '',
          folderLabel: '',
        ),
        isNew: true,
      ),
    ),
  );

  if (pairs.isEmpty) {
    openNew();
    return;
  }

  // A record, so "another folder" (no pair) is told apart from dismissing.
  final picked = await showDialog<({SyncPair? pair, bool remove})>(
    context: context,
    builder: (context) => SimpleDialog(
      title: Text(l10n.syncChooseTitle(albumTitle)),
      children: [
        for (final pair in pairs)
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(pair.folderLabel),
            subtitle: Text(describeSyncPair(pair, l10n)),
            onTap: () => Navigator.of(context).pop((pair: pair, remove: false)),
            trailing: IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: l10n.syncPairRemove,
              onPressed: () =>
                  Navigator.of(context).pop((pair: pair, remove: true)),
            ),
          ),
        ListTile(
          leading: const Icon(Icons.create_new_folder_outlined),
          title: Text(l10n.syncChooseNew),
          onTap: () => Navigator.of(context).pop((pair: null, remove: false)),
        ),
      ],
    ),
  );
  if (picked == null) return;
  final pair = picked.pair;
  if (pair != null && picked.remove) {
    if (context.mounted) await removeSyncPair(context, ref, pair);
  } else if (pair == null) {
    openNew();
  } else {
    await navigator.push(
      MaterialPageRoute<void>(builder: (_) => SyncRunScreen(pair: pair)),
    );
  }
}

/// The form for a pair: the folder, what to copy, and whether to delete.
class SyncPairEditScreen extends ConsumerStatefulWidget {
  final SyncPair pair;
  final bool isNew;

  const SyncPairEditScreen({super.key, required this.pair, required this.isNew});

  @override
  ConsumerState<SyncPairEditScreen> createState() => _SyncPairEditScreenState();
}

class _SyncPairEditScreenState extends ConsumerState<SyncPairEditScreen> {
  late SyncPair _pair = widget.pair;
  late final _nameFilter = TextEditingController(text: widget.pair.nameFilter);
  bool _busy = false;

  /// Folders picked in this form. The system grants lasting access on
  /// picking, so whichever no pair ends up using are given back.
  final _drafts = <String>{};
  late final SyncPairsNotifier _pairs;

  @override
  void initState() {
    super.initState();
    _pairs = ref.read(syncPairsProvider.notifier);
  }

  /// Best effort: a permission kept too long harms nothing.
  void _releaseDraft(String uri) => _pairs.releaseDraft(uri).ignore();

  @override
  void dispose() {
    _drafts.forEach(_releaseDraft);
    _nameFilter.dispose();
    super.dispose();
  }

  void _say(String message) => ScaffoldMessenger.of(
    context,
  ).showSnackBar(SnackBar(content: Text(message)));

  Future<void> _pickFolder() async {
    final l10n = AppLocalizations.of(context);
    try {
      final folder = await ref.read(syncFoldersProvider).pick();
      if (folder == null) return;
      if (!mounted) return _releaseDraft(folder.uri);
      _drafts.add(folder.uri);
      setState(() {
        _pair = _pair.copyWith(
          folderUri: folder.uri,
          folderLabel: folder.label,
        );
      });
    } catch (error) {
      if (mounted) _say(describeError(error, l10n));
    }
  }

  Future<void> _save({required bool run}) async {
    final l10n = AppLocalizations.of(context);
    if (_pair.folderUri.isEmpty) return _say(l10n.syncPairNeedFolder);
    if (!_pair.photos && !_pair.videos) return _say(l10n.syncPairNeedType);

    final pair = _pair.copyWith(nameFilter: _nameFilter.text.trim());
    setState(() => _busy = true);
    try {
      await ref.read(syncPairsProvider.notifier).save(pair);
    } catch (error) {
      if (mounted) {
        setState(() => _busy = false);
        _say(l10n.syncPairNotSaved(describeError(error, l10n)));
      }
      return;
    }
    if (!mounted) return;
    final navigator = Navigator.of(context);
    if (run) {
      await navigator.pushReplacement(
        MaterialPageRoute<void>(builder: (_) => SyncRunScreen(pair: pair)),
      );
    } else {
      navigator.pop();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = AppLocalizations.of(context);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(
        title: Text(widget.isNew ? l10n.syncPairNew : l10n.syncPairEdit),
        actions: [
          if (!widget.isNew)
            IconButton(
              icon: const Icon(Icons.delete_outline),
              tooltip: l10n.syncPairRemove,
              onPressed: _busy
                  ? null
                  : () async {
                      final navigator = Navigator.of(context);
                      final form = ModalRoute.of(context);
                      final gone = await removeSyncPair(
                        context,
                        ref,
                        widget.pair,
                      );
                      // Only the form: left in the meantime, it is the
                      // screen below that would close.
                      if (gone && (form?.isCurrent ?? false)) navigator.pop();
                    },
            ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.only(bottom: 24),
        children: [
          ListTile(
            leading: const Icon(Icons.photo_album_outlined),
            title: Text(l10n.syncPairAlbum),
            subtitle: Text(_pair.albumTitle),
          ),
          ListTile(
            leading: const Icon(Icons.folder_outlined),
            title: Text(l10n.syncPairFolder),
            subtitle: Text(
              _pair.folderLabel.isEmpty
                  ? l10n.syncPairNoFolder
                  : _pair.folderLabel,
            ),
            trailing: const Icon(Icons.chevron_right),
            onTap: _busy ? null : _pickFolder,
          ),
          const Divider(),
          SwitchListTile(
            secondary: const Icon(Icons.photo_outlined),
            title: Text(l10n.syncPairPhotos),
            value: _pair.photos,
            onChanged: (on) =>
                setState(() => _pair = _pair.copyWith(photos: on)),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.movie_outlined),
            title: Text(l10n.syncPairVideos),
            value: _pair.videos,
            onChanged: (on) =>
                setState(() => _pair = _pair.copyWith(videos: on)),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: TextField(
              controller: _nameFilter,
              decoration: InputDecoration(
                labelText: l10n.syncPairNameFilter,
                helperText: l10n.syncPairNameFilterHelp,
                helperMaxLines: 3,
                prefixIcon: const Icon(Icons.filter_alt_outlined),
                border: const OutlineInputBorder(),
              ),
            ),
          ),
          SwitchListTile(
            secondary: const Icon(Icons.account_tree_outlined),
            title: Text(l10n.syncPairSubAlbums),
            subtitle: Text(l10n.syncPairSubAlbumsHelp),
            value: _pair.subAlbums,
            onChanged: (on) =>
                setState(() => _pair = _pair.copyWith(subAlbums: on)),
          ),
          SwitchListTile(
            secondary: Icon(
              Icons.delete_sweep_outlined,
              color: _pair.deleteMissing ? theme.colorScheme.error : null,
            ),
            title: Text(l10n.syncPairDelete),
            subtitle: Text(l10n.syncPairDeleteHelp),
            value: _pair.deleteMissing,
            onChanged: (on) =>
                setState(() => _pair = _pair.copyWith(deleteMissing: on)),
          ),
          const SizedBox(height: 16),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Wrap(
              alignment: WrapAlignment.end,
              spacing: 8,
              runSpacing: 8,
              children: [
                TextButton(
                  onPressed: _busy ? null : () => _save(run: false),
                  child: Text(l10n.syncPairSave),
                ),
                FilledButton.icon(
                  icon: const Icon(Icons.sync),
                  onPressed: _busy ? null : () => _save(run: true),
                  label: Text(l10n.syncPairSaveAndRun),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
