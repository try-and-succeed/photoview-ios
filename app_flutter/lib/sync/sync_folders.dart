import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// A folder the user picked on the phone, kept accessible across restarts.
class PickedFolder {
  /// The folder's address for the system, to hand back on every access.
  final String uri;

  /// How the folder reads to a person: its path on the storage where the
  /// system gives one ("Pictures/Trip"), otherwise its name.
  final String label;

  const PickedFolder({required this.uri, required this.label});
}

/// One file or folder below a picked folder.
class LocalEntry {
  /// Relative to the picked folder, with `/` between the parts.
  final String path;

  /// The system's id for it, to write into or delete it.
  final String id;
  final bool isDirectory;
  final int size;

  const LocalEntry({
    required this.path,
    required this.id,
    required this.isDirectory,
    required this.size,
  });

  /// The last part of [path].
  String get name => path.substring(path.lastIndexOf('/') + 1);
}

/// Everything below a picked folder.
class LocalTree {
  /// The id of the picked folder itself.
  final String rootId;
  final List<LocalEntry> entries;

  const LocalTree({required this.rootId, required this.entries});
}

/// The app can no longer reach a picked folder: the permission was taken
/// back, or the folder or its storage is gone.
class FolderAccessLost implements Exception {
  const FolderAccessLost();

  @override
  String toString() => 'The folder on the phone can no longer be reached.';
}

/// Writing into a picked folder failed for another reason.
class FolderWriteFailed implements Exception {
  final String detail;

  const FolderWriteFailed(this.detail);

  @override
  String toString() => detail;
}

/// The end of a file name the native side writes to while copying, renamed
/// away once the copy is complete. One left behind is from a copy that was
/// cut off, and is removed on the next run.
const partFileSuffix = '.photoview-part';

/// The end of the name a file has while the native side puts a newer one in
/// its place. One left behind is from a run killed at that moment, and is
/// the only copy on the phone until the file is copied again.
const replacedFileSuffix = '.photoview-old';

/// Folders on the phone that files from the server are copied into.
///
/// Behind a provider, as the real one needs the platform: a test swaps in a
/// folder held in memory.
abstract class SyncFolders {
  /// Whether this platform can do it at all. Only Android can for now.
  bool get isSupported;

  /// Lets the user pick a folder; null when they cancel.
  Future<PickedFolder?> pick();

  /// Whether [uri] can still be read and written.
  Future<bool> hasAccess(String uri);

  /// Gives up the lasting permission for [uri].
  Future<void> release(String uri);

  Future<LocalTree> list(String uri);

  /// Creates the folder [name] in [parentId] and returns its id.
  Future<String> createDirectory(String uri, String parentId, String name);

  /// Copies the file at [sourcePath] into [parentId] as [name], replacing
  /// the file [replaceId] once the copy is complete, and returns its id.
  Future<String> writeFile(
    String uri, {
    required String parentId,
    required String name,
    required String sourcePath,
    String? replaceId,
  });

  Future<void> delete(String uri, String id);
}

final syncFoldersProvider = Provider<SyncFolders>(
  (ref) => MethodChannelSyncFolders(),
);

/// [SyncFolders] through the Storage Access Framework, in `MainActivity.kt`.
class MethodChannelSyncFolders implements SyncFolders {
  static const _channel = MethodChannel('photoview/sync_folders');

  @override
  bool get isSupported => Platform.isAndroid;

  /// Runs [call], turning the native side's error codes into exceptions the
  /// screens can explain.
  Future<T> _guarded<T>(Future<T> Function() call) async {
    try {
      return await call();
    } on PlatformException catch (error) {
      // A file that is not there fails on its own; only a refused
      // permission means the folder as a whole is out of reach.
      if (error.code == 'noAccess') {
        throw const FolderAccessLost();
      }
      throw FolderWriteFailed(error.message ?? error.code);
    }
  }

  @override
  Future<PickedFolder?> pick() => _guarded(() async {
    final picked = await _channel.invokeMapMethod<String, Object?>('pick');
    if (picked == null) return null;
    final path = picked['path'] as String? ?? '';
    final name = picked['name'] as String? ?? '';
    return PickedFolder(
      uri: picked['uri'] as String,
      label: path.isNotEmpty ? path : name,
    );
  });

  @override
  Future<bool> hasAccess(String uri) => _guarded(
    () async =>
        await _channel.invokeMethod<bool>('hasAccess', {'uri': uri}) ?? false,
  );

  @override
  Future<void> release(String uri) =>
      _guarded(() => _channel.invokeMethod<void>('release', {'uri': uri}));

  @override
  Future<LocalTree> list(String uri) => _guarded(() async {
    final listed = await _channel.invokeMapMethod<String, Object?>('list', {
      'uri': uri,
    });
    final entries = listed?['entries'] as List<Object?>? ?? const [];
    return LocalTree(
      rootId: listed?['root'] as String? ?? '',
      entries: [
        for (final entry in entries.cast<Map<Object?, Object?>>())
          LocalEntry(
            path: entry['path'] as String,
            id: entry['id'] as String,
            isDirectory: entry['dir'] as bool? ?? false,
            size: (entry['size'] as num?)?.toInt() ?? 0,
          ),
      ],
    );
  });

  @override
  Future<String> createDirectory(String uri, String parentId, String name) =>
      _guarded(
        () async => (await _channel.invokeMethod<String>('createDirectory', {
          'uri': uri,
          'parentId': parentId,
          'name': name,
        }))!,
      );

  @override
  Future<String> writeFile(
    String uri, {
    required String parentId,
    required String name,
    required String sourcePath,
    String? replaceId,
  }) => _guarded(
    () async => (await _channel.invokeMethod<String>('writeFile', {
      'uri': uri,
      'parentId': parentId,
      'name': name,
      'sourcePath': sourcePath,
      'replaceId': replaceId,
    }))!,
  );

  @override
  Future<void> delete(String uri, String id) => _guarded(
    () => _channel.invokeMethod<void>('delete', {'uri': uri, 'id': id}),
  );
}
