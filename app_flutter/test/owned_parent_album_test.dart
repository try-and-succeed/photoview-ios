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
  test('is the one album the path holds', () async {
    // As a real server answers for a year album under the root path: the
    // root as the album's only owned ancestor. (`parentAlbum` comes back
    // null from it here, which is why it is not asked for.)
    final server = await _serveAlbum({
      'id': '5888',
      'path': [
        {'__typename': 'Album', 'id': '5886', 'title': 'Papa'},
      ],
    });
    addTearDown(() => server.close(force: true));

    final root = await _clientFor(server).ownedParentAlbum('5888');

    expect(root?.id, '5886');
    expect(root?.title, 'Papa');
  });

  test('is null for a parent the user does not own, or none', () async {
    // The server leaves an album the user does not own out of `path`.
    final server = await _serveAlbum({'id': '11', 'path': <Object>[]});
    addTearDown(() => server.close(force: true));

    expect(await _clientFor(server).ownedParentAlbum('11'), isNull);
  });

  test('is null for an album further down', () async {
    final server = await _serveAlbum({
      'id': '111',
      'path': [
        {'__typename': 'Album', 'id': '11', 'title': '2025'},
        {'__typename': 'Album', 'id': '1', 'title': 'photos'},
      ],
    });
    addTearDown(() => server.close(force: true));

    expect(await _clientFor(server).ownedParentAlbum('111'), isNull);
  });
}
