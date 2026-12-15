import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:restaurant_customer/services/orders_service.dart';
import 'package:restaurant_customer/services/profile_service.dart';
import 'package:restaurant_customer/services/session_manager.dart';
import 'package:restaurant_customer/cart/cart_page.dart';
import 'package:restaurant_customer/cart/cart_provider.dart';
import 'package:restaurant_customer/core/localization/app_localizations.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  Map<String, dynamic>? rpcPayload;
  var rejectRpc = false;
  Completer<void>? customerSaveGate;
  var rpcCalls = 0;

  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://order-fixture.invalid',
      publishableKey: 'fixture-only',
      httpClient: MockClient((request) async {
        if (request.url.host != 'order-fixture.invalid') {
          throw StateError('Unexpected network target');
        }
        if (request.url.path.endsWith('/rpc/create_order_with_items')) {
          rpcCalls++;
          rpcPayload = jsonDecode(request.body) as Map<String, dynamic>;
          if (rejectRpc) {
            return http.Response('{"code":"42501","message":"rejected"}', 403,
                request: request,
                headers: {'content-type': 'application/json'});
          }
          return http.Response('"fixture-order-id"', 200,
              request: request, headers: {'content-type': 'application/json'});
        }
        if (request.url.path.endsWith('/customers')) {
          if (request.method == 'POST' && customerSaveGate != null) {
            await customerSaveGate!.future;
          }
          if (request.method == 'GET') {
            return http.Response(
                '[{"name":"Fixture customer","phone":"01000000000"}]', 200,
                request: request,
                headers: {'content-type': 'application/json'});
          }
        }
        return http.Response(request.method == 'GET' ? '[]' : '', 200,
            request: request, headers: {'content-type': 'application/json'});
      }),
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        detectSessionInUri: false,
        persistSession: false,
      ),
    );
    final expiry = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    String segment(Map<String, Object> value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    final token = '${segment({'alg': 'HS256', 'typ': 'JWT'})}.${segment({
          'sub': 'fixture-user',
          'exp': expiry
        })}.fixture';
    await Supabase.instance.client.auth.recoverSession(jsonEncode({
      'access_token': token,
      'refresh_token': 'fixture-only',
      'token_type': 'bearer',
      'expires_at': expiry,
      'expires_in': 3600,
      'user': {
        'id': 'fixture-user',
        'aud': 'authenticated',
        'app_metadata': {},
        'user_metadata': {},
        'created_at': '2026-01-01T00:00:00Z'
      },
    }));
  });

  tearDownAll(() async {
    await SessionManager.instance.dispose();
    await Supabase.instance.dispose();
  });

  CreateOrderInput input(String user) => CreateOrderInput(
        userId: user,
        restaurantId: 'fixture-restaurant',
        customerName: 'Fixture',
        customerPhone: '01000000000',
        address: 'Fixture address',
        customerLat: 30.123456789,
        customerLng: 31.987654321,
        totalPrice: 10,
        deliveryCost: 2,
        items: const [],
      );

  test('order RPC sends confirmed coordinates unchanged', () async {
    rejectRpc = false;
    final id = await OrdersService.createOrder(input('fixture-user'),
        allowOfflineQueue: false);
    expect(id, 'fixture-order-id');
    expect(rpcPayload?['p_customer_lat'], 30.123456789);
    expect(rpcPayload?['p_customer_lng'], 31.987654321);
  });

  test('rejected order RPC throws rather than returning an order ID', () async {
    rejectRpc = true;
    await expectLater(
        OrdersService.createOrder(input('fixture-user-2'),
            allowOfflineQueue: false),
        throwsA(isA<Exception>()));
  });

  testWidgets(
      'checkout locks location and aborts if its coordinates change during preparation',
      (tester) async {
    final periodicTimers = <Timer>[];
    final cart =
        runZoned(CartController.new, zoneSpecification: ZoneSpecification(
      createPeriodicTimer: (self, parent, zone, duration, callback) {
        final timer = parent.createPeriodicTimer(zone, duration, callback);
        periodicTimers.add(timer);
        return timer;
      },
    ));
    addTearDown(() {
      for (final timer in periodicTimers) {
        timer.cancel();
      }
      cart.dispose();
    });
    await tester.pump();
    cart.clear();
    cart.addItem(
        id: 'item',
        name: 'Fixture item',
        price: 10,
        image: '',
        restaurantId: 'fixture-restaurant');
    cart.setDeliveryLocation(
        address: 'Confirmed address',
        lat: 30.123456789,
        lng: 31.987654321,
        houseNumber: '12');
    cart.setPaymentMethod(CartPaymentMethod.cash);
    await tester.pumpWidget(CartProvider(
        controller: cart,
        child: MaterialApp(
          locale: const Locale('ar'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate
          ],
          home: const CartPage(restaurantId: 'fixture-restaurant'),
        )));
    await tester.runAsync(() => ProfileService().getOrCreateProfile());
    await tester.pumpAndSettle();
    expect(cart.hasLocation, isTrue);
    expect(cart.items, isNotEmpty);
    final orderButton = find.textContaining('تأكيد الطلب');
    await tester.scrollUntilVisible(orderButton, 500,
        scrollable: find.byType(Scrollable).first);
    customerSaveGate = Completer<void>();
    final before = rpcCalls;
    await tester.tap(orderButton);
    await tester.pump();
    expect(find.byType(CircularProgressIndicator), findsWidgets);
    cart.setDeliveryLocation(
        address: 'Changed',
        lat: 30.222222222,
        lng: 31.333333333,
        houseNumber: '12');
    customerSaveGate!.complete();
    await tester.runAsync(
        () async => Future<void>.delayed(const Duration(milliseconds: 300)));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 100));
    expect(rpcCalls, before);
    expect(find.text('تغير موقع التوصيل. راجعه ثم أعد تأكيد الطلب.'),
        findsOneWidget);
    customerSaveGate = null;
    await tester.pumpWidget(const SizedBox());
    await tester.pump(const Duration(seconds: 1));
  });
}
