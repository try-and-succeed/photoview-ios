import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/media_files.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/queries.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/api/settings_store.dart';
import 'package:photoview/screens/sync_pairs_screen.dart';
import 'package:photoview/screens/sync_run_screen.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/search_limit.dart' show settingsStoreProvider;
import 'package:photoview/state/sync_pairs.dart';
import 'package:photoview/sync/sync_folders.dart';
import 'package:photoview/sync/sync_pair.dart';
import 'package:photoview/sync/sync_runner.dart';
import 'package:photoview/widgets/download_button.dart';

import 'support/localized_app.dart';

final _session = Session(
  endpoint: Uri.parse('http://host:8081/api/graphql'),
  token: 'tok',
  username: 'admin',
);

class _FixedAuth extends AuthNotifier {
  @override
  Future<Session?> build() async => _session;
}

const _pair = SyncPair(
  id: 'p1',
  albumId: 'a',
  albumTitle: 'Trip',
  folderUri: 'content://tree/trip',
  folderLabel: 'Pictures/Trip',
);

LocalEntry _file(String path, int size) =>
    LocalEntry(path: path, id: 'id:$path', isDirectory: false, size: size);

LocalEntry _dir(String path) =>
    LocalEntry(path: path, id: 'id:$path', isDirectory: true, size: 0);

RemoteFile _remote(String path, int size) =>
    RemoteFile(path: path, url: '/api/photo/$path', size: size);

SyncMedia _media(String title, {MediaType type = MediaType.photo}) => SyncMedia(
  title: title,
  type: type,
  url: '/api/photo/$title',
  size: title.length,
);

/// A server with albums of [media] and [subAlbums], answering in pages.
class _AlbumClient extends PhotoviewClient {
  _AlbumClient({required this.media, this.subAlbums = const {}})
    : super(_session);

  final Map<String, List<SyncMedia>> media;
  final Map<String, List<({String id, String title})>> subAlbums;
  final pages = <(String, int)>[];

  /// Runs before each answer, to change the album between two pages.
  void Function(int request)? beforeAnswer;

  @override
  Future<SyncAlbumPage> syncAlbumPage({
    required String albumId,
    required int limit,
    required int offset,
  }) async {
    pages.add((albumId, offset));
    beforeAnswer?.call(pages.length);
    final all = media[albumId] ?? const [];
    return SyncAlbumPage(
      title: albumId,
      media: all.skip(offset).take(limit).toList(),
      subAlbums: subAlbums[albumId] ?? const [],
    );
  }
}

/// A picked folder held in memory, recording what is done to it.
class _MemoryFolders implements SyncFolders {
  _MemoryFolders({List<LocalEntry> entries = const []})
    : entries = [...entries];

  final List<LocalEntry> entries;
  final created = <String>[];
  final written = <String>[];
  final deleted = <String>[];
  final released = <String>[];
  bool access = true;
  Set<String> failWrites = {};
  Set<String> failDeletes = {};

  @override
  bool get isSupported => true;

  @override
  Future<PickedFolder?> pick() async =>
      const PickedFolder(uri: 'content://tree/new', label: 'New');

  @override
  Future<bool> hasAccess(String uri) async => access;

  @override
  Future<void> release(String uri) async => released.add(uri);

  @override
  Future<LocalTree> list(String uri) async =>
      LocalTree(rootId: 'root', entries: entries);

  @override
  Future<String> createDirectory(
    String uri,
    String parentId,
    String name,
  ) async {
    created.add('$parentId/$name');
    return 'dir:$name';
  }

  @override
  Future<String> writeFile(
    String uri, {
    required String parentId,
    required String name,
    required String sourcePath,
    String? replaceId,
  }) async {
    if (failWrites.contains(name)) throw const FolderWriteFailed('disk full');
    if (!File(sourcePath).existsSync()) throw StateError('no source');
    written.add('$parentId/$name${replaceId == null ? '' : ' replacing $replaceId'}');
    return 'file:$name';
  }

