import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/state/album_order.dart';

AlbumItem _album(String id, String title) => AlbumItem(id: id, title: title);

List<String> _titles(List<AlbumItem> albums) => [
  for (final album in albums) album.title,
];

void main() {
  final albums = [
    _album('1', 'Zoo'),
    _album('2', 'apple'),
    _album('3', 'Ärzte'),
    _album('4', 'Holiday 10'),
    _album('5', 'Holiday 2'),
    _album('6', 'Banana'),
  ];

  test('A to Z ignores case and diacritics and counts numbers by value', () {
    expect(_titles(orderedAlbums(albums, AlbumOrder.titleAscending)), [
      'apple',
      'Ärzte',
      'Banana',
      'Holiday 2',
      'Holiday 10',
      'Zoo',
    ]);
  });

  test('Z to A is the exact reverse', () {
    expect(_titles(orderedAlbums(albums, AlbumOrder.titleDescending)), [
      'Zoo',
      'Holiday 10',
      'Holiday 2',
      'Banana',
      'Ärzte',
      'apple',
    ]);
  });

  test('equal titles keep the same order both ways', () {
    final twins = [_album('b', 'Trip'), _album('a', 'trip')];
    List<String> ids(AlbumOrder order) => [
      for (final album in orderedAlbums(twins, order)) album.id,
    ];

    expect(ids(AlbumOrder.titleAscending), ['a', 'b']);
    expect(ids(AlbumOrder.titleDescending), ['a', 'b']);
  });

  test('does not change the list it is given', () {
    final copy = [...albums];
    orderedAlbums(albums, AlbumOrder.titleAscending);
    expect(albums, copy);
  });

  group('compareNatural', () {
    test('dates sort as written', () {
      expect(compareNatural('2023-12-31', '2024-01-01'), lessThan(0));
    });

    test('leading zeros do not change the value', () {
      expect(compareNatural('07 x', '8 x'), lessThan(0));
      expect(compareNatural('7', '07'), lessThan(0));
    });

    test('numbers longer than an int still compare', () {
      expect(
        compareNatural('99999999999999999999', '100000000000000000000'),
        lessThan(0),
      );
    });

    test('a prefix comes first', () {
      expect(compareNatural('trip', 'trip 2'), lessThan(0));
    });
  });

  test('an unknown stored name falls back to nothing', () {
    expect(AlbumOrder.byName('titleDescending'), AlbumOrder.titleDescending);
    expect(AlbumOrder.byName('bogus'), isNull);
    expect(AlbumOrder.byName(null), isNull);
  });
}
