/// When a photo was taken, as the Photoview server stores it: the time on the
/// camera's clock, labelled UTC.
///
/// The server reads the EXIF time without its zone and keeps it as if it were
/// UTC, so a photo taken at 18:58 in Berlin arrives as `18:58Z`, and the
/// timeline's days are cut at midnight of that clock. Converting such a time
/// to the device's zone, as for a real instant, shows it an hour or two late,
/// and a photo from half past eleven at night under the next day.
///
/// The EXIF panel's own date comes as the same wall-clock time, sometimes
/// followed by the offset the camera recorded (`18:58:06+01:00`). The clock
/// reading is the part before the offset either way.
library;

final _zone = RegExp(r'(Z|[+-]\d{2}:?\d{2})$', caseSensitive: false);

/// [raw] as the time on the camera's clock, as a local [DateTime] with those
/// same fields; null when it is not a date.
DateTime? parseWallClock(String raw) =>
    DateTime.tryParse(raw.trim().replaceFirst(_zone, ''));

/// [local] as the server's form of a wall-clock time: the same fields,
/// labelled UTC — for comparing against stored dates, as `fromDate` does.
DateTime wallClockForServer(DateTime local) => DateTime.utc(
  local.year,
  local.month,
  local.day,
  local.hour,
  local.minute,
  local.second,
  local.millisecond,
  local.microsecond,
);
