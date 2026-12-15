import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:restaurant_customer/cart/cart_provider.dart';
import 'package:restaurant_customer/core/localization/app_localizations.dart';
import 'package:restaurant_customer/core/stability/security_event_service.dart';
import 'package:restaurant_customer/core/stability/stability_metrics_service.dart';
import 'package:restaurant_customer/core/theme/app_theme.dart';
import 'package:restaurant_customer/core/ui/app_loading.dart';
import 'package:restaurant_customer/pages/restaurant_menu_page.dart';
import 'package:restaurant_customer/services/session_manager.dart';
import 'package:restaurant_customer/core/services/error_logger.dart';
import 'package:restaurant_customer/core/errors/error_service.dart';
import 'package:restaurant_customer/services/categories_service.dart';

void main() {
  var categoryCalls = 0, itemCalls = 0;
  var failCategories = false, empty = false;
  Completer<void>? categoryGate, itemGate;
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    PackageInfo.setMockInitialValues(
        appName: 'fixture',
        packageName: 'fixture',
        version: '1',
        buildNumber: '1',
        buildSignature: '');
    await Supabase.initialize(
        url: 'https://loading-test.invalid',
        publishableKey: 'local-fixture-only',
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            persistSession: false,
            detectSessionInUri: false),
        httpClient: MockClient((request) async {
          expect(request.url.host, 'loading-test.invalid');
          var data = <Map<String, dynamic>>[];
          var status = 200;
          if (request.url.path.endsWith('/categories')) {
            categoryCalls++;
            if (categoryGate != null) await categoryGate!.future;
            if (failCategories) {
              status = 400;
            } else if (!empty) {
              data = [
                {'id': 'fixture-category', 'name': 'قائمة محلية'}
              ];
            }
          } else if (request.url.path.endsWith('/items')) {
            itemCalls++;
            if (itemGate != null) await itemGate!.future;
            data = [
              {
                'id': 'fixture-item',
                'name': 'طبق محفوظ',
                'price': 30,
                'image_url': ''
              }
            ];
          }
          return http.Response(
              status == 200
                  ? jsonEncode(data)
                  : jsonEncode(
                      {'message': 'fixture unavailable', 'code': 'PGRST000'}),
              status,
              request: request,
              headers: {'content-type': 'application/json'});
        }));
    // Initialize diagnostics outside FakeAsync, as main() does in the app.
    await ErrorLogger.initialize();
    // Keep the shared persistence queue's initial Future in the real event loop,
    // rather than in the first widget test's short-lived FakeAsync zone.
    await CategoriesService.getByRestaurantCached(
        restaurantId: 'fixture-initialize', managerId: 'fixture-manager');
  });
  tearDownAll(() async {
    await ErrorService.instance.dispose();
    await SessionManager.instance.dispose();
    await SecurityEventService.instance.dispose();
    await StabilityMetricsService.instance.dispose();
    await Supabase.instance.dispose();
  });
  setUp(() {
    categoryCalls = 0;
    itemCalls = 0;
    failCategories = false;
    empty = false;
    categoryGate = null;
    itemGate = null;
  });

  Future<void> until(WidgetTester tester, Finder finder) async {
    // Wait for the real PostgREST JSON worker, not an arbitrary app delay.
    for (var i = 0; i < 200; i++) {
      await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)));
      await tester.pump(const Duration(milliseconds: 20));
      if (finder.evaluate().isNotEmpty) return;
    }
    fail('UI did not reach expected state: $finder');
  }

  Widget host(CartController cart, String id, ValueNotifier<ThemeMode> mode) =>
      CartProvider(
          controller: cart,
          child: ValueListenableBuilder<ThemeMode>(
              valueListenable: mode,
              builder: (_, value, child) => MaterialApp(
                  theme: AppTheme.light(),
                  darkTheme: AppTheme.dark(),
                  themeMode: value,
                  locale: const Locale('ar'),
                  supportedLocales: AppLocalizations.supportedLocales,
                  localizationsDelegates: const [
                    AppLocalizations.delegate,
                    GlobalMaterialLocalizations.delegate,
                    GlobalWidgetsLocalizations.delegate,
                    GlobalCupertinoLocalizations.delegate
                  ],
                  home: child),
              child: RestaurantMenuPage(
                  managerId: 'fixture-manager',
                  restaurantId: id,
                  restaurantName: 'مطعم محلي')));

  Future<void> withCart(WidgetTester tester,
      Future<void> Function(CartController cart) body) async {
    final timers = <Timer>[];
    final cart = runZoned(CartController.new, zoneSpecification:
        ZoneSpecification(
            createPeriodicTimer: (self, parent, zone, duration, callback) {
      final timer = parent.createPeriodicTimer(zone, duration, callback);
      timers.add(timer);
      return timer;
    }));
    try {
      await body(cart);
    } finally {
      await tester.pumpWidget(const SizedBox());
      cart.dispose();
      for (final timer in timers) {
        timer.cancel();
      }
    }
  }

  // The shared cache has a serialized persistence Future; keep its consumers
  // in one FakeAsync zone, rather than abandoning that queue between scenarios.
  testWidgets(
      'actual menu loading/cache/error/retry/empty across light and dark',
      (tester) async {
    for (final dark in [false, true]) {
      categoryCalls = 0;
      itemCalls = 0;
      failCategories = false;
      empty = false;
      final mode = ValueNotifier(dark ? ThemeMode.dark : ThemeMode.light);
      addTearDown(mode.dispose);
      categoryGate = Completer<void>();
      itemGate = Completer<void>();
      await withCart(tester, (cart) async {
        final id = 'loading-menu-$dark';
        await tester.pumpWidget(host(cart, id, mode));
        await tester.pump(const Duration(milliseconds: 200));
        expect(find.byType(AppShimmer), findsWidgets);
        expect(find.byType(CircularProgressIndicator), findsNothing);
        categoryGate!.complete();
        await until(tester, find.text('قائمة محلية'));
        expect(find.byType(AppShimmer), findsWidgets);
        itemGate!.complete();
        await until(tester, find.text('طبق محفوظ'));
        await tester.pumpAndSettle();
        expect(categoryCalls, 1);
        expect(itemCalls, 1);
        expect(find.byType(AppShimmer), findsNothing);
        final itemElement = tester.element(find.text('طبق محفوظ'));
        mode.value = dark ? ThemeMode.light : ThemeMode.dark;
        await tester.pumpAndSettle();
        expect(tester.element(find.text('طبق محفوظ')), same(itemElement));
        expect(categoryCalls, 1);
        expect(itemCalls, 1);
        await tester.pumpWidget(const SizedBox());
        await tester.pumpWidget(host(cart, id, mode));
        await tester.pump();
        await until(tester, find.text('طبق محفوظ'));
        expect(categoryCalls, 1);
        expect(itemCalls, 1);
        expect(find.byType(AppShimmer), findsNothing);
        expect(tester.takeException(), isNull);
      });
      categoryCalls = 0;
      itemCalls = 0;
      categoryGate = null;
      itemGate = null;
      failCategories = true;
      await withCart(tester, (cart) async {
        await tester.pumpWidget(host(cart, 'error-menu-$dark', mode));
        await until(tester, find.byType(AppLoadError));
        await tester.pumpAndSettle();
        expect(find.byType(AppShimmer), findsNothing);
        failCategories = false;
        empty = true;
        await tester.tap(find.text('إعادة المحاولة'));
        await until(tester, find.text('لا توجد أصناف هنا'));
        await tester.pumpAndSettle();
        expect(categoryCalls, 2);
        expect(itemCalls, 0);
        expect(find.byType(AppLoadError), findsNothing);
        expect(find.byType(AppShimmer), findsNothing);
        expect(tester.takeException(), isNull);
      });
    }
  });
}
