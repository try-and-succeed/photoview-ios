import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/util/word_filter.dart';

Map<String, dynamic> _album(String id, String title, String path) => {
  'id': id,
  'title': title,
  'filePath': path,
};

void main() {
  group('filterWords', () {
    test('splits on any whitespace, lower-cased, without empty words', () {
      expect(filterWords('  Haus\tKueche  \n'), ['haus', 'kueche']);
      expect(filterWords('   '), isEmpty);
    });
  });

  group('matchesAllWords', () {
    test('every word as a substring, in any order and case', () {
      final words = filterWords('Haus Kueche');
      expect(
        matchesAllWords(words, ['NebenKuechenkoch im Kellerhausflur']),
        isTrue,
      );
      expect(matchesAllWords(words, ['Haus am See']), isFalse);
    });

    test('the words may be spread over the fields', () {
      final words = filterWords('urlaub 2019');
      expect(matchesAllWords(words, ['Urlaub', '/photos/2019/Urlaub']), isTrue);
      expect(matchesAllWords(words, ['Urlaub', null]), isFalse);
    });

    test('no words match everything', () {
      expect(matchesAllWords(const [], ['anything']), isTrue);
    });
  });

  test('mostSelectiveWord takes the longest, the first on a tie', () {
    expect(mostSelectiveWord(['ab', 'kueche', 'haus']), 'kueche');
    expect(mostSelectiveWord(['haus', 'baum']), 'haus');
    expect(mostSelectiveWord(const []), isNull);
  });

  group('wordSearchResults', () {
    final data = {
      'phrase': {
        'media': [
          {'id': 'm1', 'type': 'Photo'},
        ],
      },
      'word': {
        'albums': [
          _album('1', 'NebenKuechenkoch im Kellerhausflur', '/p/a'),
          _album('2', 'Kueche', '/p/Haus/Kueche'),
          _album('3', 'Kueche', '/p/Garten/Kueche'),
          _album('4', 'Alte Kueche im Haus', '/p/b'),
        ],
      },
    };

    test('keeps the albums with every word in title or path, in order', () {
      final results = wordSearchResults(
        query: 'Haus Kueche',
        words: filterWords('Haus Kueche'),
        data: data,
        limitAlbums: 0,
      );

      expect(results.albums.map((a) => a.id), ['1', '2', '4']);
      expect(results.media.map((m) => m.id), ['m1']);
      expect(results.query, 'Haus Kueche');
    });

    test('applies the limit after filtering', () {
      final results = wordSearchResults(
        query: 'Haus Kueche',
        words: filterWords('Haus Kueche'),
        data: data,
        limitAlbums: 2,
      );

      expect(results.albums.map((a) => a.id), ['1', '2']);
    });

    test('an empty answer is no results, not a failure', () {
      final results = wordSearchResults(
        query: 'a b',
        words: filterWords('a b'),
        data: const {},
        limitAlbums: null,
      );

      expect(results.albums, isEmpty);
      expect(results.media, isEmpty);
    });
  });
}
