import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/capabilities.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/screens/albums_screen.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/capabilities.dart';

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

/// A library of two albums under a root album that may or may not be the
/// user's, and a record of every scan asked for.
class _LibraryClient extends PhotoviewClient {
  _LibraryClient({required this.root}) : super(_session);

  final AlbumRef? root;
  final scans = <({String albumId, bool onlyNew})>[];
  final parentsAskedFor = <String>[];

  /// When set, a scan is answered only once this completes — the server
  /// still walking the folders.
  Completer<void>? walk;

  /// When set, the root album is named only once this completes.
  Completer<void>? parent;

  /// When set, a scan fails once [walk] completes.
  Object? scanError;

  /// Jobs the queue shows, filled in when a held scan is answered.
  List<ScannerJob> queue = const [];

  @override
  Future<List<ScannerJob>> scannerQueue() async => queue;

  @override
  Future<List<AlbumItem>> myAlbums() async => const [
    AlbumItem(id: '11', title: '2025'),
    AlbumItem(id: '12', title: '2026'),
  ];

  @override
  Future<AlbumRef?> ownedParentAlbum(String albumId) async {
    parentsAskedFor.add(albumId);
    await parent?.future;
    return root;
  }

  @override
  Future<String?> scanAlbum(
    String albumId, {
    bool onlyNewSubAlbums = false,
  }) async {
    scans.add((albumId: albumId, onlyNew: onlyNewSubAlbums));
    await walk?.future;
    if (scanError case final error?) throw error;
    return 'Scanner started';
  }
}

void main() {
  group('the album list', () {
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    Future<_LibraryClient> open(
      WidgetTester tester, {
      required AlbumRef? root,
      bool scanner = true,
      bool onlyNew = true,
    }) async {
      final client = _LibraryClient(root: root);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            authProvider.overrideWith(_FixedAuth.new),
            clientProvider.overrideWithValue(client),
            serverCapabilitiesProvider.overrideWith(
              (ref) async => ServerCapabilities({
                Capability.scanner: scanner
                    ? CapabilityState.supported
                    : CapabilityState.unsupported,
                Capability.scanAlbumNewSubAlbums: onlyNew
                    ? CapabilityState.supported
                    : CapabilityState.unsupported,
              }),
            ),
          ],
          child: localizedApp(home: const AlbumsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      return client;
    }

    final scanRoot = find.byTooltip('Scan the top level');
    final scanRootNew = find.byTooltip(
      'Take in only new folders at the top level',
    );
    const root = AlbumRef(id: '1', title: 'photos');

    testWidgets('scans the root album it leaves out, after asking', (
      tester,
    ) async {
      final client = await open(tester, root: root);

      expect(client.parentsAskedFor, ['11']);
      await tester.tap(scanRoot);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Everything'));
      await tester.pumpAndSettle();

      expect(client.scans, [(albumId: '1', onlyNew: false)]);
    });

    testWidgets('takes in the new folders at the top in one tap', (
      tester,
    ) async {
      final client = await open(tester, root: root);

      await tester.tap(scanRootNew);
      await tester.pumpAndSettle();

      // No choice in between: the scan of everything is a tap on the other
      // button away, not a slip of the finger in this one.
      expect(find.text('Everything'), findsNothing);
      expect(client.scans, [(albumId: '1', onlyNew: true)]);
      expect(
        find.text('Scanning this album and its new folders.'),
        findsOneWidget,
      );
    });

    testWidgets('says the server is finding folders until it answers', (
      tester,
    ) async {
      final client = await open(tester, root: root)..walk = Completer();
      const finding = 'The server is finding the folders to scan…';

      await tester.tap(scanRootNew);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      // At once, before any answer: the walk of a whole library takes
      // minutes, and a tap with nothing to show for it gets tapped again.
      expect(find.text(finding), findsOneWidget);

      // Still there long after an ordinary message would have gone.
      await tester.pump(const Duration(seconds: 30));
      expect(find.text(finding), findsOneWidget);

      // The scanner says so too, instead of claiming it is idle while its
      // queue is still empty.
      await tester.tap(find.text('Show'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(
        find.descendant(
          of: find.byType(ListView),
          matching: find.text(finding),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('The scanner is idle.'), findsNothing);

      client.queue = const [
        ScannerJob(
          albumId: '13',
          albumTitle: 'new folder',
          status: ScannerJobStatus.queued,
        ),
      ];
      client.walk!.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));

      expect(find.text(finding), findsNothing);
      expect(find.text('new folder'), findsOneWidget);
      expect(
        find.text('Scanning this album and its new folders.'),
        findsOneWidget,
      );
    });

    testWidgets('says that a scan failed after its message was closed', (
      tester,
    ) async {
      final client = await open(tester, root: root)
        ..walk = Completer()
        ..scanError = const ApiException('disk gone');
      await tester.tap(scanRootNew);
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.tap(find.text('Show'));
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));

      client.walk!.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(tester.takeException(), isNull);
      expect(find.textContaining('disk gone'), findsOneWidget);
    });

    testWidgets("never offers another server's root album", (tester) async {
      final current = StateProvider<PhotoviewClient?>(
        (ref) => _LibraryClient(root: root),
      );
      final container = ProviderContainer(
        overrides: [
          authProvider.overrideWith(_FixedAuth.new),
          clientProvider.overrideWith((ref) => ref.watch(current)),
          serverCapabilitiesProvider.overrideWith(
            (ref) async => ServerCapabilities({
              Capability.scanner: CapabilityState.supported,
              Capability.scanAlbumNewSubAlbums: CapabilityState.supported,
            }),
          ),
        ],
      );
      addTearDown(container.dispose);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: localizedApp(home: const AlbumsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      expect(scanRoot, findsOneWidget);

      // The other server has not said yet which album is its root.
      final asking = Completer<void>();
      container.read(current.notifier).state = _LibraryClient(
        root: const AlbumRef(id: '99', title: 'other'),
      )..parent = asking;
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(scanRoot, findsNothing);
      expect(scanRootNew, findsNothing);

      asking.complete();
      await tester.pumpAndSettle();
      expect(scanRoot, findsOneWidget);
    });

    testWidgets('a server without the quick scan has only the full one', (
      tester,
    ) async {
      await open(tester, root: root, onlyNew: false);

      expect(scanRootNew, findsNothing);
      expect(scanRoot, findsOneWidget);
    });

    testWidgets('offers nothing when the listed albums are the roots', (
      tester,
    ) async {
      await open(tester, root: null);

      expect(scanRoot, findsNothing);
      expect(scanRootNew, findsNothing);
    });

    testWidgets('offers nothing on a server without the scanner', (
      tester,
    ) async {
      final client = await open(tester, root: root, scanner: false);

      expect(scanRoot, findsNothing);
      expect(scanRootNew, findsNothing);
      expect(client.parentsAskedFor, isEmpty);
    });
  });
}
