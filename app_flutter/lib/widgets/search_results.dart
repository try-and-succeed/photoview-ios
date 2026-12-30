import 'package:flutter/material.dart';

import '../l10n/app_localizations.dart';

/// Above this many hits in one section the heading says how many there are.
const searchCountThreshold = 50;

/// Hard ceiling on what is put on screen per section.
///
/// A user who sets the limit to 0 ("no limit") against a large library gets
/// everything back, and building tens of thousands of rows would make the
/// screen unusable long before it ran out of memory. The remainder is reported
/// as a count rather than silently dropped.
const maxRenderedSearchResults = 500;

/// How much of one section of results is shown.
class SearchSectionPlan {
  /// How many entries to build.
  final int shown;

  /// How many the ceiling left out.
  final int hidden;

  const SearchSectionPlan({
    required this.shown,
    required this.hidden,
  });

  bool get hasHidden => hidden > 0;

  /// Whether the ceiling cut the list, which also means the total is not
  /// known: "show all results" asks for one more than can be shown, so
  /// anything past that was never counted.
  bool get atCeiling => shown >= maxRenderedSearchResults && hidden > 0;
}

/// Decides how many of [count] results to show.
SearchSectionPlan planSearchSection(int count) {
  final total = count < 0 ? 0 : count;
  final shown = total > maxRenderedSearchResults
      ? maxRenderedSearchResults
      : total;

  return SearchSectionPlan(
    shown: shown,
    hidden: total - shown,
  );
}

/// A note that the ceiling cut the list short, so a result that is missing
/// never looks like a file that is missing.
class HiddenResultsNote extends StatelessWidget {
  final int hidden;

  /// Whether the list stopped at the ceiling rather than at a known total.
  /// Then [hidden] is only "at least this many", and saying "1 more" — which
  /// is what one hit past the ceiling looks like — would be a lie.
  final bool atCeiling;

  const HiddenResultsNote({
    super.key,
    required this.hidden,
    this.atCeiling = false,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final l10n = AppLocalizations.of(context);

    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
      child: Text(
        atCeiling
            ? l10n.searchMoreThanShown(maxRenderedSearchResults)
            : l10n.searchHiddenMore(hidden),
        style: theme.textTheme.bodySmall?.copyWith(
          color: theme.colorScheme.onSurfaceVariant,
        ),
      ),
    );
  }
}
