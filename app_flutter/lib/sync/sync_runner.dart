import 'dart:async';
import 'dart:io';

import 'package:http/http.dart' as http;

import '../api/client.dart';
import '../api/media_files.dart';
import '../api/models.dart';
import '../api/session.dart';
import 'sync_folders.dart';
import 'sync_pair.dart';

/// How many files of an album are asked for at once.
const syncPageSize = 500;

/// How often an album is read from its start again because it changed between
/// two pages, before giving up.
const syncAlbumAttempts = 5;

/// Every file the server has for [pair], with the path it gets in the
/// picked folder: the album's own files at the top, each sub-album's in a
/// folder named after it, when [SyncPair.subAlbums] is on.
///
/// [onProgress] hears the albums looked at and the files found so far.
/// Files the server offers no original for are in it without an address:
/// nothing to copy, but not missing on the server either. Two files that
/// would get the same path are told apart (see [_withOwnPaths]).
///
/// The list is complete or there is none: what is missing from it may be
/// deleted from the phone (see [SyncPair.deleteMissing]).
Future<List<RemoteFile>> collectRemoteFiles(
  PhotoviewClient client,
  SyncPair pair, {
  void Function(int albums, int files)? onProgress,
  bool Function()? isCancelled,
}) async {
  final files = <({String id, RemoteFile file})>[];
  final queue = <({String id, String path})>[(id: pair.albumId, path: '')];
  var albums = 0;

  while (queue.isNotEmpty) {
    if (isCancelled?.call() ?? false) throw const DownloadCancelledException();
    final album = queue.removeAt(0);
    final content = await _readAlbum(
      client,
      album.id,
      isCancelled: isCancelled,
      onProgress: (read) => onProgress?.call(albums, files.length + read),
    );
    for (final media in content.media) {
      final name = safeFileName(media.title);
      if (name.isEmpty || !pair.takes(name, media.type)) continue;
      files.add((
        id: media.id,
        file: RemoteFile(
          path: album.path.isEmpty ? name : '${album.path}/$name',
          url: media.url,
          size: media.size,
        ),
      ));
    }
    if (pair.subAlbums) {
      for (final sub in content.subAlbums) {
        final name = safeFileName(sub.title);
        final folder = name.isEmpty ? sub.id : name;
        queue.add((
          id: sub.id,
          path: album.path.isEmpty ? folder : '${album.path}/$folder',
        ));
      }
    }
    albums++;
    onProgress?.call(albums, files.length);
  }

  return _withOwnPaths(files);
}

/// All media of one album, page by page, and its sub-albums.
///
/// Pages are counted by position, so a file that leaves the album meanwhile —
/// during a scan, say — moves the ones after it up, and the next page would
/// skip one. Each page therefore starts with the last file of the one before:
/// if another file is in its place, the album changed and is read again.
Future<SyncAlbumPage> _readAlbum(
  PhotoviewClient client,
  String albumId, {
  required bool Function()? isCancelled,
  required void Function(int read) onProgress,
}) async {
  attempts:
  for (var attempt = 0; attempt < syncAlbumAttempts; attempt++) {
    SyncAlbumPage? first;
    final media = <SyncMedia>[];
    while (true) {
      if (isCancelled?.call() ?? false) throw const DownloadCancelledException();
      final page = await client.syncAlbumPage(
        albumId: albumId,
        limit: syncPageSize,
        offset: media.isEmpty ? 0 : media.length - 1,
      );
      if (first == null) {
        first = page;
        media.addAll(page.media);
      } else {
        if (page.media.firstOrNull?.id != media.last.id) continue attempts;
        media.addAll(page.media.skip(1));
      }
      onProgress(media.length);
      if (page.media.length < syncPageSize) {
        return SyncAlbumPage(
          title: first.title,
          media: media,
          subAlbums: first.subAlbums,
        );
      }
    }
  }
  throw const ApiException(
    'The album keeps changing on the server',
    problem: ApiProblem.albumChanging,
  );
}

