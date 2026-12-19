import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/capabilities.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/media_order.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/screens/album_screen.dart';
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

/// An empty album, whose metadata are read again once [answer] completes.
class _MetadataClient extends PhotoviewClient {
  _MetadataClient() : super(_session);

  final asked = <String>[];
  var albumFetches = 0;
  var answer = Completer<MetadataRefresh>();

  @override
  Future<AlbumPage> album({
    required String albumId,
    required int limit,
    required int offset,
    MediaOrder order = MediaOrder.dateShotAscending,
  }) async {
    albumFetches++;
    return const AlbumPage(title: '2026', media: [], subAlbums: []);
  }

  @override
  Future<MetadataRefresh> refreshAlbumMetadata(String albumId) {
    asked.add(albumId);
    return answer.future;
  }
}

const _entry = 'Read dates and EXIF data again';

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  late _MetadataClient client;

  Future<void> open(WidgetTester tester, {bool supported = true}) async {
    client = _MetadataClient();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith(_FixedAuth.new),
          clientProvider.overrideWithValue(client),
          serverCapabilitiesProvider.overrideWith(
            (ref) async => ServerCapabilities({
              Capability.refreshAlbumMetadata: supported
                  ? CapabilityState.supported
                  : CapabilityState.unsupported,
            }),
          ),
        ],
        child: localizedApp(
          home: const AlbumScreen(albumId: '4', title: '2026'),
        ),
      ),
    );
    await tester.pumpAndSettle();
  }

  Future<void> openMenu(WidgetTester tester) async {
    await tester.tap(find.byType(PopupMenuButton<void Function()>));
    await tester.pumpAndSettle();
  }

  Future<void> start(WidgetTester tester) async {
    await openMenu(tester);
    await tester.tap(find.text(_entry));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Read again'));
    await tester.pump();
  }

  testWidgets('a server without it gets no menu', (tester) async {
    await open(tester, supported: false);
    expect(find.byType(PopupMenuButton<void Function()>), findsNothing);
  });

  testWidgets('explains first, and cancel reads nothing', (tester) async {
    await open(tester);
    await openMenu(tester);
    await tester.tap(find.text(_entry));
    await tester.pumpAndSettle();

    expect(find.textContaining('only from new files'), findsOneWidget);
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(client.asked, isEmpty);
  });

  testWidgets('locks while it runs, then reports and reloads the album', (
    tester,
  ) async {
    await open(tester);
    final fetchesBefore = client.albumFetches;
    await start(tester);

    expect(client.asked, ['4']);
    expect(find.text('Reading metadata…'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    // The entry is still listed, but cannot be started again. Pumped by
    // hand: the progress bar never settles.
    await tester.tap(find.byType(PopupMenuButton<void Function()>));
    await tester.pump(const Duration(seconds: 1));
    final item = tester.widget<PopupMenuItem<void Function()>>(
      find.byType(PopupMenuItem<void Function()>),
    );
    expect(item.enabled, isFalse);
    await tester.tapAt(Offset.zero);
    await tester.pump(const Duration(seconds: 1));

    client.answer.complete((refreshed: 3, failed: 0));
    await tester.pumpAndSettle();

    expect(find.text('Updated 3 media'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(client.albumFetches, greaterThan(fetchesBefore));
    expect(client.asked, ['4']);
  });

  testWidgets('says how many files could not be read', (tester) async {
    await open(tester);
    await start(tester);
    client.answer.complete((refreshed: 5, failed: 2));
    await tester.pumpAndSettle();

    expect(find.text('Updated 5 media, 2 could not be read'), findsOneWidget);
  });

  testWidgets('a failure is reported and unlocks the action', (tester) async {
    await open(tester);
    await start(tester);
    client.answer.completeError(
      const ApiException('boom', problem: ApiProblem.timeout),
    );
    await tester.pumpAndSettle();

    expect(find.textContaining('Reading metadata failed'), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsNothing);

    client.answer = Completer();
    await start(tester);
    expect(client.asked, ['4', '4']);
  });
}
