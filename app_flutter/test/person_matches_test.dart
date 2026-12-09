import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/capabilities.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/screens/person_matches_screen.dart';
import 'package:photoview/screens/person_screen.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/capabilities.dart';
import 'package:photoview/state/library.dart';
import 'package:photoview/widgets/fullscreen_gallery.dart';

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

const _regina = FaceGroup(id: '7', label: 'Regina', imageFaceCount: 3);

MergeFace _face(String id, String group, String media) => MergeFace(
  id: id,
  groupId: group,
  rectangle: const FaceRectangle(minX: 0.1, maxX: 0.3, minY: 0.1, maxY: 0.4),
  mediaId: media,
);

/// Answers as a server with [unlabeled] unnamed groups, of which those in
/// [matches] hold faces that look like the person, and records what the
/// screens send.
class _MatchClient extends PhotoviewClient {
  _MatchClient({
    required this.photos,
    this.unlabeled = const [],
    this.matches = const {},
  }) : super(_session);

  final List<PersonPhoto> photos;
  final List<String> unlabeled;
  final Map<String, List<MergeFace>> matches;

  /// Who is on each photo, as the gallery and the check after it read it.
  final onPhoto = <String, List<PhotoFace>>{};
  bool failFaces = false;

  @override
  Future<List<PhotoFace>> mediaFaces(
    String mediaId, {
    bool withStatus = false,
  }) async {
    if (failFaces) throw const ApiException('offline');
    return onPhoto[mediaId] ?? const [];
  }

  /// The candidate groups of each comparison, in order.
  final comparisons = <List<String>>[];
  final moves = <({List<String> ids, String to})>[];

  @override
  Future<List<PersonPhoto>> personPhotos(
    String faceGroupId, {
    bool withStatus = false,
  }) async => photos;

  @override
  Future<List<String>> unlabeledFaceGroupIds() async => unlabeled;

  @override
  Future<List<MergeFace>> facesMatching(
    String personId,
    List<String> candidateGroupIds,
  ) async {
    comparisons.add(candidateGroupIds);
    return [for (final id in candidateGroupIds) ...?matches[id]];
  }

  @override
  Future<String?> moveImageFaces(
    List<String> imageFaceIds,
    String destinationFaceGroupId,
  ) async {
    moves.add((ids: imageFaceIds, to: destinationFaceGroupId));
    return 'Regina';
  }

  @override
  Future<List<MediaItem>> mediaNeedingReview({
    required int limit,
    required int offset,
  }) async => const [];

  @override
  Future<List<FaceGroup>> faceGroups({
    required int limit,
    required int offset,
    bool fewestFirst = false,
    bool withStatus = false,
  }) async => offset == 0 ? const [_regina] : const [];
}

PersonPhoto _photo(String mediaId, {bool verified = false}) => PersonPhoto(
  media: MediaItem(id: mediaId, type: MediaType.photo, title: '$mediaId.jpg'),
  faceIds: ['f$mediaId'],
  verified: verified,
);

