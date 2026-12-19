import '../l10n/app_localizations.dart';

class DateLogic {
  /// Current local calendar date/time in Africa/Algiers (UTC+1).
  static DateTime dzNow() => DateTime.now().toUtc().add(const Duration(hours: 1));

  /// Formats a DateTime into YYYY-MM-DD in Africa/Algiers (preserving wall date if local).
  static String toDzSqlDate(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';

  /// Returns the start of the week (Saturday) for a given date.
  /// Week: Saturday -> Friday
  static DateTime getStartOfSaturdayWeek(DateTime date) {
    final int daysSinceSaturday = (date.weekday - DateTime.saturday) % 7;
    return DateTime(date.year, date.month, date.day)
        .subtract(Duration(days: daysSinceSaturday));
  }

  /// Returns the end of the week (Friday) for a given date.
  static DateTime getEndOfFridayWeek(DateTime date) {
    final DateTime start = getStartOfSaturdayWeek(date);
    return start.add(
      const Duration(days: 6, hours: 23, minutes: 59, seconds: 59, milliseconds: 999),
    );
  }

  /// Returns a map with 'start' and 'end' for a given period string in Africa/Algiers.
  static Map<String, DateTime?> getRangeForPeriod(
    String period, {
    DateTime? customStart,
    DateTime? customEnd,
  }) {
    final now = dzNow();
    DateTime? start;
    DateTime? end;

    switch (period) {
      case 'custom':
        if (customStart != null && customEnd != null) {
          start = DateTime(customStart.year, customStart.month, customStart.day);
          end = DateTime(
            customEnd.year,
            customEnd.month,
            customEnd.day,
            23,
            59,
            59,
            999,
          );
        }
        break;
      case 'today':
        start = DateTime(now.year, now.month, now.day);
        end = DateTime(now.year, now.month, now.day, 23, 59, 59, 999);
        break;
      case 'week':
        start = getStartOfSaturdayWeek(now);
        end = getEndOfFridayWeek(now);
        break;
      case 'month':
        start = DateTime(now.year, now.month, 1);
        final nextMonth = (now.month < 12)
            ? DateTime(now.year, now.month + 1, 1)
            : DateTime(now.year + 1, 1, 1);
        end = nextMonth.subtract(const Duration(milliseconds: 1));
        break;
      case 'year':
        start = DateTime(now.year, 1, 1);
        end = DateTime(now.year, 12, 31, 23, 59, 59, 999);
        break;
      case 'all':
      default:
        start = null;
        end = null;
        break;
    }

    return {'start': start, 'end': end};
  }

  /// Returns SQL date strings ('YYYY-MM-DD') matching Africa/Algiers [start, end + 1 day) RPC bounds.
  static ({String? startDate, String? endDate}) getSqlDateRange(
    String period, {
    DateTime? customStart,
    DateTime? customEnd,
  }) {
    final range = getRangeForPeriod(
      period,
      customStart: customStart,
      customEnd: customEnd,
    );
    final s = range['start'];
    final e = range['end'];
    if (s == null || e == null) {
      return (startDate: null, endDate: null);
    }
    return (startDate: toDzSqlDate(s), endDate: toDzSqlDate(e));
  }

  static String getPeriodLabel(String period, AppLocalizations l10n) {
    switch (period) {
      case 'today':
        return l10n.today;
      case 'week':
        return l10n.thisWeek;
      case 'month':
        return l10n.thisMonth;
      case 'year':
        return 'Cette année';
      case 'custom':
        return 'Personnalisé';
      case 'all':
        return l10n.allPeriods;
      default:
        return period;
    }
  }
}
