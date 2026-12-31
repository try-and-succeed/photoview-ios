import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/screens/places_screen.dart';
import 'package:photoview/state/library.dart';

import 'support/localized_app.dart';

void main() {
  testWidgets('the map says which outside services it asks', (tester) async {
    // Everything else in the app talks to the user's own server only.
    await tester.pumpWidget(
      ProviderScope(
        overrides: [placesMarkersProvider.overrideWith((ref) async => [])],
        child: localizedApp(home: const PlacesScreen()),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.info_outline));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.byType(AlertDialog),
        matching: find.textContaining('OpenStreetMap'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
    expect(find.byType(AlertDialog), findsNothing);
  });
}
