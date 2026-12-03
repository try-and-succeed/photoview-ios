import '../api/client.dart';
import '../api/media_files.dart';
import '../api/session.dart';
import 'sync_folders.dart';
import 'sync_pair.dart';

/// How many files of an album are asked for at once.
const syncPageSize = 500;

/// Every file the server has for [pair], with the path it gets in the
/// picked folder: the album's own files at the top, each sub-album's in a
/// folder named after it, when [SyncPair.subAlbums] is on.
///
/// [onProgress] hears the albums looked at and the files found so far.
/// Files the server offers no original for are left out, as there is
/// nothing to copy.
Future<List<RemoteFile>> collectRemoteFiles(
  PhotoviewClient client,
  SyncPair pair, {
  void Function(int albums, int files)? onProgress,
  bool Function()? isCancelled,
}) async {
  final files = <RemoteFile>[];
  final queue = <({String id, String path})>[(id: pair.albumId, path: '')];
  var albums = 0;

  while (queue.isNotEmpty) {
    if (isCancelled?.call() ?? false) throw const DownloadCancelledException();
    final album = queue.removeAt(0);
    var offset = 0;
    while (true) {
      final page = await client.syncAlbumPage(
        albumId: album.id,
        limit: syncPageSize,
        offset: offset,
      );
      for (final media in page.media) {
        final url = media.url;
        final name = safeFileName(media.title);
        if (url == null || name.isEmpty || !pair.takes(name, media.type)) {
          continue;
        }
        files.add(
          RemoteFile(
            path: album.path.isEmpty ? name : '${album.path}/$name',
            url: url,
            size: media.size,
          ),
        );
      }
      if (offset == 0 && pair.subAlbums) {
        for (final sub in page.subAlbums) {
          final name = safeFileName(sub.title);
          final folder = name.isEmpty ? sub.id : name;
          queue.add((
            id: sub.id,
            path: album.path.isEmpty ? folder : '${album.path}/$folder',
          ));
        }
      }
      onProgress?.call(albums, files.length);
      if (page.media.length < syncPageSize) break;
      offset += page.media.length;
    }
    albums++;
    onProgress?.call(albums, files.length);
  }

  return files;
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

  const SyncProgress({
    required this.filesDone,
    required this.filesTotal,
    required this.bytesDone,
    required this.bytesTotal,
    this.current,
  });
}

/// Carries out [plan]: copies first, then deletes, so a run cut off midway
/// never leaves the phone with less than before.
///
/// One file that fails is recorded and the run goes on with the next. A
/// rejected sign-in, a folder that can no longer be reached and cancelling
/// end the run, as every file after would fail the same way; the outcome
/// then says what ended it and how far it got.
Future<SyncOutcome> runSync({
  required SyncPlan plan,
  required SyncPair pair,
  required LocalTree local,
  required Session session,
  required MediaFileFetcher fetcher,
  required SyncFolders folders,
  required DownloadCancellation cancellation,
  void Function(SyncProgress progress)? onProgress,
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

  void report([String? current, int inFlight = 0]) => onProgress?.call(
    SyncProgress(
      filesDone: done,
      filesTotal: total,
      bytesDone: bytesDone + inFlight,
      bytesTotal: bytesTotal,
      current: current,
    ),
  );

  bool ends(Object error) =>
      error is UnauthorizedException ||
      error is FolderAccessLost ||
      error is DownloadCancelledException ||
      cancellation.isCancelled;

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
    }
  }

  for (final copy in plan.copies) {
    if (cancellation.isCancelled) {
      return stop(const DownloadCancelledException());
    }
    final file = copy.file;
    report(file.path);
    try {
      final downloaded = await fetcher.fetch(
        session,
        file.url,
        fileName: file.name,
        cancellation: cancellation,
        onProgress: (received) => report(file.path, received),
      );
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
    } catch (error) {
      if (ends(error)) return stop(error);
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
