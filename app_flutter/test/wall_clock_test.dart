import 'package:flutter_test/flutter_test.dart';
import 'package:photoview/api/models.dart';
import 'package:photoview/util/formatting.dart';
import 'package:photoview/util/wall_clock.dart';

void main() {
  group('parseWallClock', () {
    test('keeps the clock reading of a time labelled UTC', () {
      // A photo taken at 23:30 in Berlin, as the server sends it. Converted to
      // the device zone it would be 00:30 or 01:30 on the next day.
      final date = parseWallClock('2026-09-16T23:30:00Z')!;
      expect(date.isUtc, isFalse);
      expect(
        [date.year, date.month, date.day, date.hour, date.minute],
        [2026, 9, 16, 23, 30],
      );
    });

    test('keeps the clock reading in front of a recorded offset', () {
      final date = parseWallClock('2026-12-13T18:58:06.747+01:00')!;
      expect([date.day, date.hour, date.minute, date.second], [13, 18, 58, 6]);
      expect(date.millisecond, 747);
    });

    test('takes a time without a zone as it is', () {
      final date = parseWallClock('2008-03-15T07:44:21.49')!;
      expect([date.hour, date.minute, date.second], [7, 44, 21]);
    });

    test('also reads an offset written without a colon', () {
      expect(parseWallClock('2026-01-02T08:00:00-0500')!.hour, 8);
    });

    test('is null for what is not a date', () {
      expect(parseWallClock('yesterday'), isNull);
    });
  });

  test('wallClockForServer keeps the fields and labels them UTC', () {
    final sent = wallClockForServer(DateTime(2024, 7, 13, 9, 15));
    expect(sent.isUtc, isTrue);
    expect(sent.toIso8601String(), '2024-07-13T09:15:00.000Z');
  });

  test('a timeline photo from late evening stays on its own day', () {
    final item = TimelineMedia.fromJson({
      'id': '1',
      'title': 'late.jpg',
      'type': 'Photo',
      'date': '2026-09-16T23:30:00Z',
      'album': {'id': '2', 'title': 'Party'},
    });
    expect([item.date.day, item.date.hour], [16, 23]);
  });

  test('the EXIF panel shows the camera clock', () {
    expect(formatTimestamp('2026-12-13T18:58:06.747+01:00'), contains('18:58'));
    expect(formatTimestamp('not a date'), 'not a date');
  });
}
