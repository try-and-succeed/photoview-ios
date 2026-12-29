import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:intl/intl.dart';
import 'package:photoview/screens/search_screen.dart';
import 'package:photoview/widgets/search_results.dart';

import 'support/localized_app.dart';

void main() {
  group('planSearchSection', () {
    test('the ceiling caps what is built and reports the rest', () {
      final plan = planSearchSection(maxRenderedSearchResults + 250);

      expect(plan.shown, maxRenderedSearchResults);
      expect(plan.hidden, 250);
      expect(plan.hasHidden, isTrue);
    });

    test('exactly at the ceiling nothing is hidden', () {
      final plan = planSearchSection(maxRenderedSearchResults);

      expect(plan.shown, maxRenderedSearchResults);
      expect(plan.hasHidden, isFalse);
    });

    test('shown and hidden always add up to the total', () {
      // The note tells the user how many are missing, so the arithmetic has to
      // hold for every size — a wrong count reads as lost files.
      for (final count in [0, 1, 50, 51, 499, 500, 501, 5000, 100000]) {
        final plan = planSearchSection(count);

        expect(plan.shown + plan.hidden, count, reason: '$count');
        expect(plan.shown, lessThanOrEqualTo(maxRenderedSearchResults));
        expect(plan.hidden, greaterThanOrEqualTo(0));
      }
    });

    test('no results renders nothing rather than an empty grid', () {
      final plan = planSearchSection(0);

      expect(plan.shown, 0);
      expect(plan.hasHidden, isFalse);
    });

    test('a nonsense count is treated as none', () {
      final plan = planSearchSection(-3);

      expect(plan.shown, 0);
      expect(plan.hidden, 0);
    });
  });

  group('searchSectionLabel', () {
    test('adds the count only past the threshold', () {
      expect(searchSectionLabel('Media', searchCountThreshold), 'Media');
      expect(
        searchSectionLabel('Media', searchCountThreshold + 1),
        'Media · ${searchCountThreshold + 1}',
      );
    });

    test('groups the digits the way the app language does', () {
      Intl.withLocale('de', () {
        expect(searchSectionLabel('Medien', 10000), 'Medien · 10.000');
      });
      Intl.withLocale('en', () {
        expect(searchSectionLabel('Media', 10000), 'Media · 10,000');
      });
    });
  });

  group('HiddenResultsNote', () {
    Future<void> pumpNote(WidgetTester tester, Locale locale) =>
        tester.pumpWidget(
          localizedApp(
            locale: locale,
            home: const Scaffold(body: HiddenResultsNote(hidden: 120)),
          ),
        );

    testWidgets('says how many more there are, in the app language', (
      tester,
    ) async {
      await pumpNote(tester, const Locale('en'));
      expect(find.textContaining('120 more not shown.'), findsOneWidget);

      await pumpNote(tester, const Locale('de'));
      expect(find.textContaining('120 weitere werden nicht angezeigt.'), findsOneWidget);

      // Worded around the number, so no plural form has to agree with it.
      await pumpNote(tester, const Locale('ru'));
      expect(find.textContaining('Не показано ещё: 120.'), findsOneWidget);
    });
  });
}
