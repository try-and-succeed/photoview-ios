import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_secure_storage/test/test_flutter_secure_storage_platform.dart';
import 'package:flutter_secure_storage_platform_interface/flutter_secure_storage_platform_interface.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/capabilities.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/media_files.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/api/trusted_cas.dart';
import 'package:photoview/api/trusted_certificates.dart';
import 'package:photoview/screens/settings_screen.dart';
import 'package:photoview/state/album_metadata.dart';
import 'package:photoview/state/auth.dart';
import 'package:photoview/state/capabilities.dart';
import 'package:photoview/state/library.dart';

import 'support/localized_app.dart';

final _saved = SavedServer(
  endpoint: Uri.parse('http://host:8081/api/graphql'),
  username: 'admin',
  token: 'tok',
  lastUsed: DateTime(2026),
);

/// A server that no longer accepts the sign-in, whatever is asked.
class _ExpiredClient extends PhotoviewClient {
  _ExpiredClient() : super(_saved.session!);

  Never _reject() => throw const UnauthorizedException();

  @override
  Future<String?> setFaceGroupLabel(String faceGroupId, String? label) async =>
      _reject();

  @override
  Future<int> setImageFacesVerified(
    List<String> imageFaceIds, {
    required bool verified,
  }) async => _reject();

  @override
  Future<String?> combineFaceGroups(
    String destination,
    List<String> sources,
  ) async => _reject();

  @override
  Future<String?> moveImageFaces(
    List<String> imageFaceIds,
    String destination,
  ) async => _reject();

  @override
  Future<void> deleteShareToken(String token) async => _reject();

  @override
  Future<MetadataRefresh> refreshAlbumMetadata(String albumId) async =>
      _reject();
}

/// Merges, but no longer accepts the sign-in when the faces are to be flagged.
class _ExpiringClient extends _ExpiredClient {
  @override
  Future<String?> combineFaceGroups(
    String destination,
    List<String> sources,
  ) async => null;

  @override
  Future<int> setImageFacesNeedsReview(
    List<String> imageFaceIds, {
    required bool needsReview,
  }) async => _reject();
}

class _SignedIn extends AuthNotifier {
  @override
  Future<Session?> build() async => _saved.session;
}

/// Signed in, with a token that cannot be dropped.
class _StuckAuth extends AuthNotifier {
  @override
  Future<Session?> build() async => _saved.session;

  @override
  Future<void> logOut() async => throw const StorageUnavailable('keystore');
}

/// Reads until [broken], then fails at everything.
class _BreakingStorage extends TestFlutterSecureStoragePlatform {
  _BreakingStorage(super.data);
  bool broken = false;

