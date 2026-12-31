import 'package:material_ui/material_ui.dart';

const _months = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', 'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec', //
];
const _days = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];

/// Where people write the month before the day.
const _monthFirst = {'US', 'CA', 'PH', 'CN', 'HU', 'JP', 'KR', 'LT', 'MN', 'TW'};

/// The time for today, the day for this week, otherwise the date.
String shortDate(BuildContext context, DateTime date, DateTime now) {
  final days = DateTime.utc(now.year, now.month, now.day)
      .difference(DateTime.utc(date.year, date.month, date.day))
      .inDays;
  if (days == 0) {
    return MaterialLocalizations.of(context).formatTimeOfDay(
      TimeOfDay.fromDateTime(date),
      alwaysUse24HourFormat: MediaQuery.alwaysUse24HourFormatOf(context),
    );
  }
  if (days > 0 && days < 7) return _days[date.weekday - 1];
  return dayAndMonth(context, date, now);
}

/// The date in the order of the country the device is set to, in the language of the
/// app. The year is left out if it is this one.
String dayAndMonth(BuildContext context, DateTime date, DateTime now) {
  final country = View.of(context).platformDispatcher.locale.countryCode;
  final month = _months[date.month - 1], year = date.year == now.year ? null : date.year;
  return _monthFirst.contains(country)
      ? '$month ${date.day}${year == null ? '' : ', $year'}'
      : '${date.day} $month${year == null ? '' : ' $year'}';
}
