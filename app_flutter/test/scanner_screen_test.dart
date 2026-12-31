import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/client.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/api/session.dart';
import 'package:photoview/screens/scanner_screen.dart';
import 'package:photoview/state/auth.dart';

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

/// A queue as long as a scan of the whole benchmark library makes it.
class _LongQueueClient extends PhotoviewClient {
  _LongQueueClient() : super(_session);

  @override
  Future<List<ScannerJob>> scannerQueue() async => [
    for (var i = 0; i < 2200; i++)
      ScannerJob(
        albumId: '$i',
        albumTitle: 'Album $i',
        status: i < 2 ? ScannerJobStatus.running : ScannerJobStatus.queued,
      ),
  ];
}

void main() {
  setUp(() => FlutterSecureStorage.setMockInitialValues({}));

  // The count is checked again after the drag: it is there to be seen while
  // the queue is scrolled, which is why it sits above the list.
  const summary = 'Jobs left: 2,200 · Scanning: 2 · Waiting: 2,198';

  testWidgets('the count takes no room from the title with a large system font', (
    tester,
  ) async {
    tester.platformDispatcher.textScaleFactorTestValue = 2;
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith(_FixedAuth.new),
          clientProvider.overrideWithValue(_LongQueueClient()),
        ],
        child: localizedApp(home: const ScannerScreen()),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(
      tester.getSize(find.byType(NavigationToolbar)).height,
      kToolbarHeight,
    );

    await tester.pumpWidget(const SizedBox());
  });

  testWidgets('a long queue has a scrollbar that stays and can be dragged, '
      'and a count that stays above it', (tester) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          authProvider.overrideWith(_FixedAuth.new),
          clientProvider.overrideWithValue(_LongQueueClient()),
        ],
        child: localizedApp(home: const ScannerScreen()),
      ),
    );
    await tester.pump();
    await tester.pump();

    expect(find.text('Album 0'), findsOneWidget);
    expect(find.text(summary), findsOneWidget);

    final bar = tester.widget<Scrollbar>(find.byType(Scrollbar));
    expect(bar.interactive, isTrue);
    expect(bar.thumbVisibility, isTrue);

    // Dragging the thumb from the top to the bottom edge goes to the end of
    // the queue, which a swipe would take a very long time to reach.
    // Not pumpAndSettle: the spinners of the running jobs never settle. A
    // few frames are enough for the thumb to be laid out and painted.
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    final list = tester.getRect(find.byType(CustomScrollView));
    final position = tester
        .state<ScrollableState>(find.byType(Scrollable))
        .position;
    expect(position.pixels, 0);

    // Near the top of the track: with this many jobs the thumb is short, and
    // starting below it would hit the track, which pages instead.
    await tester.dragFrom(
      Offset(list.right - 4, list.top + 8),
      const Offset(0, 200),
    );
    for (var i = 0; i < 5; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }

    // The same 200 pixels of finger on the list itself move it 200 pixels;
    // on the thumb they cover a good part of thousands of rows.
    expect(
      position.pixels,
      greaterThan(10000),
      reason: 'one drag of the thumb, not hundreds of swipes',
    );
    expect(find.text(summary), findsOneWidget);

    // Takes the screen down, so its polling timer goes with it.
    await tester.pumpWidget(const SizedBox());
  });
}