/// [files] with a path of its own for each.
///
/// Different files can end up at one path: names that differ only in case or
/// in characters a phone cannot store, or two sub-albums of one title. The
/// file with the lowest id keeps the path and the others get their id added,
/// "a (12).jpg" — by id rather than by the server's order, so every run
/// gives them the same names. A file listed twice is taken once.
List<RemoteFile> _withOwnPaths(List<({String id, RemoteFile file})> files) {
  final byPath = <String, Map<String, RemoteFile>>{};
  for (final (:id, :file) in files) {
    (byPath[file.path.toLowerCase()] ??= {}).putIfAbsent(id, () => file);
  }

  final taken = byPath.keys.toSet();
  final result = <RemoteFile>[];
  for (final sharing in byPath.values) {
    final ids = sharing.keys.toList();
    if (ids.length > 1) {
      ids.sort((a, b) {
        final byLength = a.length.compareTo(b.length);
        return byLength != 0 ? byLength : a.compareTo(b);
      });
    }
    result.add(sharing[ids.first]!);
    for (final id in ids.skip(1)) {
      final file = sharing[id]!;
      final dot = file.name.lastIndexOf('.');
      final stemEnd =
          file.path.length - (dot > 0 ? file.name.length - dot : 0);
      var stem = file.path.substring(0, stemEnd);
      final extension = file.path.substring(stemEnd);
      do {
        stem = '$stem ($id)';
      } while (!taken.add('$stem$extension'.toLowerCase()));
      result.add(
        RemoteFile(path: '$stem$extension', url: file.url, size: file.size),
      );
    }
  }
  return result;
}

/// How a run went.
class SyncOutcome {
  final int copied;
  final int deleted;

  /// What could not be copied or deleted, each with why.
  final List<({String path, Object error})> failures;

  /// What ended the run before it was through — cancelling, a rejected
  /// sign-in, a folder out of reach — or null when it ran to the end.
  final Object? stoppedBy;

  const SyncOutcome({
    required this.copied,
    required this.deleted,
    required this.failures,
    this.stoppedBy,
  });
}

/// Where a run stands, for the progress on screen.
class SyncProgress {
  final int filesDone;
  final int filesTotal;
  final int bytesDone;
  final int bytesTotal;
  final String? current;

  /// How far the file under way has come, from 0 to 1.
  final double currentFraction;

  const SyncProgress({
    required this.filesDone,
    required this.filesTotal,
    required this.bytesDone,
    required this.bytesTotal,
    this.current,
    this.currentFraction = 0,
  });

  /// The share of the files done, counting the one under way by its bytes,
  /// or null before there is anything to count.
  ///
  /// By files rather than bytes, so the bar keeps step with the count
  /// beside it: the sizes the server gives need not match what it sends,
  /// and deleting moves no bytes at all.
  double? get fraction => filesTotal == 0
      ? null
      : ((filesDone + currentFraction) / filesTotal).clamp(0.0, 1.0);
}

/// Carries out [plan]: copies first, then deletes, so a run cut off midway
/// never leaves the phone with less than before.
///
/// One file that fails is recorded and the run goes on with the next. A
/// rejected sign-in, a folder that can no longer be reached and cancelling
/// end the run, as every file after would fail the same way; the outcome
/// then says what ended it and how far it got.
///
/// A download the network breaks off is tried again after each of
/// [retryDelays]. A server still out of reach after the last ends the run
/// too, rather than failing every file left in a row. One that is reached but
/// stops answering gets [syncMaxBrokenOff] files in a row: a single file it
/// cannot deliver must not keep the ones after it from being copied.
Future<SyncOutcome> runSync({
  required SyncPlan plan,
  required SyncPair pair,
  required LocalTree local,
  required Session session,
  required MediaFileFetcher fetcher,
  required SyncFolders folders,
  required DownloadCancellation cancellation,
  void Function(SyncProgress progress)? onProgress,
  List<Duration> retryDelays = syncRetryDelays,
}) async {
  var client = fetcher.openClient();
  try {
    return await _runSync(
      plan: plan,
      pair: pair,
      local: local,
      session: session,
      fetcher: fetcher,
      folders: folders,
      cancellation: cancellation,
      onProgress: onProgress,
      retryDelays: retryDelays,
      client: () => client,
      reconnect: () {
        client.close();
        client = fetcher.openClient();
      },
    );
  } finally {
    client.close();
  }
}

/// How long to wait before each new try of a download the network broke
/// off: long enough for a name server or Wi-Fi to come back.
const syncRetryDelays = [
  Duration(seconds: 2),
  Duration(seconds: 5),
  Duration(seconds: 15),
];

/// How many files in a row may stay broken off after every new try before
/// the run ends.
const syncMaxBrokenOff = 3;

/// Whether [error] is the network breaking off rather than the server
/// answering, so trying again may work.
bool _isTransient(Object error) =>
    error is SocketException ||
    error is http.ClientException ||
    error is HttpException ||
    error is TimeoutException;

