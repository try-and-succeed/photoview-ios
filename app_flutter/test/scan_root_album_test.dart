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

  @override
  Future<List<ScannerJob>> scannerQueue() async => const [];

  @override
  Future<List<AlbumItem>> myAlbums() async => const [
    AlbumItem(id: '11', title: '2025'),
    AlbumItem(id: '12', title: '2026'),
  ];

  @override
  Future<AlbumRef?> ownedParentAlbum(String albumId) async {
    parentsAskedFor.add(albumId);
    return root;
  }

  @override
  Future<String?> scanAlbum(
    String albumId, {
    bool onlyNewSubAlbums = false,
  }) async {
    scans.add((albumId: albumId, onlyNew: onlyNewSubAlbums));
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
