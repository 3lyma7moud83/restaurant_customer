import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/core/navigation/customer_web_router.dart';

void main() {
  test('route parser restores only allowlisted paths without credentials',
      () async {
    const parser = CustomerRouteParser();
    for (final definition in CustomerRoute.values) {
      const id = 'c9b85682-655b-42bf-be30-f27b8bc0b691';
      final route = CustomerRouteParser.match(
          Uri.parse(definition.path.replaceAll(RegExp(r':[a-z]+'), id)));
      expect(route.route, definition);
      final supplied = RouteInformation(
        uri:
            Uri.parse('${route.path}?access_token=unused#refresh_token=unused'),
      );
      expect(await parser.parseRouteInformation(supplied), route);
      expect(parser.restoreRouteInformation(route).uri.toString(), route.path);
    }
    expect(
      await parser.parseRouteInformation(
        RouteInformation(uri: Uri.parse('/unregistered')),
      ),
      customerLocation(CustomerRoute.notFound),
    );
  });

  testWidgets('protected entity link retains its identifier through login',
      (tester) async {
    const path = '/orders/c9b85682-655b-42bf-be30-f27b8bc0b691/tracking';
    final harness = _RoutingHarness(path, validation: Future.value(_firstUser));
    addTearDown(harness.dispose);
    await tester.pumpWidget(harness.app);
    await tester.pumpAndSettle();
    expect(find.text('/login'), findsOneWidget);
    expect(harness.router.currentConfiguration.path, path);
    harness.sessions.add(_firstUser);
    await tester.pumpAndSettle();
    expect(find.text(path), findsOneWidget);
    await harness.visit(tester, '/orders/not-a-uuid/tracking');
    expect(find.text('/not-found'), findsOneWidget);
  });

  testWidgets('guest direct link survives login, logout and browser navigation',
      (tester) async {
    final harness = _RoutingHarness('/orders');
    addTearDown(harness.dispose);
    await tester.pumpWidget(harness.app);
    await tester.pumpAndSettle();
    expect(find.text('/login'), findsOneWidget);
    expect(find.text('/orders', skipOffstage: false), findsNothing);
    expect(harness.sessionReady, 0);
    expect(harness.router.currentConfiguration,
        customerLocation(CustomerRoute.orders));

    final validation = Completer<CustomerRouteSession?>();
    harness.validation = validation.future;
    harness.sessions.add(_firstUser);
    await tester.pump();
    expect(find.text('/orders', skipOffstage: false), findsNothing);
    expect(harness.sessionReady, 0);
    validation.complete(_firstUser);
    await tester.pumpAndSettle();
    expect(find.text('/orders'), findsOneWidget);
    expect(harness.sessionReady, 1);

    await harness.visit(tester, '/profile');
    expect(find.text('/profile'), findsOneWidget);
    await harness.visit(tester, '/orders');
    expect(find.text('/orders'), findsOneWidget);

    harness.sessions.add(null);
    await tester.pumpAndSettle();
    expect(find.text('/login'), findsOneWidget);
    expect(find.text('/orders', skipOffstage: false), findsNothing);
    await harness.visit(tester, '/notifications');
    expect(find.text('/login'), findsOneWidget);
    expect(harness.router.currentConfiguration,
        customerLocation(CustomerRoute.notifications));

    await harness.visit(tester, '/does-not-exist');
    expect(find.text('/not-found'), findsOneWidget);
  });

  testWidgets('restored session opens the intended page after validation',
      (tester) async {
    final validation = Completer<CustomerRouteSession?>();
    final harness = _RoutingHarness('/favorites',
        initialSession: _firstUser, validation: validation.future);
    addTearDown(harness.dispose);
    await tester.pumpWidget(harness.app);
    expect(find.text('/favorites', skipOffstage: false), findsNothing);
    validation.complete(_firstUser);
    await tester.pumpAndSettle();
    expect(find.text('/favorites'), findsOneWidget);
    expect(harness.router.currentConfiguration,
        customerLocation(CustomerRoute.favorites));
  });

  testWidgets(
      'expiry removes protected pages and stale validations are ignored',
      (tester) async {
    final expiring = (
      userId: 'first',
      expiresAt: DateTime.now().add(const Duration(seconds: 5)),
    );
    final harness = _RoutingHarness('/orders',
        initialSession: expiring, validation: Future.value(expiring));
    addTearDown(harness.dispose);
    await tester.pumpWidget(harness.app);
    await tester.pumpAndSettle();
    expect(find.text('/orders'), findsOneWidget);

    final pendingExpiry = Completer<CustomerRouteSession?>();
    harness.validation = pendingExpiry.future;
    await tester.pump(const Duration(seconds: 6));
    await tester.pump();
    expect(find.text('/orders', skipOffstage: false), findsNothing);
    harness.sessions.add(null);
    await tester.pumpAndSettle();
    pendingExpiry.complete(expiring);
    await tester.pumpAndSettle();
    expect(find.text('/login'), findsOneWidget);
    expect(find.text('/orders', skipOffstage: false), findsNothing);

    const secondUser = (userId: 'second', expiresAt: null);
    harness.validation = Future.value(secondUser);
    harness.sessions.add(secondUser);
    await tester.pumpAndSettle();
    expect(find.text('/orders'), findsOneWidget);
    final key = harness.router.navigatorKey.currentState!.widget.pages.last.key
        as ValueKey<(CustomerLocation, String?, int)>;
    expect(key.value.$2, 'second');
  });

  testWidgets('guest login does not dispose an existing public interaction',
      (tester) async {
    final harness = _RoutingHarness('/');
    addTearDown(harness.dispose);
    await tester.pumpWidget(harness.app);
    await tester.pumpAndSettle();
    unawaited(harness.router.navigatorKey.currentState!.push<void>(
      MaterialPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Existing cart flow')),
      ),
    ));
    await tester.pumpAndSettle();
    final validation = Completer<CustomerRouteSession?>();
    harness.validation = validation.future;
    harness.sessions.add(_firstUser);
    await tester.pump();
    expect(find.text('Existing cart flow'), findsOneWidget);
    validation.complete(_firstUser);
    await tester.pumpAndSettle();
    expect(find.text('Existing cart flow'), findsOneWidget);

    harness.sessions.add(null);
    await tester.pumpAndSettle();
    expect(find.text('Existing cart flow', skipOffstage: false), findsNothing);
  });
}

