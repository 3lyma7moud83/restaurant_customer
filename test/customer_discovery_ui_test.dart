import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:restaurant_customer/cart/cart_provider.dart';
import 'package:restaurant_customer/core/cache/local_reference_cache.dart';
import 'package:restaurant_customer/pages/restaurant_menu_page.dart';
import 'package:restaurant_customer/core/localization/app_localizations.dart';
import 'package:restaurant_customer/core/theme/app_theme.dart';
import 'package:restaurant_customer/core/stability/security_event_service.dart';
import 'package:restaurant_customer/core/stability/stability_metrics_service.dart';
import 'package:restaurant_customer/services/session_manager.dart';
import 'package:restaurant_customer/features/discovery/discovery_scope.dart';
import 'package:restaurant_customer/features/discovery/discovery_pages.dart';
import 'package:restaurant_customer/features/discovery/inbox_page.dart';
import 'package:restaurant_customer/features/discovery/network_status.dart';
import 'package:restaurant_customer/features/discovery/order_timeline.dart';
import 'package:restaurant_customer/features/discovery/reorder_button.dart';
import 'package:restaurant_customer/features/discovery/reorder_service.dart';
import 'customer_discovery_repository_test.dart'
    show authenticate, owner, restaurant, uuid;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final timers = <Timer>[];
  var writes = 0;
  var staleCatalog = false;
  late CartController cart;
  late DiscoverySession session;
  setUpAll(() async {
    await (FontLoader('Cairo')
          ..addFont(rootBundle.load('assets/fonts/Cairo-Regular.ttf')))
        .load();
    await (FontLoader('MaterialIcons')
          ..addFont(rootBundle.load('fonts/MaterialIcons-Regular.otf')))
        .load();
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
        url: 'https://discovery-ui.invalid',
        publishableKey: 'local-fixture',
        authOptions: const FlutterAuthClientOptions(
            autoRefreshToken: false,
            detectSessionInUri: false,
            persistSession: false),
        httpClient: MockClient((r) async {
          if (r.method == 'POST' &&
              (r.url.path.endsWith('/orders') ||
                  r.url.path.contains('create_order'))) {
            writes++;
          }
          dynamic result = [];
          if (r.url.path.endsWith('/customer_favorites') && r.method == 'GET') {
            result = [
              {'kind': 'restaurant', 'target_id': restaurant}
            ];
          }
          if (r.url.path.endsWith('/categories')) {
            result = [
              {
                'id': uuid(21),
                'manager_id': owner,
                'name': 'بيتزا',
                'image_url': ''
              }
            ];
          }
          if (r.url.path.endsWith('/items')) {
            result = [
              {
                'id': uuid(20),
                'restaurant_id': restaurant,
                'category_id': uuid(21),
                'name': 'بيتزا مارجريتا',
                'price': 75,
                'image_url': '',
                LocalReferenceCache.displayOnlyKey: staleCatalog,
              }
            ];
          }
          if (r.url.path.endsWith('/customer_notifications')) {
            result = [
              {
                'id': uuid(40),
                'title': 'تم قبول طلبك',
                'body': 'المطعم بدأ تحضير طلبك',
                'created_at': '2026-11-01T08:00:00Z',
                'order_id': uuid(50)
              }
            ];
          }
          return http.Response(jsonEncode(result), 200,
              request: r, headers: {'content-type': 'application/json'});
        }));
    await authenticate(Supabase.instance.client, owner);
  });
  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    writes = 0;
    staleCatalog = false;
    await runZoned(() async {
      cart = CartController();
      await cart.ready;
    }, zoneSpecification: ZoneSpecification(
        createPeriodicTimer: (self, parent, zone, duration, callback) {
      final timer = parent.createPeriodicTimer(zone, duration, callback);
      timers.add(timer);
      return timer;
    }));
    session = DiscoverySession(Supabase.instance.client);
    session.favorites.bind(owner);
    await session.favorites.load();
    session.inbox.bind(owner);
    session.feed = [
      {
        'restaurant_id': restaurant,
        'manager_id': owner,
        'name': 'مطعم إيطالي',
        'image_url': ''
      }
    ];
    session.lat = 30;
    session.lng = 31;
  });
  tearDown(() {
    cart.dispose();
    session.dispose();
  });
  tearDownAll(() async {
    await SessionManager.instance.dispose();
    await SecurityEventService.instance.dispose();
    await StabilityMetricsService.instance.dispose();
    for (final timer in timers) {
      timer.cancel();
    }
    await Supabase.instance.dispose();
  });
  Widget host(Widget page, {bool dark = false, bool reduced = false}) =>
      CartProvider(
          controller: cart,
          child: DiscoveryScope(
              session: session,
              child: MaterialApp(
                  theme: dark ? AppTheme.dark() : AppTheme.light(),
                  locale: const Locale('ar'),
                  supportedLocales: AppLocalizations.supportedLocales,
                  localizationsDelegates: const [
                    AppLocalizations.delegate,
                    GlobalMaterialLocalizations.delegate,
                    GlobalWidgetsLocalizations.delegate,
                    GlobalCupertinoLocalizations.delegate
                  ],
                  builder: (context, child) => MediaQuery(
                      data: MediaQuery.of(context)
                          .copyWith(disableAnimations: reduced),
                      child: child!),
                  home: RepaintBoundary(
                      key: const Key('feature-capture'), child: page))));
  Future<void> screenshot(WidgetTester tester, String name) async {
    await tester.pump();
    final boundary = tester.renderObject<RenderRepaintBoundary>(
        find.byKey(const Key('feature-capture')));
    await tester.runAsync(() async {
      final image = await boundary.toImage(pixelRatio: 1);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      final file = File(
          'D:/delivery/verification_artifacts/customer_next_phase_20261101/screenshots/$name.png');
      await file.parent.create(recursive: true);
      await file.writeAsBytes(bytes!.buffer.asUint8List());
      image.dispose();
    });
  }

  test('reviewed reorder replaces cart only with an exact review fingerprint',
      () {
    cart.addItem(
        id: 'old',
        name: 'قديم',
        price: 10,
        image: '',
        restaurantId: restaurant);
    final fingerprint = cart.reviewFingerprint;
    final lines = [
      CartItem(id: 'new', name: 'جديد', price: 75, image: '', qty: 2)
    ];
    expect(
        cart.applyReviewedReorder(
            expectedFingerprint: fingerprint,
            restaurantId: restaurant,
            lines: lines),
        true);
    expect(cart.items.single.itemId, 'new');
    expect(cart.totalPrice, 150);
    expect(
        cart.applyReviewedReorder(
            expectedFingerprint: fingerprint,
            restaurantId: restaurant,
            lines: lines),
        false);
    expect(cart.totalCount, 2);
    expect(writes, 0);
  });
  test('changed or locked cart cannot be overwritten by a reviewed plan',
      () async {
    cart.addItem(
        id: 'old',
        name: 'قديم',
        price: 10,
        image: '',
        restaurantId: restaurant);
    final fingerprint = cart.reviewFingerprint;
    cart.incrementItem('old');
    expect(
        cart.applyReviewedReorder(
            expectedFingerprint: fingerprint,
            restaurantId: restaurant,
            lines: [CartItem(id: 'new', name: 'جديد', price: 75, image: '')]),
        false);
    expect(cart.items.single.qty, 2);
    await cart.markOrderPlaced('existing-order');
    expect(
        cart.applyReviewedReorder(
            expectedFingerprint: cart.reviewFingerprint,
            restaurantId: restaurant,
            lines: [CartItem(id: 'new', name: 'جديد', price: 75, image: '')]),
        false);
    expect(cart.activeOrderId, 'existing-order');
    expect(writes, 0);
  });
  testWidgets(
      'rapid reorder taps prepare once; cancel retains the existing cart',
      (tester) async {
    cart.addItem(
        id: 'old',
        name: 'قديم',
        price: 10,
        image: '',
        restaurantId: restaurant);
    final response = Completer<ReorderPlan>();
    var prepares = 0;
    await tester.pumpWidget(host(Scaffold(
        body: ReorderButton(
            orderId: uuid(50),
            prepare: (_, __, ___) {
              prepares++;
              return response.future;
            }))));
    await tester.runAsync(() => tester.tap(find.text('اطلب مرة أخرى')));
    await tester.tap(find.text('اطلب مرة أخرى'));
    await tester.pump();
    expect(prepares, 1);
    await tester.runAsync(() async {
      response.complete(ReorderPlan(
          restaurant,
          [CartItem(id: 'new', name: 'جديد', price: 75, image: '')],
          ['تغير السعر إلى 75']));
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(find.textContaining('ستُستبدل محتويات السلة'), findsOneWidget);
    expect(cart.items.single.itemId, 'old');
    await tester.tap(find.text('إلغاء'));
    await tester.pumpAndSettle();
    expect(cart.items.single.itemId, 'old');
    expect(writes, 0);
    expect(tester.takeException(), isNull);
  });
  testWidgets(
      'cart mutation during review rejects confirmation without submitting',
      (tester) async {
    cart.addItem(
        id: 'old',
        name: 'قديم',
        price: 10,
        image: '',
        restaurantId: restaurant);
    await tester.pumpWidget(host(Scaffold(
        body: ReorderButton(
            orderId: uuid(50),
            prepare: (_, __, ___) async => ReorderPlan(
                restaurant,
                [CartItem(id: 'new', name: 'جديد', price: 75, image: '')],
                [])))));
    await tester.runAsync(() => tester.tap(find.text('اطلب مرة أخرى')));
    await tester.pumpAndSettle();
    cart.incrementItem('old');
    await tester.runAsync(() => tester.tap(find.text('إضافة للسلة')));
    await tester.pumpAndSettle();
    expect(cart.items.single.itemId, 'old');
    expect(cart.items.single.qty, 2);
    expect(find.textContaining('تغيرت السلة'), findsOneWidget);
    expect(writes, 0);
  });
  for (final dark in [false, true]) {
    testWidgets(
        'favorites and inbox render Arabic RTL in ${dark ? 'dark' : 'light'} theme',
        (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester
          .pumpWidget(host(const FavoritesPage(), dark: dark, reduced: true));
      await tester.pumpAndSettle();
      expect(find.text('مطعم إيطالي'), findsOneWidget);
      expect(Directionality.of(tester.element(find.text('المفضلة'))),
          TextDirection.rtl);
      expect(tester.takeException(), isNull);
      await screenshot(tester, 'favorites_${dark ? 'dark' : 'light'}');
      await tester.runAsync(() => session.inbox.load());
      await tester
          .pumpWidget(host(const InboxPage(), dark: dark, reduced: true));
      await tester.pumpAndSettle();
      expect(find.text('تم قبول طلبك'), findsOneWidget);
      expect(find.text('غير مقروء'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await screenshot(tester, 'inbox_${dark ? 'dark' : 'light'}');
      await tester.pumpWidget(host(
          const Scaffold(
              body: Padding(
                  padding: EdgeInsets.all(24),
                  child:
                      OrderTimeline(status: 'awaiting_customer_confirmation'))),
          dark: dark,
          reduced: true));
      await tester.pumpAndSettle();
      expect(find.text('بانتظار تأكيد الاستلام'), findsOneWidget);
      expect(tester.takeException(), isNull);
      await screenshot(tester, 'timeline_${dark ? 'dark' : 'light'}');
    });
  }
  testWidgets('search typing, clear and results work in real RTL widgets',
      (tester) async {
    await tester.pumpWidget(host(const CatalogSearchPage(), reduced: true));
    await tester.pumpAndSettle();
    await tester.enterText(
        find.byKey(const Key('catalog-search-field')), 'بيتزا');
    await tester.pump(const Duration(milliseconds: 350));
    await tester.pumpAndSettle();
    expect(find.text('بيتزا مارجريتا'), findsOneWidget);
    await tester.tap(find.byTooltip('مسح البحث'));
    await tester.pumpAndSettle();
    expect(find.text('بيتزا مارجريتا'), findsNothing);
    expect(tester.takeException(), isNull);
  });
  testWidgets('offline banner retains page state and disappears on reconnect',
      (tester) async {
    final status = NetworkStatus();
    session.network.accept([]);
    await tester.pumpWidget(host(
        NetworkBanner(
            status: status,
            child: Scaffold(
                body: TextField(
                    controller: TextEditingController(text: 'السلة محفوظة')))),
        reduced: true));
    status.accept([]);
    await tester.pumpAndSettle();
    expect(find.textContaining('أنت غير متصل'), findsOneWidget);
    expect(find.text('السلة محفوظة'), findsOneWidget);
    status.accept([ConnectivityResult.wifi]);
    await tester.pumpAndSettle();
    expect(find.textContaining('أنت غير متصل'), findsNothing);
    expect(find.text('السلة محفوظة'), findsOneWidget);
    status.dispose();
  });
  testWidgets('stale menu prices remain visible but cannot enter the cart',
      (tester) async {
    staleCatalog = true;
    await tester.pumpWidget(host(
        const RestaurantMenuPage(
            managerId: owner,
            restaurantId: restaurant,
            restaurantName: 'مطعم إيطالي'),
        reduced: true));
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 150));
    });
    await tester.pumpAndSettle();
    expect(find.text('بيتزا مارجريتا'), findsOneWidget);
    expect(find.textContaining('تُعرض نسخة محفوظة'), findsOneWidget);
    await tester.tap(find.byKey(const Key('menu-item-add-button')));
    await tester.pumpAndSettle();
    expect(cart.items, isEmpty);
    expect(writes, 0);
    expect(find.textContaining('حدّث القائمة للتحقق من السعر الحالي'),
        findsOneWidget);
  });
  test(
      'timeline handles handoff, cancellation and unknown states without inventing stages',
      () {
    expect(customerTimeline('delivered')[2], 'السائق في الطريق');
    expect(customerTimeline('rejected'), ['تم إلغاء الطلب']);
    expect(customerTimeline('future_status'), ['جارٍ تحديث حالة الطلب']);
  });
}