Future<SyncOutcome> _runSync({
  required SyncPlan plan,
  required SyncPair pair,
  required LocalTree local,
  required Session session,
  required MediaFileFetcher fetcher,
  required SyncFolders folders,
  required DownloadCancellation cancellation,
  required void Function(SyncProgress progress)? onProgress,
  required List<Duration> retryDelays,
  required http.Client Function() client,
  required void Function() reconnect,
}) async {
  final uri = pair.folderUri;
  final directories = <String, String>{
    '': local.rootId,
    for (final entry in local.entries)
      if (entry.isDirectory) entry.path.toLowerCase(): entry.id,
  };

  Future<String> directoryId(String path) async {
    final known = directories[path.toLowerCase()];
    if (known != null) return known;
    final slash = path.lastIndexOf('/');
    final parent = await directoryId(slash < 0 ? '' : path.substring(0, slash));
    final created = await folders.createDirectory(
      uri,
      parent,
      path.substring(slash + 1),
    );
    return directories[path.toLowerCase()] = created;
  }

  final failures = <({String path, Object error})>[];
  final total = plan.copies.length + plan.deletions.length;
  final bytesTotal = plan.bytesToCopy;
  var done = 0;
  var bytesDone = 0;
  var copied = 0;
  var deleted = 0;

  /// [inFlight] bytes of the [size] the file under way should have; capped
  /// at that size, so the bytes shown never run past the total.
  void report([String? current, int inFlight = 0, int size = 0]) {
    final partial = inFlight.clamp(0, size);
    onProgress?.call(
      SyncProgress(
        filesDone: done,
        filesTotal: total,
        bytesDone: bytesDone + partial,
        bytesTotal: bytesTotal,
        current: current,
        currentFraction: size > 0 ? partial / size : 0,
      ),
    );
  }

  bool ends(Object error) =>
      error is UnauthorizedException ||
      error is FolderAccessLost ||
      error is DownloadCancelledException ||
      // Still out of reach after every new try: so is every file left.
      error is SocketException ||
      cancellation.isCancelled;

  /// Downloads [file], trying again while the network breaks it off.
  Future<File> download(RemoteFile file) async {
    for (var attempt = 0; ; attempt++) {
      try {
        return await fetcher.fetch(
          session,
          // Only files with an address are planned to be copied.
          file.url!,
          fileName: file.name,
          cancellation: cancellation,
          onProgress: (received) => report(file.path, received, file.size),
          via: client(),
        );
      } catch (error) {
        if (cancellation.isCancelled ||
            !_isTransient(error) ||
            attempt >= retryDelays.length) {
          rethrow;
        }
      }
      report(file.path);
      await Future.any([
        Future<void>.delayed(retryDelays[attempt]),
        cancellation.whenCancelled,
      ]);
      if (cancellation.isCancelled) throw const DownloadCancelledException();
      // A fresh connection, which looks the server's name up again.
      reconnect();
    }
  }

  SyncOutcome stop(Object error) => SyncOutcome(
    copied: copied,
    deleted: deleted,
    failures: failures,
    stoppedBy: cancellation.isCancelled
        ? const DownloadCancelledException()
        : error,
  );

  for (final leftover in plan.leftovers) {
    try {
      await folders.delete(uri, leftover.id);
    } catch (error) {
      if (ends(error)) return stop(error);
      failures.add((path: leftover.path, error: error));
    }
  }

  var brokenOff = 0;
  for (final copy in plan.copies) {
    if (cancellation.isCancelled) {
      return stop(const DownloadCancelledException());
    }
    final file = copy.file;
    report(file.path);
    try {
      final downloaded = await download(file);
      try {
        await folders.writeFile(
          uri,
          parentId: await directoryId(file.directory),
          name: file.name,
          sourcePath: downloaded.path,
          replaceId: copy.replaces?.id,
        );
      } finally {
        await discardDownload(downloaded);
      }
      copied++;
      brokenOff = 0;
    } catch (error) {
      if (ends(error)) return stop(error);
      brokenOff = _isTransient(error) ? brokenOff + 1 : 0;
      if (brokenOff >= syncMaxBrokenOff) return stop(error);
      failures.add((path: file.path, error: error));
    }
    done++;
    bytesDone += file.size;
    report();
  }

  for (final deletion in plan.deletions) {
    if (cancellation.isCancelled) {
      return stop(const DownloadCancelledException());
    }
    report(deletion.path);
    try {
      await folders.delete(uri, deletion.id);
      deleted++;
    } catch (error) {
      if (ends(error)) return stop(error);
      failures.add((path: deletion.path, error: error));
    }
    done++;
    report();
  }

  return SyncOutcome(copied: copied, deleted: deleted, failures: failures);
}
