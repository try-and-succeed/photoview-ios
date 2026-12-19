/// How the photos and videos inside an album are ordered.
///
/// The server does the ordering, not the app: an album arrives a page at a
/// time, and sorting only the pages loaded so far would slot later pages in
/// above wherever the user has scrolled to. Without an order the server's
/// database is free to return the rows in any order, and to change it between
/// two page requests, so a photo could show up twice or not at all.
///
/// The server sorts by one column only. Two photos with the same value, such
/// as a burst shot within one second, can still swap places between pages;
/// that is rare and costs at most such a pair.
enum MediaOrder {
  /// When the photo was taken, oldest first. The default: an album reads as
  /// the story of what happened, in the order it happened.
  dateShotAscending('date_shot', descending: false),

  /// When the photo was taken, newest first.
  dateShotDescending('date_shot', descending: true),

  /// By file name, A to Z, in the server database's collation.
  titleAscending('title', descending: false),

  /// By file name, Z to A.
  titleDescending('title', descending: true);

  /// The server's column to order by.
  final String column;
  final bool descending;

  const MediaOrder(this.column, {required this.descending});

  /// The server's `Ordering` input for this order.
  Map<String, dynamic> get argument => {
    'order_by': column,
    'order_direction': descending ? 'DESC' : 'ASC',
  };

  static MediaOrder? byName(String? name) {
    for (final order in values) {
      if (order.name == name) return order;
    }
    return null;
  }
}
