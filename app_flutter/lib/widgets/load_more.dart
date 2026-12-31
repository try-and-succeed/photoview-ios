import 'package:flutter/material.dart';

import 'async_states.dart';

/// How close to the bottom the user has to be before the next page is asked
/// for, in pixels of unscrolled content.
///
/// Roughly a screenful, so the next page is usually there by the time it is
/// reached, without fetching pages nobody is heading towards.
const loadMoreExtent = 1200.0;

/// Asks for the next page when the scroll position nears the end.
///
/// Replaces asking from inside the item builder. That approach called back for
/// every item built, including ones laid out far below the viewport, so a
/// library of any size paginated itself to the very end **without the user
/// scrolling at all** — measured on a 2 200-album test server: fourteen pages,
/// three thousand media and still going, forty-five seconds after launch, with
/// the app sitting untouched on the first screen. Each page rebuilt a timeline
/// that had grown by another sixty groups, and the main thread never came back
/// up for air; Android eventually killed the frame loop with an ANR.
///
/// Scroll position is the honest signal: it is what "the user is near the end"
/// actually means.
class LoadMoreOnScroll extends StatelessWidget {
  final Widget child;

  /// Called when the end comes within [loadMoreExtent]. Expected to be cheap
  /// and to ignore calls it cannot serve — it fires on many scroll updates.
  final VoidCallback onLoadMore;

  /// False once everything is loaded, so a list at rest stops asking.
  final bool hasMore;

  const LoadMoreOnScroll({
    super.key,
    required this.child,
    required this.onLoadMore,
    this.hasMore = true,
  });

  @override
  Widget build(BuildContext context) {
    return NotificationListener<ScrollMetricsNotification>(
      // Fires when the extent changes without scrolling, which covers the case
      // of a first page too short to fill the screen.
      onNotification: (notification) {
        _maybeLoad(notification.metrics);
        return false;
      },
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) {
          _maybeLoad(notification.metrics);
          return false;
        },
        child: child,
      ),
    );
  }

  void _maybeLoad(ScrollMetrics metrics) {
    if (!hasMore) return;
    if (!metrics.hasContentDimensions) return;
    if (metrics.extentAfter > loadMoreExtent) return;

    onLoadMore();
  }
}

/// The sign at the end of a list that more is to come, which also asks for it
/// while the end is still near after a page arrived.
///
/// [LoadMoreOnScroll] cannot do that for a list shorter than the screen: it
/// has nothing to scroll before and after, so nothing reports a change. Lists
/// whose pages can be small, down to a single photo, need this at their end.
class LoadMoreIndicator extends StatelessWidget {
  final VoidCallback onLoadMore;

  const LoadMoreIndicator({super.key, required this.onLoadMore});

  @override
  Widget build(BuildContext context) {
    // Once laid out, as only then is it known how far down this is.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!context.mounted) return;
      final position = Scrollable.of(context).position;
      if (position.extentAfter <= loadMoreExtent) onLoadMore();
    });

    return const Padding(
      padding: EdgeInsets.all(24),
      child: Center(child: CircularProgressIndicator()),
    );
  }
}

/// The end of a list loaded page by page: a spinner while the next page is on
/// its way, or why it did not come, with a retry. Nothing otherwise.
class PageFooter extends StatelessWidget {
  final bool loading;
  final Object? error;
  final VoidCallback onRetry;

  const PageFooter({
    super.key,
    required this.loading,
    required this.error,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    if (loading) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: Center(child: CircularProgressIndicator()),
      );
    }
    if (error case final error?) {
      return ErrorMessage.forError(error, onRetry: onRetry);
    }
    return const SizedBox.shrink();
  }
}
