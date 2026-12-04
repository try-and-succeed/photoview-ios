import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/session.dart';

// A file of its own, apart from the album list's widget tests: once a file
// declares a `testWidgets`, the test binding answers every real HTTP request
// with an empty 400, and the fake server below is never reached.

/// Answers every query with [album], as the server's `album` field.
Future<HttpServer> _serveAlbum(Map<String, dynamic> album) async {
  final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  server.listen((request) async {
    await utf8.decoder.bind(request).join();
    request.response
      ..statusCode = HttpStatus.ok
      ..headers.contentType = ContentType.json
      ..write(
        jsonEncode({
          'data': {
            // The client asks for the type everywhere, as its cache needs
            // it, and the real server always sends it.
            '__typename': 'Query',
            'album': {'__typename': 'Album', ...album},
          },
        }),
      );
    await request.response.close();
  });
  return server;
}

PhotoviewClient _clientFor(HttpServer server) => PhotoviewClient(
  Session(
    endpoint: Uri.parse('http://127.0.0.1:${server.port}/api/graphql'),
    token: 'tok',
    username: 'admin',
  ),
);

void main() {
  test('is the parent when the album\'s path holds it', () async {
    final server = await _serveAlbum({
      'id': '11',
      'parentAlbum': {'__typename': 'Album', 'id': '1', 'title': 'photos'},
      'path': [
        {'__typename': 'Album', 'id': '1'},
      ],
    });
    addTearDown(() => server.close(force: true));

    final root = await _clientFor(server).ownedParentAlbum('11');

    expect(root?.id, '1');
    expect(root?.title, 'photos');
  });

  test('is null for a parent the user does not own', () async {
    // The server answers `parentAlbum` for anyone, but leaves an album the
    // user does not own out of `path`.
    final server = await _serveAlbum({
      'id': '11',
      'parentAlbum': {'__typename': 'Album', 'id': '1', 'title': 'shared'},
      'path': <Object>[],
    });
    addTearDown(() => server.close(force: true));

    expect(await _clientFor(server).ownedParentAlbum('11'), isNull);
  });

  test('is null for an album at the top of the disk', () async {
    final server = await _serveAlbum({
      'id': '11',
      'parentAlbum': null,
      'path': <Object>[],
    });
    addTearDown(() => server.close(force: true));

    expect(await _clientFor(server).ownedParentAlbum('11'), isNull);
  });
}