  @override
  Future<String?> read({
    required String key,
    required Map<String, String> options,
  }) async {
    if (broken) throw Exception('keystore unavailable');
    return super.read(key: key, options: options);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<ProviderContainer> signedIn() async {
    final store = SessionStore();
    await store.remember(_saved);
    final container = ProviderContainer(
      overrides: [
        sessionStoreProvider.overrideWithValue(store),
        imageCacheCleanerProvider.overrideWithValue(() async {}),
        clientProvider.overrideWithValue(_ExpiredClient()),
      ],
    );
    addTearDown(container.dispose);
    await container.read(authProvider.future);
    expect(container.read(sessionProvider), isNotNull);
    return container;
  }

  group('an action the server refuses because the sign-in expired asks to '
      'sign in again:', () {
    final actions = <String, Future<void> Function(ProviderContainer c)>{
      'naming a person': (c) => c.read(faceActionsProvider).rename('1', 'Ida'),
      'confirming faces': (c) =>
          c.read(faceActionsProvider).verifyFaces(['1'], verified: true),
      'confirming a photo': (c) => c
          .read(faceActionsProvider)
          .verifyPhoto(named: ['1'], unnamedToReview: []),
      'merging people': (c) => c.read(faceActionsProvider).merge('1', ['2']),
      'moving faces': (c) => c.read(faceActionsProvider).moveFaces(['1'], '2'),
      'removing a link': (c) =>
          c.read(shareActionsProvider).deleteShare('1', 'abc'),
      'reading metadata': (c) =>
          c.read(albumMetadataProvider.notifier).refresh('7'),
    };
    for (final MapEntry(key: name, value: run) in actions.entries) {
      test(name, () async {
        FlutterSecureStorage.setMockInitialValues({});
        final container = await signedIn();

        await expectLater(run(container), throwsA(isA<UnauthorizedException>()));

        expect(container.read(sessionProvider), isNull);
        expect(container.read(expiredSessionProvider), isNotNull);
      });
    }
  });

  group('with secure storage that cannot be read', () {
    late _BreakingStorage storage;

    setUp(() {
      storage = _BreakingStorage({});
      FlutterSecureStoragePlatform.instance = storage;
    });

    test('signing out still signs out, and reports that the sign-in is still '
        'stored', () async {
      final container = await signedIn();
      storage.broken = true;

      await expectLater(
        container.read(authProvider.notifier).logOut(),
        throwsA(isA<StorageUnavailable>()),
      );

      expect(container.read(sessionProvider), isNull);
    });

    test('an expired sign-in still leads back to the sign-in form', () async {
      final container = await signedIn();
      storage.broken = true;

      await container
          .read(authProvider.notifier)
          .sessionExpired(_saved.session!);

      expect(container.read(sessionProvider), isNull);
      expect(container.read(expiredSessionProvider), isNotNull);
    });
  });

  test('a sign-in that expires after merging still ends the session', () async {
    // The failure arrives wrapped, to say that the merges went through.
    FlutterSecureStorage.setMockInitialValues({});
    final container = ProviderContainer(
      overrides: [
        authProvider.overrideWith(_SignedIn.new),
        clientProvider.overrideWithValue(_ExpiringClient()),
        imageCacheCleanerProvider.overrideWithValue(() async {}),
        serverCapabilitiesProvider.overrideWith(
          (ref) async => ServerCapabilities({
            for (final capability in Capability.values)
              capability: CapabilityState.supported,
          }),
        ),
      ],
    );
    addTearDown(container.dispose);
    await container.read(authProvider.future);

    await expectLater(
      container.read(faceActionsProvider).mergeAll([
        (destination: '1', sources: ['2'], faceIds: ['3']),
      ]),
      throwsA(isA<ReviewNotFlaggedException>()),
    );
    expect(container.read(sessionProvider), isNull);
  });

  testWidgets('signing out says when the sign-in could not be deleted', (
    tester,
  ) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.physicalSize = const Size(1200, 6000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith(_StuckAuth.new),
          trustedCertificatesProvider.overrideWithValue(
            TrustedCertificateStore(),
          ),
          trustedCasProvider.overrideWithValue(TrustedCaStore()),
          serverCapabilitiesProvider.overrideWith(
            (ref) async => ServerCapabilities(const {}),
          ),
        ],
        child: localizedApp(home: const SettingsScreen()),
      ),
    );
    await tester.pump();
    await tester.pump();

    await tester.tap(find.text('Log out'));
    await tester.pump();
    await tester.pump();

    expect(
      find.descendant(
        of: find.byType(SnackBar),
        matching: find.textContaining('keystore'),
      ),
      findsOneWidget,
    );
  });

  test('fetched originals are cleared away, and nothing else', () async {
    final temporary = Directory.systemTemp.createTempSync('downloads_test');
    addTearDown(() => temporary.deleteSync(recursive: true));
    final original = File('${temporary.path}/downloads/transferX1/a.jpg')
      ..createSync(recursive: true);
    final other = File('${temporary.path}/other/keep.jpg')
      ..createSync(recursive: true);

    await clearDownloads(directory: () async => temporary);
    // A second time there is nothing to clear, which is no failure.
    await clearDownloads(directory: () async => temporary);

    expect(original.existsSync(), isFalse);
    expect(other.existsSync(), isTrue);
  });
}