const CustomerRouteSession _firstUser = (userId: 'first', expiresAt: null);

class _RoutingHarness {
  _RoutingHarness(String initialPath,
      {CustomerRouteSession? initialSession,
      Future<CustomerRouteSession?>? validation})
      : provider = PlatformRouteInformationProvider(
          initialRouteInformation:
              RouteInformation(uri: Uri.parse(initialPath)),
        ),
        validation = validation ?? Future.value(null) {
    router = CustomerWebRouter(
      navigatorKey: GlobalKey<NavigatorState>(),
      initialSession: initialSession,
      sessionChanges: sessions.stream,
      validateSession: () => this.validation,
      buildPage: (route) => Scaffold(body: Text(route.path)),
      onSessionReady: () => sessionReady++,
    );
  }

  final PlatformRouteInformationProvider provider;
  final sessions = StreamController<CustomerRouteSession?>();
  late final CustomerWebRouter router;
  Future<CustomerRouteSession?> validation;
  int sessionReady = 0;

  Widget get app => MaterialApp.router(
        routeInformationProvider: provider,
        routeInformationParser: const CustomerRouteParser(),
        routerDelegate: router,
      );

  Future<void> visit(WidgetTester tester, String path) async {
    await provider.didPushRouteInformation(
      RouteInformation(uri: Uri.parse(path)),
    );
    await tester.pumpAndSettle();
  }

  Future<void> dispose() async {
    router.dispose();
    provider.dispose();
    await sessions.close();
  }
}
