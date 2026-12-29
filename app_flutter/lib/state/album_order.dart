import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/models.dart';
import 'people_order.dart' show sortableName;
import 'search_limit.dart' show settingsStoreProvider;

/// How albums are ordered, in the album list and among an album's sub-albums.
///
/// Sorted here rather than by the server: the server sorts the top level by
/// the database's collation, which can put "Zoo" before "apple" and an
/// umlaut after "z", and leaves the sub-albums in whatever order the database
/// returns them.
enum AlbumOrder {
  /// By title, A to Z. The default.
  titleAscending,

  /// By title, Z to A.
  titleDescending;

  static AlbumOrder? byName(String? name) {
    for (final order in values) {
      if (order.name == name) return order;
    }
    return null;
  }
}

/// [albums] in [order].
///
/// Titles compare without regard to case or Latin diacritics (see
/// [sortableName]), and numbers in them by value, so "2" comes before "10".
/// Equal titles fall back to the id, which stays put whichever way round the
/// titles go, so switching the direction never shuffles equals.
List<AlbumItem> orderedAlbums(List<AlbumItem> albums, AlbumOrder order) =>
    _ordered(albums, order, (album) => (id: album.id, title: album.title));

/// The same for albums known only by name.
List<AlbumRef> orderedAlbumRefs(List<AlbumRef> albums, AlbumOrder order) =>
    _ordered(albums, order, (album) => (id: album.id, title: album.title));

List<T> _ordered<T>(
  List<T> albums,
  AlbumOrder order,
  ({String id, String title}) Function(T album) name,
) {
  // Each key once, not on every comparison: a library can have thousands of
  // albums at the top level.
  final keys = {
    for (final album in albums)
      name(album).id: sortableName(name(album).title),
  };
  final up = order == AlbumOrder.titleAscending;

  return [...albums]..sort((a, b) {
    final (idA, idB) = (name(a).id, name(b).id);
    final compared = up
        ? compareNatural(keys[idA]!, keys[idB]!)
        : compareNatural(keys[idB]!, keys[idA]!);
    return compared != 0 ? compared : idA.compareTo(idB);
  });
}

final _chunks = RegExp(r'\d+|\D+');

/// Compares [a] and [b] as text, but runs of digits as numbers.
///
/// Plain text comparison puts "Holiday 10" before "Holiday 2". Leading zeros
/// do not change a number's value, so "07" and "7" only differ by them; the
/// shorter one comes first there, to keep the order total.
int compareNatural(String a, String b) {
  final left = _chunks.allMatches(a).map((m) => m[0]!).toList();
  final right = _chunks.allMatches(b).map((m) => m[0]!).toList();

  for (var i = 0; i < left.length && i < right.length; i++) {
    final l = left[i];
    final r = right[i];
    final compared = _isDigits(l) && _isDigits(r)
        ? _compareNumbers(l, r)
        : l.compareTo(r);
    if (compared != 0) return compared;
  }
  return left.length.compareTo(right.length);
}

bool _isDigits(String chunk) {
  final first = chunk.codeUnitAt(0);
  return first >= 0x30 && first <= 0x39;
}

/// Two runs of digits by value, however long: no parsing, so a run longer
/// than an int cannot overflow.
int _compareNumbers(String a, String b) {
  final l = a.replaceFirst(RegExp(r'^0+(?=\d)'), '');
  final r = b.replaceFirst(RegExp(r'^0+(?=\d)'), '');
  if (l.length != r.length) return l.length.compareTo(r.length);
  final byValue = l.compareTo(r);
  return byValue != 0 ? byValue : a.length.compareTo(b.length);
}

/// The chosen order, kept on the device like the other display preferences.
class AlbumOrderNotifier extends AsyncNotifier<AlbumOrder> {
  @override
  Future<AlbumOrder> build() async =>
      AlbumOrder.byName(await ref.read(settingsStoreProvider).albumOrder()) ??
      AlbumOrder.titleAscending;

  Future<void> choose(AlbumOrder order) async {
    state = AsyncData(order);
    await ref.read(settingsStoreProvider).setAlbumOrder(order.name);
  }
}

final albumOrderProvider =
    AsyncNotifierProvider<AlbumOrderNotifier, AlbumOrder>(
      AlbumOrderNotifier.new,
    );