  @override
  Future<void> delete(String uri, String id) async {
    if (failDeletes.contains(id)) throw const FolderWriteFailed('read-only');
    deleted.add(id);
  }
}

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('sync_test');
    FlutterSecureStorage.setMockInitialValues({});
  });
  tearDown(() => temp.deleteSync(recursive: true));

  MediaFileFetcher fetcher({Future<void>? gate}) => MediaFileFetcher(
    newClient: () => MockClient.streaming((request, _) async {
      if (gate != null) await gate;
      return http.StreamedResponse(
        Stream.value(List.filled(3, 1)),
        200,
      );
    }),
    directory: () async => temp,
  );

  group('SyncPair', () {
    test('takes files by type and by every word of the name filter', () {
      const pair = SyncPair(
        id: 'p',
        albumId: 'a',
        albumTitle: '',
        folderUri: '',
        folderLabel: '',
        videos: false,
        nameFilter: 'haus KUECHE',
      );
      expect(pair.takes('NebenKuechenkoch im Kellerhausflur.jpg', MediaType.photo), isTrue);
      expect(pair.takes('Kueche.jpg', MediaType.photo), isFalse);
      expect(pair.takes('Haus Kueche.mp4', MediaType.video), isFalse);
      expect(pair.takesLocal('haus kueche.JPG'), isTrue);
      // Neither a photo nor a video by its extension: never taken.
      expect(pair.takesLocal('haus kueche.txt'), isFalse);
    });

    test('survives a round trip through JSON', () {
      final pair = _pair.copyWith(
        photos: false,
        nameFilter: 'x',
        subAlbums: false,
        deleteMissing: true,
        lastRun: DateTime(2026, 12, 3, 10, 30),
      );
      final back = SyncPair.fromJson(pair.toJson())!;
      expect(back.toJson(), pair.toJson());
      expect(back.lastRun, DateTime(2026, 12, 3, 10, 30));
      expect(SyncPair.fromJson({'id': 'x'}), isNull);
    });
  });

  group('planSync', () {
    test('copies what is missing or of another size, regardless of case', () {
      final plan = planSync(
        pair: _pair,
        remote: [_remote('a.jpg', 10), _remote('B.jpg', 20), _remote('sub/c.jpg', 30)],
        local: [_file('A.JPG', 10), _file('b.jpg', 5), _dir('sub')],
      );
      expect(plan.unchanged, 1);
      expect(plan.copies.map((c) => c.file.path), ['B.jpg', 'sub/c.jpg']);
      expect(plan.copies.first.replaces?.id, 'id:b.jpg');
      expect(plan.copies.last.replaces, isNull);
      expect(plan.bytesToCopy, 50);
      expect(plan.deletions, isEmpty);
    });

    test('deletes only what the filter takes and the server lacks', () {
      final plan = planSync(
        pair: _pair.copyWith(deleteMissing: true, videos: false),
        remote: [_remote('keep.jpg', 1)],
        local: [
          _file('keep.jpg', 1),
          _file('gone.jpg', 1),
          _file('notes.txt', 1),
          _file('clip.mp4', 1),
          _file('sub/old.png', 1),
        ],
      );
      expect(plan.deletions.map((d) => d.path), ['gone.jpg', 'sub/old.png']);
    });

    test('keeps a file the server has but offers no original of', () async {
      final pair = _pair.copyWith(deleteMissing: true);
      final remote = await collectRemoteFiles(
        _AlbumClient(
          media: {
            'a': const [
              SyncMedia(
                title: 'photo.jpg',
                type: MediaType.photo,
                url: null,
                size: 0,
              ),
            ],
          },
        ),
        pair,
      );
      final plan = planSync(
        pair: pair,
        remote: remote,
        local: [_file('photo.jpg', 5), _file('gone.jpg', 5)],
      );
      expect(plan.copies, isEmpty);
      expect(plan.deletions.map((d) => d.path), ['gone.jpg']);
    });

    test('without sub-albums, leaves the folders below alone', () {
      final plan = planSync(
        pair: _pair.copyWith(deleteMissing: true, subAlbums: false),
        remote: const [],
        local: [_file('gone.jpg', 1), _file('sub/old.png', 1)],
      );
      expect(plan.deletions.map((d) => d.path), ['gone.jpg']);
    });

    test('deletes nothing unless the pair says so, but always clears '
        'cut-off copies', () {
      final plan = planSync(
        pair: _pair,
        remote: const [],
        local: [_file('gone.jpg', 1), _file('x.jpg$partFileSuffix', 1)],
      );
      expect(plan.deletions, isEmpty);
      expect(plan.leftovers.map((l) => l.path), ['x.jpg$partFileSuffix']);
    });
  });

  test('a file moved aside for a newer one is cleared only once that one is '
      'there', () {
    final plan = planSync(
      pair: _pair.copyWith(deleteMissing: true),
      remote: [_remote('a.jpg', 3), _remote('b.jpg', 3)],
      local: [
        _file('a.jpg$replacedFileSuffix', 1),
        _file('b.jpg$replacedFileSuffix', 1),
        _file('B.jpg', 3),
      ],
    );
    expect(plan.copies.map((c) => c.file.path), ['a.jpg']);
    expect(plan.leftovers.map((l) => l.path), ['b.jpg$replacedFileSuffix']);
    expect(plan.deletions, isEmpty);
  });

  group('collectRemoteFiles', () {
    test('puts sub-albums into folders, filters and pages', () async {
      final client = _AlbumClient(
        media: {
          'a': [
            for (var i = 0; i < syncPageSize; i++) _media('p$i.jpg'),
            _media('last.jpg'),
            _media('clip.mp4', type: MediaType.video),
          ],
          's': [_media('in sub.jpg')],
          't': [_media('deeper.jpg')],
        },
        subAlbums: {
          'a': [(id: 's', title: 'Day: 1')],
          's': [(id: 't', title: 'Evening')],
        },
      );
      final files = await collectRemoteFiles(
        client,
        _pair.copyWith(videos: false),
      );

      expect(files, hasLength(syncPageSize + 3));
      expect(files.map((f) => f.path), contains('last.jpg'));
      expect(files.map((f) => f.path), isNot(contains('clip.mp4')));
      expect(files.map((f) => f.path), contains('Day_ 1/in sub.jpg'));
      expect(files.map((f) => f.path), contains('Day_ 1/Evening/deeper.jpg'));
      // The second page starts with the first one's last file, to tell
      // whether the album changed in between.
      expect(client.pages, [
        ('a', 0),
        ('a', syncPageSize - 1),
        ('s', 0),
        ('t', 0),
      ]);
    });

    test('asks for the files in an order of its own', () {
      // Without one the server's database may change the order between two
      // pages, and a file that is skipped counts as gone from the server.
      expect(
        syncAlbumQuery,
        contains('order: {order_by: "id", order_direction: ASC}'),
      );
    });

    SyncMedia numbered(int i) => SyncMedia(
      id: '$i',
      title: 'p$i.jpg',
      type: MediaType.photo,
      url: '/api/photo/$i',
      size: 1,
    );

    test('a file removed on the server between two pages hides no other, so '
        'none is proposed for deletion', () async {
      final album = [for (var i = 0; i < syncPageSize + 100; i++) numbered(i)];
      final client = _AlbumClient(media: {'a': album});
      client.beforeAnswer = (request) {
        if (request == 2) album.removeAt(3);
      };

      final files = await collectRemoteFiles(client, _pair);

      expect(files.map((f) => f.path).toSet(), {
        for (final media in album) media.title,
      });
      final plan = planSync(
        pair: _pair.copyWith(deleteMissing: true),
        remote: files,
        local: [
          for (var i = 0; i < syncPageSize + 100; i++) _file('p$i.jpg', 1),
        ],
      );
      expect(plan.deletions.map((d) => d.path), ['p3.jpg']);
    });

    test('an album that never stops changing is an error, not a list with '
        'holes', () async {
      final album = [for (var i = 0; i < syncPageSize * 2; i++) numbered(i)];
      final client = _AlbumClient(media: {'a': album});
      client.beforeAnswer = (_) => album.removeAt(0);

      await expectLater(
        collectRemoteFiles(client, _pair),
        throwsA(
          isA<ApiException>().having(
            (e) => e.problem,
            'problem',
            ApiProblem.albumChanging,
          ),
        ),
      );
    });

    test('gives files that would share a path one each, the same whatever '
        'order they come in', () async {
      SyncMedia media(String id, String title) => SyncMedia(
        id: id,
        title: title,
        type: MediaType.photo,
        url: '/api/photo/$id',
        size: 1,
      );
      final all = [
        media('9', 'a:b.jpg'),
        media('10', 'a?b.jpg'),
        media('11', 'A_B.JPG'),
        // Already has the name the second would get.
        media('12', 'a_b (10).jpg'),
        // Listed twice, as when the album changes between two pages.
        media('9', 'a:b.jpg'),
      ];
      for (final order in [all, all.reversed.toList()]) {
        final files = await collectRemoteFiles(
          _AlbumClient(media: {'a': order}),
          _pair,
        );
        expect({for (final f in files) f.url: f.path}, {
          '/api/photo/9': 'a_b.jpg',
          '/api/photo/10': 'a_b (10) (10).jpg',
          '/api/photo/11': 'A_B (11).JPG',
          '/api/photo/12': 'a_b (10).jpg',
        });
        expect(files, hasLength(4));
      }
    });

    test('without sub-albums, reads only the album itself', () async {
      final client = _AlbumClient(
        media: {
          'a': [_media('top.jpg')],
          's': [_media('in sub.jpg')],
        },
        subAlbums: {
          'a': [(id: 's', title: 'Sub')],
        },
      );
      final files = await collectRemoteFiles(
        client,
        _pair.copyWith(subAlbums: false),
      );
      expect(files.map((f) => f.path), ['top.jpg']);
      expect(client.pages, [('a', 0)]);
    });
  });

  group('runSync', () {
    test('creates folders, copies, replaces, then deletes; a failing file '
        'does not stop the rest', () async {
      final local = LocalTree(
        rootId: 'root',
        entries: [_dir('sub'), _file('old.jpg', 9), _file('b.jpg', 1)],
      );
      final plan = planSync(
        pair: _pair.copyWith(deleteMissing: true),
        remote: [
          _remote('a.jpg', 3),
          _remote('b.jpg', 3),
          _remote('sub/c.jpg', 3),
          _remote('new/deep/d.jpg', 3),
          _remote('broken.jpg', 3),
        ],
        local: local.entries,
      );
      final folders = _MemoryFolders()..failWrites = {'broken.jpg'};
      final outcome = await runSync(
        plan: plan,
        pair: _pair,
        local: local,
        session: _session,
        fetcher: fetcher(),
        folders: folders,
        cancellation: DownloadCancellation(),
      );

      expect(folders.created, ['root/new', 'dir:new/deep']);
      expect(folders.written, [
        'root/a.jpg',
        'root/b.jpg replacing id:b.jpg',
        'id:sub/c.jpg',
        'dir:deep/d.jpg',
      ]);
      expect(folders.deleted, ['id:old.jpg']);
      expect(outcome.copied, 4);
      expect(outcome.deleted, 1);
      expect(outcome.failures.single.path, 'broken.jpg');
      expect(outcome.stoppedBy, isNull);
      // Every download is cleaned up after copying.
      expect(
        temp.listSync(recursive: true).whereType<File>(),
        isEmpty,
      );
    });

    test('a folder out of reach ends the run and says how far it got', () async {
      final plan = planSync(
        pair: _pair,
        remote: [_remote('a.jpg', 3), _remote('b.jpg', 3)],
        local: const [],
      );
      final folders = _LosingFolders();
      final outcome = await runSync(
        plan: plan,
        pair: _pair,
        local: const LocalTree(rootId: 'root', entries: []),
        session: _session,
        fetcher: fetcher(),
        folders: folders,
        cancellation: DownloadCancellation(),
      );
      expect(outcome.copied, 1);
      expect(outcome.stoppedBy, isA<FolderAccessLost>());
    });

    test('says when a cut-off copy could not be cleared', () async {
      final local = LocalTree(
        rootId: 'root',
        entries: [_file('x.jpg$partFileSuffix', 1)],
      );
      final outcome = await runSync(
        plan: planSync(pair: _pair, remote: const [], local: local.entries),
        pair: _pair,
        local: local,
        session: _session,
        fetcher: fetcher(),
        folders: _MemoryFolders()..failDeletes = {'id:x.jpg$partFileSuffix'},
        cancellation: DownloadCancellation(),
      );
      expect(outcome.failures.single.path, 'x.jpg$partFileSuffix');
      expect(outcome.stoppedBy, isNull);
    });

    /// A server whose name cannot be looked up for the first [failing]
    /// requests, counting the clients opened and the requests sent.
    ({MediaFileFetcher fetcher, List<int> clients, List<String> asked})
    flaky(int failing) {
      final clients = <int>[];
      final asked = <String>[];
      final fetcher = MediaFileFetcher(
        newClient: () {
          clients.add(clients.length);
          return MockClient.streaming((request, _) async {
            asked.add(request.url.path);
            if (asked.length <= failing) {
              throw const SocketException("Failed host lookup: 'host'");
            }
            return http.StreamedResponse(Stream.value(List.filled(3, 1)), 200);
          });
        },
        directory: () async => temp,
      );
      return (fetcher: fetcher, clients: clients, asked: asked);
    }

    Future<SyncOutcome> run(MediaFileFetcher fetcher, List<String> names) =>
        runSync(
          plan: planSync(
            pair: _pair,
            remote: [for (final name in names) _remote(name, 3)],
            local: const [],
          ),
          pair: _pair,
          local: const LocalTree(rootId: 'root', entries: []),
          session: _session,
          fetcher: fetcher,
          folders: _MemoryFolders(),
          cancellation: DownloadCancellation(),
          retryDelays: const [Duration.zero, Duration.zero],
        );

    test('the progress keeps step with the files, whatever sizes the server '
        'gave', () async {
      final local = LocalTree(rootId: 'root', entries: [_file('gone.jpg', 1)]);
      // The server says 1 byte for files it sends 3 of, and a deletion
      // moves no bytes at all.
      final plan = planSync(
        pair: _pair.copyWith(deleteMissing: true),
        remote: [_remote('a.jpg', 1), _remote('b.jpg', 1)],
        local: local.entries,
      );
      final seen = <SyncProgress>[];
      await runSync(
        plan: plan,
        pair: _pair,
        local: local,
        session: _session,
        fetcher: fetcher(),
        folders: _MemoryFolders(),
        cancellation: DownloadCancellation(),
        onProgress: seen.add,
      );

      for (final progress in seen) {
        expect(progress.bytesDone, lessThanOrEqualTo(progress.bytesTotal));
        // Never ahead of the count beside it by more than the file under way.
        expect(
          progress.fraction!,
          lessThanOrEqualTo((progress.filesDone + 1) / progress.filesTotal),
        );
      }
      // Two copies done, the deletion still to come: two thirds, not full.
      final beforeDeleting = seen.lastWhere((p) => p.current == 'gone.jpg');
      expect(beforeDeleting.fraction, closeTo(2 / 3, 1e-9));
      expect(seen.last.fraction, 1.0);
    });

    test('downloads every file over one client, looking the server up '
        'once', () async {
      final server = flaky(0);
      final outcome = await run(server.fetcher, ['a.jpg', 'b.jpg', 'c.jpg']);
      expect(outcome.copied, 3);
      expect(server.clients, hasLength(1));
    });

    test('tries a download the network broke off again', () async {
      final server = flaky(2);
      final outcome = await run(server.fetcher, ['a.jpg', 'b.jpg']);
      expect(outcome.copied, 2);
      expect(outcome.failures, isEmpty);
      expect(outcome.stoppedBy, isNull);
      expect(server.asked, hasLength(4));
    });

    /// Answers every file but those [stalls] picks, which time out.
    ({MediaFileFetcher fetcher, List<String> asked}) stalling(
      bool Function(String path) stalls,
    ) {
      final asked = <String>[];
      return (
        fetcher: MediaFileFetcher(
          newClient: () => MockClient.streaming((request, _) async {
            asked.add(request.url.path);
            if (stalls(request.url.path)) throw TimeoutException('stalled');
            return http.StreamedResponse(Stream.value([1, 1, 1]), 200);
          }),
          directory: () async => temp,
        ),
        asked: asked,
      );
    }

    test('a server that stops answering ends the run after a few files', () async {
      final server = stalling((_) => true);
      final outcome = await run(server.fetcher, [
        for (var i = 0; i < 20; i++) '$i.jpg',
      ]);
      expect(outcome.stoppedBy, isA<TimeoutException>());
      // Three tries each.
      expect(server.asked, hasLength(syncMaxBrokenOff * 3));
    });

    test('single files that stall do not keep the others back', () async {
      final server = stalling((path) => path.contains('bad'));
      final outcome = await run(server.fetcher, [
        'bad1.jpg', 'bad2.jpg', 'a.jpg', 'bad3.jpg', 'b.jpg', //
      ]);
      expect(outcome.stoppedBy, isNull);
      expect(outcome.copied, 2);
      expect(outcome.failures, hasLength(3));
    });

    test('a server out of reach after every try ends the run instead of '
        'failing each file', () async {
      final server = flaky(1000);
      final outcome = await run(server.fetcher, ['a.jpg', 'b.jpg', 'c.jpg']);
      expect(outcome.copied, 0);
      expect(outcome.failures, isEmpty);
      expect(outcome.stoppedBy, isA<SocketException>());
      // The first file, and the two new tries of it.
      expect(server.asked, hasLength(3));
    });
  });

  group('SyncRunScreen', () {
    Future<_MemoryFolders> open(
      WidgetTester tester, {
      required SyncPair pair,
      required _AlbumClient client,
      List<LocalEntry> local = const [],
      MediaFileFetcher? files,
      bool access = true,
    }) async {
      final folders = _MemoryFolders(entries: local)..access = access;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            // In the app the shell keeps the sign-in loaded; here nothing
            // else would, and the screen only reads it.
            sessionProvider.overrideWithValue(_session),
            clientProvider.overrideWithValue(client),
            syncFoldersProvider.overrideWithValue(folders),
            mediaFileFetcherProvider.overrideWithValue(files ?? fetcher()),
            screenAwakeProvider.overrideWithValue((_) async {}),
            syncPairsProvider.overrideWith(_SavedPairs.new),
          ],
          child: localizedApp(home: SyncRunScreen(pair: pair)),
        ),
      );
      await tester.runAsync(() => Future<void>.delayed(Duration.zero));
      await tester.pumpAndSettle();
      return folders;
    }

    testWidgets('shows what it would delete, and changes nothing before '
        'Start', (tester) async {
      final client = _AlbumClient(
        media: {
          'a': [_media('new.jpg'), _media('same.jpg')],
        },
      );
      final folders = await open(
        tester,
        pair: _pair.copyWith(deleteMissing: true),
        client: client,
        local: [_file('same.jpg', 'same.jpg'.length), _file('gone.jpg', 1)],
      );

      expect(find.text('To copy: 1 files, 7 B'), findsOneWidget);
      expect(find.text('Already on the phone: 1'), findsOneWidget);
      expect(
        find.text('To delete, as the server no longer has them: 1'),
        findsOneWidget,
      );
      expect(find.text('gone.jpg'), findsOneWidget);
      // Kept on screen, for a list of files to delete that runs long.
      expect(find.byType(Scrollbar), findsOneWidget);
      expect(folders.written, isEmpty);
      expect(folders.deleted, isEmpty);

      await tester.tap(find.text('Start'));
      await tester.pump();
      // Downloading writes real files, which only progresses in real time.
      for (var i = 0; i < 100 && folders.deleted.isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump();
      }
      await tester.pumpAndSettle();

      expect(folders.written, ['root/new.jpg']);
      expect(folders.deleted, ['id:gone.jpg']);
      expect(find.text('Done. Copied: 1, deleted: 1'), findsOneWidget);
    });

    testWidgets('says when everything is there already', (tester) async {
      final client = _AlbumClient(
        media: {
          'a': [_media('same.jpg')],
        },
      );
      await open(
        tester,
        pair: _pair,
        client: client,
        local: [_file('same.jpg', 'same.jpg'.length)],
      );
      expect(find.text('Everything is on the phone already.'), findsOneWidget);
      expect(find.text('Start'), findsNothing);
    });

    testWidgets('offers to pick the folder again when it is out of reach', (
      tester,
    ) async {
      final client = _AlbumClient(media: const {});
      await open(tester, pair: _pair, client: client, access: false);
      expect(
        find.text(
          'The folder on the phone can no longer be reached. Choose it again.',
        ),
        findsOneWidget,
      );
      expect(find.text('Choose folder'), findsOneWidget);
    });
  });

  group('removing a pair', () {
    Future<_HeldPairs> open(WidgetTester tester, Widget home) async {
      final held = _HeldPairs([_pair]);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            syncPairsProvider.overrideWith(() => held),
          ],
          child: localizedApp(home: home),
        ),
      );
      await tester.pumpAndSettle();
      return held;
    }

    Future<void> confirm(WidgetTester tester) async {
      expect(
        find.textContaining('Stop copying Trip to'),
        findsOneWidget,
      );
      await tester.tap(find.widgetWithText(TextButton, 'Remove'));
      await tester.pumpAndSettle();
    }

    testWidgets('from its form, which then closes', (tester) async {
      final held = await open(
        tester,
        Builder(
          builder: (context) => TextButton(
            onPressed: () => Navigator.of(context).push(
              MaterialPageRoute<void>(
                builder: (_) => SyncPairEditScreen(pair: _pair, isNew: false),
              ),
            ),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Remove'));
      await tester.pumpAndSettle();
      await confirm(tester);

      expect(held.removed, ['p1']);
      expect(find.byType(SyncPairEditScreen), findsNothing);
    });

    testWidgets('from the choice an album offers', (tester) async {
      final held = await open(
        tester,
        Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () => openAlbumSync(
              context,
              ref,
              albumId: _pair.albumId,
              albumTitle: _pair.albumTitle,
            ),
            child: const Text('open'),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Remove'));
      await tester.pumpAndSettle();
      await confirm(tester);

      expect(held.removed, ['p1']);
      // Nothing opened in its place.
      expect(find.byType(SyncRunScreen), findsNothing);
    });
  });

  for (final save in [true, false]) {
    final fate = save ? 'kept once saved' : 'given back when the form is left';
    testWidgets('a folder picked in the form is $fate', (tester) async {
      final folders = _MemoryFolders();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            sessionProvider.overrideWithValue(_session),
            settingsStoreProvider.overrideWithValue(_PairStore()),
            syncFoldersProvider.overrideWithValue(folders),
          ],
          child: localizedApp(
            home: Builder(
              builder: (context) => TextButton(
                onPressed: () => Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) =>
                        const SyncPairEditScreen(pair: _pair, isNew: true),
                  ),
                ),
                child: const Text('open'),
              ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.folder_outlined));
      await tester.pumpAndSettle();
      expect(find.text('New'), findsOneWidget);

      if (save) {
        await tester.drag(find.byType(ListView), const Offset(0, -600));
        await tester.pumpAndSettle();
        await tester.tap(find.text('Save'));
      } else {
        await tester.pageBack();
      }
      await tester.pumpAndSettle();
      expect(find.byType(SyncPairEditScreen), findsNothing);
      expect(folders.released, save ? isEmpty : ['content://tree/new']);
    });
  }

  group('leaving a screen while it waits', () {
    final navigator = GlobalKey<NavigatorState>();

    /// [screen] on top of a page that says "below", on top of the first one.
    Future<void> open(
      WidgetTester tester,
      Widget screen,
      List<Override> overrides,
    ) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: overrides,
          child: localizedApp(
            home: Navigator(
              key: navigator,
              onGenerateRoute: (_) => MaterialPageRoute<void>(
                builder: (_) => const Scaffold(body: Text('first')),
              ),
            ),
          ),
        ),
      );
      for (final page in [const Scaffold(body: Text('below')), screen]) {
        navigator.currentState!.push(
          MaterialPageRoute<void>(builder: (_) => page),
        );
      }
      // Not settled: a run that is reading shows a bar that never rests.
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
    }

    testWidgets('an album does not open the form afterwards', (tester) async {
      final gate = Completer<void>();
      await open(
        tester,
        Consumer(
          builder: (context, ref, _) => TextButton(
            onPressed: () =>
                openAlbumSync(context, ref, albumId: 'a', albumTitle: 'Trip'),
            child: const Text('copy'),
          ),
        ),
        [
          syncPairsProvider.overrideWith(() => _HeldPairs([], gate: gate)),
        ],
      );
      await tester.tap(find.text('copy'));
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      gate.complete();
      await tester.pumpAndSettle();
      expect(find.byType(SyncPairEditScreen), findsNothing);
      expect(find.text('below'), findsOneWidget);
    });

    testWidgets('a removed pair does not close the page below its form', (
      tester,
    ) async {
      final gate = Completer<void>();
      final held = _HeldPairs([_pair], removing: gate);
      await open(tester, const SyncPairEditScreen(pair: _pair, isNew: false), [
        syncPairsProvider.overrideWith(() => held),
      ]);
      await tester.tap(find.byTooltip('Remove'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Remove'));
      await tester.pumpAndSettle();
      navigator.currentState!.pop();
      await tester.pumpAndSettle();
      gate.complete();
      await tester.pumpAndSettle();
      expect(held.removed, ['p1']);
      expect(find.text('below'), findsOneWidget);
    });

    testWidgets('an expired sign-in is not shown on a run already left', (
      tester,
    ) async {
      final gate = Completer<void>();
      await open(tester, const SyncRunScreen(pair: _pair), [
        authProvider.overrideWith(() => _SlowExpiry(gate)),
        sessionProvider.overrideWithValue(_session),
        clientProvider.overrideWithValue(null),
        syncFoldersProvider.overrideWithValue(_MemoryFolders()),
        screenAwakeProvider.overrideWithValue((_) async {}),
        syncPairsProvider.overrideWith(_SavedPairs.new),
      ]);
      navigator.currentState!.pop();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      gate.complete();
      await tester.pump();
      expect(tester.takeException(), isNull);
    });
  });

  group('SyncPairsNotifier', () {
    test('a failed read is an error, not an empty list that the next save '
        'would store', () async {
      final store = _FlakyStore();
      final container = ProviderContainer(
        overrides: [
          authProvider.overrideWith(_FixedAuth.new),
          settingsStoreProvider.overrideWithValue(
            SettingsStore(storage: store),
          ),
          syncFoldersProvider.overrideWithValue(_MemoryFolders()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(authProvider.future);
      await container.read(syncPairsProvider.notifier).save(_pair);

      store.failReads = true;
      container.invalidate(syncPairsProvider);
      await expectLater(
        container.read(syncPairsProvider.future),
        throwsA(isA<StorageUnavailable>()),
      );

      store.failReads = false;
      container.invalidate(syncPairsProvider);
      await container
          .read(syncPairsProvider.notifier)
          .save(_pair.copyWithId('p2'));
      expect(
        (await container.read(syncPairsProvider.future)).map((p) => p.id),
        ['p2', 'p1'],
      );
    });

    test('a change that cannot be stored does not show, nor get stored with '
        'the next', () async {
      final store = _FlakyStore();
      final container = ProviderContainer(
        overrides: [
          authProvider.overrideWith(_FixedAuth.new),
          settingsStoreProvider.overrideWithValue(
            SettingsStore(storage: store),
          ),
          syncFoldersProvider.overrideWithValue(_MemoryFolders()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(authProvider.future);
      final notifier = container.read(syncPairsProvider.notifier);
      List<String> shown() => [
        for (final p in container.read(syncPairsProvider).requireValue) p.id,
      ];
      await notifier.save(_pair);

      store.failWrites = true;
      await expectLater(notifier.remove(_pair), throwsStateError);
      expect(shown(), ['p1']);

      // Two at once: neither may be built on the pairs before the other.
      store.failWrites = false;
      await Future.wait([
        notifier.save(_pair.copyWithId('p2')),
        notifier.save(_pair.copyWithId('p3')),
      ]);
      expect(shown(), ['p3', 'p2', 'p1']);
    });

    test('keeps pairs per account, newest first, and forgets them', () async {
      final container = ProviderContainer(
        overrides: [
          authProvider.overrideWith(_FixedAuth.new),
          syncFoldersProvider.overrideWithValue(_MemoryFolders()),
        ],
      );
      addTearDown(container.dispose);
      await container.read(authProvider.future);

      final notifier = container.read(syncPairsProvider.notifier);
      await container.read(syncPairsProvider.future);
      await notifier.save(_pair);
      await notifier.save(_pair.copyWith().copyWithId('p2'));
      await notifier.save(_pair.copyWith(nameFilter: 'edited'));

      container.invalidate(syncPairsProvider);
      final stored = await container.read(syncPairsProvider.future);
      expect(stored.map((p) => p.id), ['p2', 'p1']);
      expect(stored.last.nameFilter, 'edited');

      await notifier.remove(stored.first);
      container.invalidate(syncPairsProvider);
      expect(
        (await container.read(syncPairsProvider.future)).map((p) => p.id),
        ['p1'],
      );
    });
  });
}

extension on SyncPair {
  SyncPair copyWithId(String id) => SyncPair(
    id: id,
    albumId: albumId,
    albumTitle: albumTitle,
    folderUri: folderUri,
    folderLabel: folderLabel,
  );
}

/// Secure storage that can be made to fail, on reading or on writing.
class _FlakyStore extends Fake implements FlutterSecureStorage {
  final values = <String, String>{};
  bool failReads = false;
  bool failWrites = false;

  @override
  dynamic noSuchMethod(Invocation invocation) {
    final key = invocation.namedArguments[#key] as String;
    switch (invocation.memberName) {
      case #read:
        return failReads
            ? Future<String?>.error(StateError('keystore'))
            : Future<String?>.value(values[key]);
      case #write || #delete:
        if (failWrites) return Future<void>.error(StateError('keystore'));
        final value = invocation.namedArguments[#value] as String?;
        value == null ? values.remove(key) : values[key] = value;
        return Future<void>.value();
    }
    return super.noSuchMethod(invocation);
  }
}

/// Keeps the pairs without the real store's static queue, which a widget
/// test's fake time would leave hanging.
class _PairStore extends SettingsStore {
  List<Object?> pairs = const [];

  @override
  Future<List<Object?>> syncPairs(String serverId) async => pairs;

  @override
  Future<void> setSyncPairs(String serverId, List<Object?> pairs) async =>
      this.pairs = pairs;
}

/// Takes until [gate] completes to note that a sign-in expired.
class _SlowExpiry extends _FixedAuth {
  _SlowExpiry(this.gate);

  final Completer<void> gate;

  @override
  Future<void> sessionExpired(Session expired) => gate.future;
}

/// Pairs that are saved in memory only. The settings store queues its
/// writes in a static future, which a write left pending in a widget test's
/// fake time would hold up for every later test.
class _SavedPairs extends SyncPairsNotifier {
  final saved = <SyncPair>[];

  @override
  Future<List<SyncPair>> build() async => const [];

  @override
  Future<void> save(SyncPair pair) async => saved.add(pair);
}

/// Writes the first file, then loses the permission.
class _LosingFolders extends _MemoryFolders {
  @override
  Future<String> writeFile(
    String uri, {
    required String parentId,
    required String name,
    required String sourcePath,
    String? replaceId,
  }) async {
    if (written.isNotEmpty) throw const FolderAccessLost();
    return super.writeFile(
      uri,
      parentId: parentId,
      name: name,
      sourcePath: sourcePath,
      replaceId: replaceId,
    );
  }
}

/// Pairs held in memory that can be removed, recording which were.
class _HeldPairs extends SyncPairsNotifier {
  _HeldPairs(this.initial, {this.gate, this.removing});

  final List<SyncPair> initial;

  /// When set, the pairs are read, or one is removed, once this completes.
  final Completer<void>? gate;
  final Completer<void>? removing;
  final removed = <String>[];

  @override
  Future<List<SyncPair>> build() async {
    await gate?.future;
    return initial;
  }

  @override
  Future<void> remove(SyncPair pair) async {
    await removing?.future;
    removed.add(pair.id);
    state = AsyncData([for (final p in await future) if (p.id != pair.id) p]);
  }
}
