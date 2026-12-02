/// Recall study days reset at midnight America/Sao_Paulo (UTC−03:00).
/// Brazil has had no daylight saving since 2019. Use UTC instants throughout,
/// never the device zone; keep this rule aligned with Recall Hub.
class StudyDay {
  static const resetDescription =
      'Daily counts and new-card limits reset at midnight America/Sao_Paulo (UTC−03:00).';
  static const _offset = Duration(hours: 3);

  static DateTime start(DateTime instant) {
    final wall = instant.toUtc().subtract(_offset);
    return DateTime.utc(wall.year, wall.month, wall.day).add(_offset);
  }

  static StudyDayWindow window(DateTime instant) {
    final from = start(instant);
    return StudyDayWindow._(from, from.add(const Duration(days: 1)));
  }

  static DateTime end(DateTime instant) => window(instant).end;

  static bool contains(DateTime at, DateTime now) => window(now).contains(at);
}

class StudyDayWindow {
  final DateTime start;
  final DateTime end;
  const StudyDayWindow._(this.start, this.end);

  bool contains(DateTime at) => !at.isBefore(start) && at.isBefore(end);
}
