import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/core/time/restaurant_clock.dart';
import 'package:restaurant_customer/services/restaurants_service.dart';
import 'package:timezone/timezone.dart' as tz;

void main() {
  const hours = {'open_time': '09:00:00', 'close_time': '23:00:00'};

  test('winter opening uses Cairo 09:00 when UTC is 07:00', () {
    expect(
      RestaurantsService.isWithinOperatingHours(
        hours,
        now: DateTime.utc(2026, 1, 15, 7),
      ),
      isTrue,
    );
  });

  test('summer opening uses Cairo 09:00 when UTC is 06:00', () {
    expect(
      RestaurantsService.isWithinOperatingHours(
        hours,
        now: DateTime.utc(2026, 7, 15, 6),
      ),
      isTrue,
    );
  });

  test('Cairo offset follows winter and summer dates without fixed offsets',
      () {
    expect(RestaurantClock.cairoAt(DateTime.utc(2026, 1, 15)).timeZoneOffset,
        const Duration(hours: 2));
    expect(RestaurantClock.cairoAt(DateTime.utc(2026, 7, 15)).timeZoneOffset,
        const Duration(hours: 3));
  });

  test('same instant in UTC, local, Tokyo and New York has same Cairo result',
      () {
    final instant = DateTime.utc(2026, 7, 15, 6);
    // Initialize the bundled database through the same path as production.
    final cairo = RestaurantClock.cairoAt(instant);
    for (final represented in [
      instant,
      instant.toLocal(),
      tz.TZDateTime.from(instant, tz.getLocation('Asia/Tokyo')),
      tz.TZDateTime.from(instant, tz.getLocation('America/New_York')),
    ]) {
      expect(RestaurantsService.isWithinOperatingHours(hours, now: represented),
          isTrue);
      expect(RestaurantClock.cairoAt(represented), cairo);
      expect(RestaurantsService.openingTimeOf(hours), '09:00');
    }
  });

  test('2026 spring transition skips midnight and uses the actual Cairo clock',
      () {
    const nearMidnight = {'open_time': '00:30:00', 'close_time': '02:00:00'};
    final before = DateTime.utc(2026, 4, 23, 21, 59, 59);
    final after = DateTime.utc(2026, 4, 23, 22);
    expect(RestaurantClock.cairoAt(before).hour, 23);
    expect(RestaurantClock.cairoAt(after).hour, 1);
    expect(RestaurantClock.cairoAt(after).day, 24);
    expect(RestaurantsService.isWithinOperatingHours(nearMidnight, now: before),
        isFalse);
    expect(RestaurantsService.isWithinOperatingHours(nearMidnight, now: after),
        isTrue);
  });

  test('2026 autumn repeated hour follows Cairo wall time on both occurrences',
      () {
    const late = {'open_time': '23:00:00', 'close_time': '02:00:00'};
    final first = DateTime.utc(2026, 10, 29, 20, 30);
    final second = DateTime.utc(2026, 10, 29, 21, 30);
    for (final instant in [first, second]) {
      final cairo = RestaurantClock.cairoAt(instant);
      expect(cairo.hour, 23);
      expect(cairo.minute, 30);
      expect(RestaurantsService.isWithinOperatingHours(late, now: instant),
          isTrue);
    }
    expect(RestaurantClock.cairoAt(first).timeZoneOffset,
        const Duration(hours: 3));
    expect(RestaurantClock.cairoAt(second).timeZoneOffset,
        const Duration(hours: 2));
  });

  test('10 AM to 2 AM includes previous evening and closes after midnight', () {
    const overnight = {'open_time': '10:00:00', 'close_time': '02:00:00'};
    for (final month in [1, 7]) {
      final offset = month == 1 ? 2 : 3;
      for (final (hour, minute, expected) in [
        (9, 59, false),
        (10, 0, true),
        (23, 59, true),
        (0, 0, true),
        (1, 59, true),
        (2, 0, true),
        (2, 1, false),
      ]) {
        expect(
          RestaurantsService.isWithinOperatingHours(overnight,
              now: DateTime.utc(2026, month, 15, hour - offset, minute)),
          expected,
          reason: 'Cairo $month/$hour:$minute',
        );
      }
    }
  });

  test('a cached venue closes immediately after the exact closing time', () {
    const overnight = {'open_time': '10:00:00', 'close_time': '02:00:00'};
    expect(
        RestaurantsService.isWithinOperatingHours(overnight,
            now: DateTime.utc(2026, 7, 14, 23, 0, 1)),
        isFalse);
  });

  test('Postgres seconds and fractional wall times retain precision', () {
    const precise = {
      'open_time': '09:00:30.123456',
      'close_time': '09:01:00.123456',
    };
    expect(
        RestaurantsService.isWithinOperatingHours(precise,
            now: DateTime.utc(2026, 1, 15, 7, 0, 30, 123)),
        isFalse);
    expect(
        RestaurantsService.isWithinOperatingHours(precise,
            now: DateTime.utc(2026, 1, 15, 7, 0, 30, 124)),
        isTrue);
    expect(
        RestaurantsService.isWithinOperatingHours(precise,
            now: DateTime.utc(2026, 1, 15, 7, 1, 0, 124)),
        isFalse);
    expect(RestaurantsService.openingTimeOf(precise), '09:00');
  });

  test('equal opening and closing times do not imply an unsupported 24h day',
      () {
    expect(
        RestaurantsService.isWithinOperatingHours(
            {'open_time': '09:00:00', 'close_time': '09:00:00'},
            now: DateTime.utc(2026, 7, 15, 12)),
        isFalse);
  });
}
