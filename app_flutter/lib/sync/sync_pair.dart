import '../api/models.dart';
import '../util/word_filter.dart';
import 'sync_folders.dart';

/// An album on the server and the folder on the phone its files are copied
/// into, with what to copy. Remembered on the device per account, to be run
/// again later.
class SyncPair {
  final String id;
  final String albumId;
  final String albumTitle;
  final String folderUri;
  final String folderLabel;
  final bool photos;
  final bool videos;

  /// Words that must all be in a file's name, each as a piece of it, in any
  /// order and case — the album filter's rule. Empty takes every file.
  final String nameFilter;

  /// Whether sub-albums are copied too, each into a folder of its own.
  final bool subAlbums;

  /// Whether files in the folder that the filter takes but that are not on
  /// the server are deleted.
  final bool deleteMissing;
  final DateTime? lastRun;

  const SyncPair({
    required this.id,
    required this.albumId,
    required this.albumTitle,
    required this.folderUri,
    required this.folderLabel,
    this.photos = true,
    this.videos = true,
    this.nameFilter = '',
    this.subAlbums = true,
    this.deleteMissing = false,
    this.lastRun,
  });

  SyncPair copyWith({
    String? folderUri,
    String? folderLabel,
    bool? photos,
    bool? videos,
    String? nameFilter,
    bool? subAlbums,
    bool? deleteMissing,
    DateTime? lastRun,
  }) => SyncPair(
    id: id,
    albumId: albumId,
    albumTitle: albumTitle,
    folderUri: folderUri ?? this.folderUri,
    folderLabel: folderLabel ?? this.folderLabel,
    photos: photos ?? this.photos,
    videos: videos ?? this.videos,
    nameFilter: nameFilter ?? this.nameFilter,
    subAlbums: subAlbums ?? this.subAlbums,
    deleteMissing: deleteMissing ?? this.deleteMissing,
    lastRun: lastRun ?? this.lastRun,
  );

  Map<String, Object?> toJson() => {
    'id': id,
    'albumId': albumId,
    'albumTitle': albumTitle,
    'folderUri': folderUri,
    'folderLabel': folderLabel,
    'photos': photos,
    'videos': videos,
    'nameFilter': nameFilter,
    'subAlbums': subAlbums,
    'deleteMissing': deleteMissing,
    if (lastRun != null) 'lastRun': lastRun!.toUtc().toIso8601String(),
  };

  /// Null for a record that is missing what a pair cannot do without.
  static SyncPair? fromJson(Object? json) {
    if (json is! Map<String, dynamic>) return null;
    final id = json['id'];
    final albumId = json['albumId'];
    final folderUri = json['folderUri'];
    if (id is! String || albumId is! String || folderUri is! String) {
      return null;
    }
    final lastRun = json['lastRun'];
    return SyncPair(
      id: id,
      albumId: albumId,
      albumTitle: json['albumTitle'] as String? ?? '',
      folderUri: folderUri,
      folderLabel: json['folderLabel'] as String? ?? '',
      photos: json['photos'] as bool? ?? true,
      videos: json['videos'] as bool? ?? true,
      nameFilter: json['nameFilter'] as String? ?? '',
      subAlbums: json['subAlbums'] as bool? ?? true,
      deleteMissing: json['deleteMissing'] as bool? ?? false,
      lastRun: lastRun is String ? DateTime.tryParse(lastRun)?.toLocal() : null,
    );
  }

  /// Whether a file of [type] called [name] is one this pair copies.
  bool takes(String name, MediaType type) {
    if (type == MediaType.photo ? !photos : !videos) return false;
    return matchesAllWords(filterWords(nameFilter), [name]);
  }

  /// Whether a file on the phone called [name] is one this pair would copy,
  /// judged by its extension. A file that is neither a photo nor a video by
  /// its extension is never taken — and so never deleted.
  bool takesLocal(String name) {
    final type = mediaTypeOfFileName(name);
    return type != null && takes(name, type);
  }
}

const _videoExtensions = {
  '3gp', 'avi', 'flv', 'm2ts', 'm4v', 'mkv', 'mov', 'mp4', 'mpeg', 'mpg', //
  'mts', 'ogv', 'webm', 'wmv',
};

const _photoExtensions = {
  'arw', 'avif', 'bmp', 'cr2', 'cr3', 'crw', 'dng', 'gif', 'heic', 'heif', //
  'jpeg', 'jpg', 'nef', 'orf', 'pef', 'png', 'raf', 'raw', 'rw2', 'srw', //
  'tif', 'tiff', 'webp',
};

