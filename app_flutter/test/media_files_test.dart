import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/media_files.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';

final _session = Session(
  endpoint: Uri.parse('http://host:8081/api/graphql'),
  token: 'secret-token',
  username: 'admin',
);

MediaDownload _download(String title, String url) =>
    MediaDownload(title: title, url: url, width: 1, height: 1, fileSize: 1);

void main() {
  late Directory temp;

  setUp(() => temp = Directory.systemTemp.createTempSync('media_files_test'));
  tearDown(() => temp.deleteSync(recursive: true));

  MediaFileFetcher fetcherWith(MockClientStreamHandler handler) =>
      MediaFileFetcher(
        newClient: () => MockClient.streaming(handler),
        directory: () async => temp,
      );

  http.StreamedResponse respond(int status, List<List<int>> chunks) =>
      http.StreamedResponse(Stream.fromIterable(chunks), status);

  group('MediaFileFetcher.fetch', () {
    test('streams the file through the signed-in session', () async {
      late http.BaseRequest seen;
      final fetcher = fetcherWith((request, _) async {
        seen = request;
        return respond(200, [
          [1, 2, 3],
          [4, 5],
        ]);
      });

      final file = await fetcher.fetch(
        _session,
        '/api/photo/a_XYZ.jpg',
        fileName: 'a.jpg',
      );

      expect(file.readAsBytesSync(), [1, 2, 3, 4, 5]);
      expect(file.path, endsWith('a.jpg'));
      expect(seen.url.toString(), 'http://host:8081/api/photo/a_XYZ.jpg');
      expect(seen.headers['Cookie'], 'auth-token=secret-token');
    });

    test('an expired sign-in is reported as such', () async {
      final fetcher = fetcherWith((_, _) async => respond(401, []));

      await expectLater(
        fetcher.fetch(_session, '/a.jpg', fileName: 'a.jpg'),
        throwsA(isA<UnauthorizedException>()),
      );
    });

    test('a refused file is a refusal, not a rejected sign-in', () async {
      final fetcher = fetcherWith((_, _) async => respond(403, []));

      await expectLater(
        fetcher.fetch(_session, '/a.jpg', fileName: 'a.jpg'),
        throwsA(isA<PermissionDeniedException>()),
      );
    });

    test('an error says what the server said, and writes nothing', () async {
      // Measured: the album download answers an album without matching media
      // with HTTP 400 and the plain text "no media found". Saving that as the
      // photo is exactly what the web version used to do.
      final fetcher = fetcherWith(
        (_, _) async => respond(400, [utf8.encode('no media found\n')]),
      );

      await expectLater(
        fetcher.fetch(_session, '/a.jpg', fileName: 'a.jpg'),
        throwsA(
          isA<ApiException>()
              .having(
                (e) => e.message,
                'message',
                allOf(contains('400'), contains('no media found')),
              )
              .having((e) => e.problem, 'problem', ApiProblem.httpStatus)
              .having((e) => e.detail, 'detail', '400: no media found'),
        ),
      );
      expect(
        temp.listSync(recursive: true).whereType<File>(),
        isEmpty,
        reason: 'no file for an error response',
      );
    });

    test('two transfers of the same name do not share a file', () async {
      // A shared file stays in the cache while the receiving app reads it;
      // saving the same photo next must not write over it or delete it.
      var calls = 0;
      final fetcher = fetcherWith((_, _) async {
        calls++;
        return respond(200, [
          List.filled(4, calls),
        ]);
      });

      final shared = await fetcher.fetch(_session, '/a.jpg', fileName: 'a.jpg');
      final saved = await fetcher.fetch(_session, '/a.jpg', fileName: 'a.jpg');

      expect(saved.path, isNot(shared.path));
      expect(saved.path, endsWith('a.jpg'), reason: 'the name is kept');
      expect(shared.readAsBytesSync(), [1, 1, 1, 1]);

      await discardDownload(saved);
      expect(shared.existsSync(), isTrue, reason: 'discarding one leaves the other');
      expect(saved.parent.existsSync(), isFalse, reason: 'its directory goes too');
    });

    test('a transfer that breaks off leaves no partial file behind', () async {
      final fetcher = fetcherWith((_, _) async {
        final controller = StreamController<List<int>>();
        controller
          ..add([1, 2, 3])
          ..addError(const SocketException('connection reset'))
          ..close();
        return http.StreamedResponse(controller.stream, 200);
      });

      await expectLater(
        fetcher.fetch(_session, '/a.jpg', fileName: 'a.jpg'),
        throwsA(isA<SocketException>()),
      );
      expect(temp.listSync(recursive: true).whereType<File>(), isEmpty);
    });
  });

  group('MediaFileFetcher.fetch progress and cancelling', () {
    test('reports the bytes received so far', () async {
      final progress = <int>[];
      final fetcher = fetcherWith(
        (_, _) async => respond(200, [
          List.filled(1000, 0),
          List.filled(500, 0),
        ]),
      );

      await fetcher.fetch(
        _session,
        '/api/download/album/4/original',
        fileName: 'Screenshots.zip',
        onProgress: progress.add,
      );

      expect(progress, [1000, 1500]);
    });

    test('cancelling mid-transfer stops it and leaves no file', () async {
      final body = StreamController<List<int>>();
      final cancellation = DownloadCancellation();
      final fetcher = fetcherWith(
        (_, _) async => http.StreamedResponse(body.stream, 200),
      );

      final download = fetcher.fetch(
        _session,
        '/api/download/album/4/original',
        fileName: 'Screenshots.zip',
        cancellation: cancellation,
        onProgress: (received) {
          // Stop after the first chunk, with the server still sending.
          if (received >= 3) cancellation.cancel();
        },
      );
      body.add([1, 2, 3]);

      // The body stream is never closed: the download must end on its own.
      await expectLater(download, throwsA(isA<DownloadCancelledException>()));
      expect(temp.listSync(recursive: true).whereType<File>(), isEmpty);
      await body.close();
    });

    test('a download cancelled before it starts asks nothing', () async {
      var asked = false;
      final fetcher = fetcherWith((_, _) async {
        asked = true;
        return respond(200, []);
      });

      await expectLater(
        fetcher.fetch(
          _session,
          '/a.zip',
          fileName: 'a.zip',
          cancellation: DownloadCancellation()..cancel(),
        ),
        throwsA(isA<DownloadCancelledException>()),
      );
      expect(asked, isFalse);
    });
  });

  group('discardDownload', () {
    test('removes only the file when it is not in a transfer directory', () async {
      // A wrong path must never take a whole folder with it.
      final file = File('${temp.path}/unrelated.jpg')..writeAsBytesSync([1]);
      final neighbour = File('${temp.path}/keep.jpg')..writeAsBytesSync([2]);

      await discardDownload(file);

      expect(file.existsSync(), isFalse);
      expect(neighbour.existsSync(), isTrue);
      expect(temp.existsSync(), isTrue);
    });
  });

  group('album download', () {
    test('asks for the originals of the album', () {
      expect(albumDownloadPath('4'), '/api/download/album/4/original');
    });

    test('an id cannot change the path', () {
      expect(albumDownloadPath('4/../1'), '/api/download/album/4%2F..%2F1/original');
    });

    // The smallest complete ZIP: an end record and nothing before it.
    final endRecord = [0x50, 0x4B, 5, 6, ...List.filled(18, 0)];

    Future<File> download(List<int> bytes) =>
        fetcherWith((_, _) async => respond(200, [bytes])).fetchAlbumZip(
          _session,
          albumId: '4',
          fileName: 'Rom.zip',
        );

    test('takes a complete ZIP, with a comment at its end or without', () async {
      final plain = [80, 75, 3, 4, 1, 2, 3, ...endRecord];
      expect((await download(plain)).readAsBytesSync(), plain);

      final commented = [...plain]..[plain.length - 2] = 2;
      expect(
        (await download([...commented, 104, 105])).lengthSync(),
        plain.length + 2,
      );
    });

    test('refuses a ZIP the server broke off, and keeps nothing of it', () async {
      // An original the server cannot read ends the archive partway, after it
      // has already answered 200: the error text follows and the end record
      // is never written.
      for (final bytes in [
        [80, 75, 3, 4, 1, 2, 3, ...utf8.encode('internal server error')],
        <int>[],
        // An end record that is not at the end, as of a ZIP inside the album.
        [80, 75, 3, 4, ...endRecord, ...utf8.encode('internal server error')],
      ]) {
        await expectLater(
          download(bytes),
          throwsA(
            isA<ApiException>().having(
              (e) => e.problem,
              'problem',
              ApiProblem.archiveBroken,
            ),
          ),
        );
      }
      expect(temp.listSync(recursive: true).whereType<File>(), isEmpty);
    });

    test('names the ZIP after the album', () {
      expect(albumZipFileName('Screenshots'), 'Screenshots.zip');
      expect(albumZipFileName('Urlaub 2024/Rom'), 'Urlaub 2024_Rom.zip');
      expect(albumZipFileName(''), 'album.zip');
    });
  });

  group('downloadFileName', () {
    test('the original keeps its name in the library', () {
      // Not the storage name with its random suffix.
      expect(
        downloadFileName(
          'screenshots_01.jpg',
          _download('Original', '/api/photo/screenshots_01_PBXdCHRa.jpg'),
        ),
        'screenshots_01.jpg',
      );
    });

    test('the extension follows the file actually served', () {
      expect(
        downloadFileName('IMG_0001.HEIC', _download('High-res', '/api/photo/x.jpg')),
        'IMG_0001_high-res.jpg',
      );
      expect(
        downloadFileName('holiday', _download('Original', '/api/photo/holiday_Q.jpg')),
        'holiday.jpg',
      );
      expect(
        downloadFileName('IMG.PNG', _download('Original', '/api/photo/img.jpg')),
        'IMG.jpg',
      );
    });

    test('other renditions name their purpose, so they do not overwrite it', () {
      expect(
        downloadFileName(
          'screenshots_01.jpg',
          _download('Small', '/api/photo/thumbnail_screenshots_01_jpg_xD.jpg'),
        ),
        'screenshots_01_small.jpg',
      );
    });

    test('a title cannot turn the name into a path', () {
      final name = downloadFileName(
        '../../etc/passwd.jpg',
        _download('Original', '/api/photo/p.jpg'),
      );

      expect(name, isNot(contains('/')));
      expect(name, isNot(startsWith('.')));
      expect(name, endsWith('.jpg'));
    });

    test('an empty title still gives a usable name', () {
      expect(downloadFileName('', _download('Original', '/api/photo/p.jpg')), 'photo.jpg');
    });
  });
}
