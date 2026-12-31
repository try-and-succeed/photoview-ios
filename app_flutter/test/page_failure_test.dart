import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/media_order.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/screens/album_screen.dart';
import 'package:photoview/screens/people_screen.dart';
import 'package:photoview/screens/review_screen.dart';
import 'package:photoview/screens/timeline_screen.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/library.dart';
import 'package:photoview/state/timeline.dart';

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

/// A library of [total] entries in every list, whose pages after the first
/// fail while [failing].
class _PagedClient extends PhotoviewClient {
  _PagedClient() : super(_session);

  static const total = 230;
  bool failing = true;
  int laterRequests = 0;

  List<T> _page<T>(int limit, int offset, T Function(int i) entry) {
    if (offset > 0) {
      laterRequests++;
      if (failing) {
        throw const ApiException(
          'timed out',
          problem: ApiProblem.unreachable,
          detail: 'timed out',
        );
      }
    }
    return [
      for (var i = offset; i < offset + limit && i < total; i++) entry(i),
    ];
  }

  MediaItem _media(int i) =>
      MediaItem(id: '$i', type: MediaType.photo, title: '$i.jpg');

  @override
  Future<List<TimelineMedia>> timeline({
    required int limit,
    required int offset,
    DateTime? fromDate,
  }) async => _page(
    limit,
    offset,
    (i) => TimelineMedia(
      media: _media(i),
      date: DateTime(2026, 5),
      albumId: 'a',
      albumTitle: 'Album',
    ),
  );

  @override
  Future<AlbumPage> album({
    required String albumId,
    required int limit,
    required int offset,
    MediaOrder order = MediaOrder.dateShotAscending,
  }) async => AlbumPage(
    title: 'Urlaub',
    media: _page(limit, offset, _media),
    subAlbums: const [],
  );

  @override
  Future<List<MediaItem>> mediaNeedingReview({
    required int limit,
    required int offset,
  }) async => _page(limit, offset, _media);

  @override
  Future<List<FaceGroup>> faceGroups({
    required int limit,
    required int offset,
    bool fewestFirst = false,
    bool withStatus = false,
  }) async =>
      _page(limit, offset, (i) => FaceGroup(id: '$i', imageFaceCount: 1));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  final screens = <String, (Widget, int Function(WidgetRef ref))>{
    'timeline': (
      const TimelineScreen(),
      (ref) => ref.read(timelineProvider).valueOrNull?.mediaCount ?? 0,
    ),
    'album': (
      const AlbumScreen(albumId: '7', title: 'Urlaub'),
      (ref) => ref.read(albumProvider('7')).valueOrNull?.media.length ?? 0,
    ),
    'review list': (
      const ReviewScreen(),
      (ref) => ref.read(reviewMediaProvider).valueOrNull?.media.length ?? 0,
    ),
    'people': (
      const PeopleScreen(),
      (ref) => ref.read(faceGroupsProvider).valueOrNull?.groups.length ?? 0,
    ),
  };

  for (final MapEntry(key: name, value: (screen, count)) in screens.entries) {
    testWidgets('$name: a page that fails leaves the list as it is, with a '
        'retry at its end', (tester) async {
      final client = _PagedClient();
      late WidgetRef ref;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith(_FixedAuth.new),
            clientProvider.overrideWithValue(client),
          ],
          child: localizedApp(
            home: Consumer(
              builder: (context, r, _) {
                ref = r;
                return screen;
              },
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      final first = count(ref);
      expect(first, greaterThan(0));

      ScrollPosition position() => tester
          .state<ScrollableState>(find.byType(Scrollable).first)
          .position;
      Future<void> toTheEnd() async {
        for (var i = 0; i < 4; i++) {
          position().jumpTo(position().maxScrollExtent);
          // Not settled: a list that loads shows a spinner without end.
          await tester.pump();
          await tester.pump(const Duration(milliseconds: 50));
        }
      }

      await toTheEnd();

      expect(count(ref), first, reason: 'what was loaded stays');
      expect(position().pixels, greaterThan(500), reason: 'and the place');
      expect(find.text('Retry'), findsOneWidget);
      expect(client.laterRequests, 1, reason: 'not asked again by itself');

      client.failing = false;
      await tester.ensureVisible(find.text('Retry'));
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();

      expect(count(ref), greaterThan(first), reason: 'goes on from there');
      expect(find.text('Retry'), findsNothing);
    });
  }
}
