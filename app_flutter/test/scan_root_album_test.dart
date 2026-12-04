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
                Capability.scanAlbumNewSubAlbums: CapabilityState.supported,
              }),
            ),
          ],
          child: localizedApp(home: const AlbumsScreen()),
        ),
      );
      await tester.pumpAndSettle();
      return client;
    }

    final scanRoot = find.byTooltip('Scan the top level for new folders');

    testWidgets('scans the root album it leaves out', (tester) async {
      final client = await open(
        tester,
        root: const AlbumRef(id: '1', title: 'photos'),
      );

      expect(client.parentsAskedFor, ['11']);
      await tester.tap(scanRoot);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Only what is new'));
      await tester.pumpAndSettle();

      expect(client.scans, [(albumId: '1', onlyNew: true)]);
    });

    testWidgets('offers nothing when the listed albums are the roots', (
      tester,
    ) async {
      await open(tester, root: null);

      expect(scanRoot, findsNothing);
    });

    testWidgets('offers nothing on a server without the scanner', (
      tester,
    ) async {
      final client = await open(
        tester,
        root: const AlbumRef(id: '1', title: 'photos'),
        scanner: false,
      );

      expect(scanRoot, findsNothing);
      expect(client.parentsAskedFor, isEmpty);
    });
  });
}
