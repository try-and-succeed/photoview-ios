import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/session.dart';

void main() {
  // A widget test for its clock: the minutes pass at once.
  testWidgets('starting a scan waits while the server goes through the '
      'folders, but not for ever', (tester) async {
    final client = http.runWithClient(
      () => PhotoviewClient(
        Session(
          endpoint: Uri.parse('http://host:8081/api/graphql'),
          token: 'tok',
          username: 'admin',
        ),
      ),
      () => MockClient((_) => Completer<http.Response>().future),
    );

    Object? failure;
    client.scanAlbum('7').then<void>((_) {}, onError: (Object e) => failure = e);

    await tester.pump(const Duration(minutes: 4));
    expect(failure, isNull);

    await tester.pump(const Duration(minutes: 2));
    expect(
      failure,
      isA<ApiException>().having((e) => e.problem, 'problem', ApiProblem.timeout),
    );
  });
}
