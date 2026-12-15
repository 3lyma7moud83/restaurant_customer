import 'package:timezone/data/latest.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// Schedule values are Cairo wall times; only the current instant is converted.
abstract final class RestaurantClock {
  static final tz.Location _cairo = _loadCairo();

  static tz.Location _loadCairo() {
    if (!tz.timeZoneDatabase.isInitialized) tzdata.initializeTimeZones();
    return tz.getLocation('Africa/Cairo');
  }

  static tz.TZDateTime cairoAt(DateTime instant) =>
      tz.TZDateTime.from(instant, _cairo);
}