/// Photo or video, by the extension of [name]; null for anything else.
MediaType? mediaTypeOfFileName(String name) {
  final dot = name.lastIndexOf('.');
  if (dot < 0) return null;
  final extension = name.substring(dot + 1).toLowerCase();
  if (_photoExtensions.contains(extension)) return MediaType.photo;
  if (_videoExtensions.contains(extension)) return MediaType.video;
  return null;
}

/// A file on the server to be on the phone.
class RemoteFile {
  /// Where it goes, relative to the picked folder, with `/` between parts.
  final String path;

  /// The server address of its original; null when the server offers none.
  /// There is nothing to copy then, but the file is on the server all the
  /// same, so one already on the phone is not to be deleted.
  final String? url;
  final int size;

  const RemoteFile({required this.path, required this.url, required this.size});

  String get name => path.substring(path.lastIndexOf('/') + 1);

  /// The folder it goes into, relative to the picked folder; empty for the
  /// picked folder itself.
  String get directory {
    final slash = path.lastIndexOf('/');
    return slash < 0 ? '' : path.substring(0, slash);
  }
}

/// A file to copy, and the file on the phone it replaces, if any.
class SyncCopy {
  final RemoteFile file;
  final LocalEntryRef? replaces;

  const SyncCopy(this.file, {this.replaces});
}

/// Enough of a file on the phone to replace or delete it.
class LocalEntryRef {
  final String path;
  final String id;
  final int size;

  const LocalEntryRef({required this.path, required this.id, required this.size});
}

/// What a run would do.
class SyncPlan {
  final List<SyncCopy> copies;

  /// Files the filter takes that are not on the server. Empty unless the
  /// pair deletes.
  final List<LocalEntryRef> deletions;

  /// What a copy cut off on an earlier run left behind. Always removed: the
  /// app wrote or renamed them, and the finished file is elsewhere.
  final List<LocalEntryRef> leftovers;

  /// Files already on the phone with the server's size.
  final int unchanged;

  const SyncPlan({
    required this.copies,
    required this.deletions,
    required this.leftovers,
    required this.unchanged,
  });

  int get bytesToCopy => copies.fold(0, (sum, copy) => sum + copy.file.size);

  bool get isEmpty => copies.isEmpty && deletions.isEmpty && leftovers.isEmpty;
}

/// Compares the server's files for [pair] with what is in its folder.
///
/// Paths are compared without regard to case, as the phone's own storage
/// does. A file is copied when the phone has none by that path, or one of
/// another size — the server's file changed. With [SyncPair.deleteMissing],
/// files the filter takes that the server does not have are deleted; without
/// [SyncPair.subAlbums] only the folder's own files are looked at, never
/// those in folders below it.
SyncPlan planSync({
  required SyncPair pair,
  required List<RemoteFile> remote,
  required List<LocalEntry> local,
}) {
  final localFiles = <String, LocalEntry>{
    for (final entry in local)
      if (!entry.isDirectory) entry.path.toLowerCase(): entry,
  };

  final copies = <SyncCopy>[];
  final wanted = <String>{};
  var unchanged = 0;
  for (final file in remote) {
    final key = file.path.toLowerCase();
    if (!wanted.add(key)) continue;
    if (file.url == null) continue;
    final there = localFiles[key];
    if (there != null && there.size == file.size) {
      unchanged++;
      continue;
    }
    copies.add(
      SyncCopy(
        file,
        replaces: there == null
            ? null
            : LocalEntryRef(path: there.path, id: there.id, size: there.size),
      ),
    );
  }

  final deletions = <LocalEntryRef>[];
  final leftovers = <LocalEntryRef>[];
  for (final entry in localFiles.values) {
    final ref = LocalEntryRef(path: entry.path, id: entry.id, size: entry.size);
    if (entry.name.endsWith(partFileSuffix)) {
      leftovers.add(ref);
      continue;
    }
    if (entry.name.endsWith(replacedFileSuffix)) {
      // Only once a finished file stands in its place; until then this is
      // the one copy on the phone.
      final original = entry.path.substring(
        0,
        entry.path.length - replacedFileSuffix.length,
      );
      if (localFiles.containsKey(original.toLowerCase())) leftovers.add(ref);
      continue;
    }
    if (!pair.deleteMissing) continue;
    if (!pair.subAlbums && entry.path.contains('/')) continue;
    if (wanted.contains(entry.path.toLowerCase())) continue;
    if (pair.takesLocal(entry.name)) deletions.add(ref);
  }
  deletions.sort((a, b) => a.path.compareTo(b.path));

  return SyncPlan(
    copies: copies,
    deletions: deletions,
    leftovers: leftovers,
    unchanged: unchanged,
  );
}