Future<void> _openMatches(WidgetTester tester, _MatchClient client) async {
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        authProvider.overrideWith(_FixedAuth.new),
        clientProvider.overrideWithValue(client),
        serverCapabilitiesProvider.overrideWith(
          (ref) async => ServerCapabilities({
            Capability.faceVerification: CapabilityState.supported,
            Capability.faceNeedsReview: CapabilityState.supported,
          }),
        ),
      ],
      child: localizedApp(home: const PersonScreen(faceGroup: _regina)),
    ),
  );
  await tester.pumpAndSettle();
  await tester.tap(find.byTooltip('Show menu'));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Find matching unnamed faces'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('compares every unnamed group but the person, in portions, and '
      'shows one face per photo', (tester) async {
    final unlabeled = [
      for (var i = 0; i < faceMatchPortion + 5; i++) 'u$i',
    ]..insert(3, '7');
    final client = _MatchClient(
      photos: [_photo('1', verified: true)],
      unlabeled: unlabeled,
      matches: {
        'u0': [_face('100', 'u0', 'm1')],
        // In the second portion, on the same photo as the first face.
        'u${faceMatchPortion + 2}': [
          _face('101', 'u${faceMatchPortion + 2}', 'm1'),
          _face('102', 'u${faceMatchPortion + 2}', 'm2'),
        ],
      },
    );
    await _openMatches(tester, client);

    expect(client.comparisons, hasLength(2));
    expect(client.comparisons.expand((c) => c), isNot(contains('7')));
    expect(client.comparisons.first, hasLength(faceMatchPortion));
    expect(client.comparisons.last, hasLength(5));
    expect(find.byType(PersonMatchesScreen), findsOneWidget);
    expect(find.text('Assign to Regina: 2'), findsOneWidget);
  });

  testWidgets('assigns the ticked faces and leaves out the tapped one', (
    tester,
  ) async {
    final client = _MatchClient(
      photos: [_photo('1', verified: true)],
      unlabeled: ['u1', 'u2'],
      matches: {
        'u1': [_face('100', 'u1', 'm1')],
        'u2': [_face('200', 'u2', 'm2')],
      },
    );
    await _openMatches(tester, client);

    await tester.tap(find.bySemanticsLabel('Face to assign').first);
    await tester.pumpAndSettle();
    expect(find.text('Assign to Regina: 1'), findsOneWidget);

    await tester.tap(find.text('Assign to Regina: 1'));
    await tester.pumpAndSettle();

    expect(client.moves, hasLength(1));
    expect(client.moves.single.ids, ['200']);
    expect(client.moves.single.to, '7');
    expect(find.text('Faces assigned to Regina: 1'), findsOneWidget);
    // The face left out stays to be assigned later.
    expect(find.text('Assign to Regina: 0'), findsOneWidget);
  });

  group('after looking at a photo', () {
    PhotoFace on(FaceGroup group, {bool verified = false}) => PhotoFace(
      id: '100',
      rectangle: const FaceRectangle(
        minX: 0.1,
        maxX: 0.3,
        minY: 0.1,
        maxY: 0.4,
      ),
      group: group,
      verified: verified,
    );
    const unnamed = FaceGroup(id: 'u1');

    /// Holds the first of three faces, two of them in one group, and changes
    /// the photo to [then] before coming back.
    Future<_MatchClient> look(WidgetTester tester, PhotoFace? then) async {
      final client = _MatchClient(
        photos: [_photo('1', verified: true)],
        unlabeled: ['u1', 'u2'],
        matches: {
          'u1': [_face('100', 'u1', 'm1'), _face('101', 'u1', 'm3')],
          'u2': [_face('200', 'u2', 'm2')],
        },
      )..onPhoto['m1'] = [on(unnamed)];
      await _openMatches(tester, client);
      expect(find.text('Assign to Regina: 3'), findsOneWidget);

      await tester.longPress(find.bySemanticsLabel('Face to assign').first);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final gallery = tester.element(find.byType(FullscreenGallery));
      if (then == null) {
        client.failFaces = true;
      } else {
        client.onPhoto['m1'] = [then];
      }
      // What every change to a face in the gallery does.
      ProviderScope.containerOf(gallery).invalidate(mediaFacesProvider);
      Navigator.of(gallery).pop();
      await tester.pumpAndSettle();
      return client;
    }

    testWidgets('a face only looked at stays', (tester) async {
      await look(tester, on(unnamed));
      expect(find.text('Assign to Regina: 3'), findsOneWidget);
    });

    testWidgets('a face assigned to somebody else is not assigned again', (
      tester,
    ) async {
      final client = await look(
        tester,
        on(const FaceGroup(id: '8', label: 'Henrik'), verified: true),
      );
      await tester.tap(find.text('Assign to Regina: 2'));
      await tester.pumpAndSettle();
      expect(client.moves.single.ids, ['101', '200']);
    });

    testWidgets('a group that got a name leaves with all its faces', (
      tester,
    ) async {
      await look(tester, on(const FaceGroup(id: 'u1', label: 'Henrik')));
      expect(find.text('Assign to Regina: 1'), findsOneWidget);
    });

    testWidgets('a face that cannot be checked is left out, not removed', (
      tester,
    ) async {
      await look(tester, null);
      expect(find.text('Assign to Regina: 2'), findsOneWidget);
      expect(find.bySemanticsLabel('Face to assign'), findsNWidgets(2));
    });
  });

  testWidgets('says so when nothing looks like the person', (tester) async {
    final client = _MatchClient(
      photos: [_photo('1', verified: true)],
      unlabeled: ['u1'],
    );
    await _openMatches(tester, client);

    expect(find.text('No unnamed face looks like Regina.'), findsOneWidget);
    expect(find.byType(FilledButton), findsNothing);
  });

  testWidgets('one confirmed face of two on a photo is enough to search', (
    tester,
  ) async {
    final client = _MatchClient(
      photos: personPhotosFrom({
        'imageFaces': [
          for (final verified in [true, false])
            {
              'id': verified ? 1 : 2,
              'verified': verified,
              'media': {'id': 'm1', 'type': 'Photo', 'title': 'm1.jpg'},
            },
        ],
      }),
      unlabeled: ['u1'],
    );
    expect(client.photos.single.verified, isFalse);
    await _openMatches(tester, client);
    expect(client.comparisons, hasLength(1));
  });

  testWidgets('without a confirmed face it does not search at all', (
    tester,
  ) async {
    final client = _MatchClient(photos: [_photo('1')], unlabeled: ['u1']);
    await _openMatches(tester, client);

    expect(client.comparisons, isEmpty);
    expect(
      find.text(
        'Only confirmed faces of Regina are compared, and there are none '
        'yet. Confirm some of the photos first.',
      ),
      findsOneWidget,
    );
  });

  test('faceMatchesFrom keeps the faces going to the person, one per photo', () {
    final faces = faceMatchesFrom({
      'changes': [
        {
          'imageFace': {
            'id': 1,
            'media': {'id': 'm1'},
          },
          'from': {'id': 'u1'},
          'to': {'id': '7'},
        },
        {
          'imageFace': {
            'id': 2,
            'media': {'id': 'm2'},
          },
          'from': {'id': 'u2'},
          'to': {'id': '9'},
        },
        {
          'imageFace': {
            'id': 3,
            'media': {'id': 'm1'},
          },
          'from': {'id': 'u3'},
          'to': {'id': '7'},
        },
        {
          'imageFace': {
            'id': 4,
            'media': {'id': 'm4'},
          },
          'from': {'id': 'u4'},
          'to': null,
        },
      ],
    }, '7');

    expect(faces.map((f) => f.id), ['1']);
    expect(faces.single.groupId, 'u1');
    expect(faces.single.mediaId, 'm1');
    expect(faceMatchesFrom(null, '7'), isEmpty);
  });
}
