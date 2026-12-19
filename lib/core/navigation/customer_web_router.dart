import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

enum CustomerRoute {
  home('/'),
  login('/login'),
  restaurants('/restaurants'),
  search('/search'),
  orders('/orders', requiresSession: true),
  profile('/profile', requiresSession: true),
  favorites('/favorites', requiresSession: true),
  notifications('/notifications', requiresSession: true),
  support('/support'),
  privacy('/privacy'),
  security('/security'),
  terms('/terms'),
  menu('/restaurants/:restaurant'),
  product('/restaurants/:restaurant/products/:product'),
  category('/restaurants/:restaurant/categories/:category'),
  cart('/cart', requiresSession: true),
  order('/orders/:order', requiresSession: true),
  tracking('/orders/:order/tracking', requiresSession: true),
  chat('/orders/:order/chat', requiresSession: true),
  issue('/orders/:order/delivery-issue', requiresSession: true),
  notFound('/not-found');

  const CustomerRoute(this.path, {this.requiresSession = false});

  final String path;
  final bool requiresSession;
}

typedef CustomerLocation = ({CustomerRoute route, String? id, String? child});

CustomerLocation customerLocation(CustomerRoute route,
        {String? id, String? child}) =>
    (route: route, id: id, child: child);

extension CustomerLocationPath on CustomerLocation {
  String get path => route.path.split('/').indexed.map((segment) {
        if (!segment.$2.startsWith(':')) return segment.$2;
        return (segment.$1 == 2 ? id : child) ?? '';
      }).join('/');
}

class CustomerRouteParser extends RouteInformationParser<CustomerLocation> {
  const CustomerRouteParser();

  static final _id = RegExp(
    r'^[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}$',
  );

  static CustomerLocation match(Uri uri) {
    final segments = uri.pathSegments.toList();
    while (segments.isNotEmpty && segments.last.isEmpty) {
      segments.removeLast();
    }
    for (final route in CustomerRoute.values) {
      final pattern = Uri.parse(route.path).pathSegments;
      if (pattern.length != segments.length) continue;
      String? id;
      String? child;
      var valid = true;
      for (var i = 0; i < pattern.length; i++) {
        if (pattern[i].startsWith(':') && _id.hasMatch(segments[i])) {
          if (id == null) {
            id = segments[i].toLowerCase();
          } else {
            child = segments[i].toLowerCase();
          }
        } else if (pattern[i] != segments[i] || pattern[i].startsWith(':')) {
          valid = false;
          break;
        }
      }
      if (valid) return customerLocation(route, id: id, child: child);
    }
    return customerLocation(CustomerRoute.notFound);
  }

  @override
  Future<CustomerLocation> parseRouteInformation(
          RouteInformation routeInformation) =>
      SynchronousFuture(match(routeInformation.uri));

  @override
  RouteInformation restoreRouteInformation(CustomerLocation configuration) =>
      RouteInformation(uri: Uri(path: configuration.path));
}

typedef CustomerRouteSession = ({String userId, DateTime? expiresAt});

class CustomerWebRouter extends RouterDelegate<CustomerLocation>
    with ChangeNotifier, PopNavigatorRouterDelegateMixin<CustomerLocation> {
  CustomerWebRouter({
    required this.navigatorKey,
    required CustomerRouteSession? initialSession,
    required Stream<CustomerRouteSession?> sessionChanges,
    required this.validateSession,
    required this.buildPage,
    this.onSessionReady,
  }) {
    _sessionSubscription = sessionChanges.listen(
      _updateSession,
      onError: (Object error) => requireLogin(),
    );
    _updateSession(initialSession);
  }

  @override
  final GlobalKey<NavigatorState> navigatorKey;
  final Future<CustomerRouteSession?> Function() validateSession;
  final Widget Function(CustomerLocation) buildPage;
  final VoidCallback? onSessionReady;
  late final StreamSubscription<CustomerRouteSession?> _sessionSubscription;
  CustomerLocation _route = customerLocation(CustomerRoute.home);
  CustomerRouteSession? _verifiedSession;
  Timer? _expiryTimer;
  bool _checking = false;
  bool _allowGuestHome = true;
  bool _guest = false;
  bool _preservePublicStack = false;
  int _homeRevision = 0;
  int _validation = 0;

  @override
  CustomerLocation get currentConfiguration => _route;

  bool get hasVerifiedSession =>
      _verifiedSession != null && _isCurrent(_verifiedSession!);

  @override
  Future<void> setNewRoutePath(CustomerLocation configuration) {
    _route = configuration;
    _skipLoginIfSignedIn();
    return SynchronousFuture(null);
  }

  static bool open(BuildContext context, CustomerRoute route,
      {String? id, String? child}) {
    final router = Router.maybeOf(context);
    final delegate = router?.routerDelegate;
    if (delegate is! CustomerWebRouter) return false;
    Router.navigate(context, () {
      delegate.setNewRoutePath(CustomerRouteParser.match(
          Uri(path: customerLocation(route, id: id, child: child).path)));
      delegate.notifyListeners();
    });
    return true;
  }

  void requireLogin() {
    if (!_route.route.requiresSession) {
      _route = customerLocation(CustomerRoute.login);
    }
    _updateSession(null, allowGuestHome: false);
  }

  void _skipLoginIfSignedIn() {
    if (_verifiedSession != null && _route.route == CustomerRoute.login) {
      _route = customerLocation(CustomerRoute.home);
    }
  }

  void _updateSession(
    CustomerRouteSession? session, {
    bool allowGuestHome = true,
    bool revalidate = false,
  }) {
    final validation = ++_validation;
    _expiryTimer?.cancel();
    final wasVerified = _verifiedSession != null;
    if (session == null) {
      if (wasVerified) ++_homeRevision;
      _verifiedSession = null;
      _checking = false;
      _allowGuestHome = allowGuestHome;
      _guest = allowGuestHome;
      notifyListeners();
      return;
    }
    if (!revalidate &&
        _verifiedSession?.userId == session.userId &&
        _isCurrent(session)) {
      _acceptSession(session);
      return;
    }
    if (wasVerified) ++_homeRevision;
    // A legacy login dialog can sit above a public page. Keep that stack
    // alive when a guest signs in so the caller can finish its interaction.
    _preservePublicStack = _guest && !wasVerified;
    _guest = false;
    _verifiedSession = null;
    _checking = true;
    notifyListeners();
    unawaited(_verifySession(validation, session.userId));
  }

  bool _isCurrent(CustomerRouteSession session) =>
      session.expiresAt?.isAfter(DateTime.now()) ?? true;

  Future<void> _verifySession(int validation, String userId) async {
    CustomerRouteSession? session;
    try {
      session = await validateSession();
    } catch (_) {
      // Keep protected content unmounted if verification fails.
    }
    if (validation != _validation) return;
    if (session != null && session.userId == userId && _isCurrent(session)) {
      _acceptSession(session);
    } else {
      requireLogin();
    }
  }

  void _acceptSession(CustomerRouteSession session) {
    _verifiedSession = session;
    _checking = false;
    final expiresAt = session.expiresAt;
    if (expiresAt != null) {
      _expiryTimer = Timer(
        expiresAt.difference(DateTime.now()),
        () => _updateSession(session, revalidate: true),
      );
    }
    _skipLoginIfSignedIn();
    notifyListeners();
    onSessionReady?.call();
  }

  @override
  Widget build(BuildContext context) {
    final userId = _verifiedSession?.userId;
    final canShowHome = userId != null || _allowGuestHome;
    final showChecking = _checking &&
        (!_preservePublicStack ||
            _route.route.requiresSession ||
            _route.route == CustomerRoute.login);
    final visibleRoute =
        userId == null && (_route.route.requiresSession || !canShowHome)
            ? customerLocation(CustomerRoute.login)
            : _route;
    final pageKey = ValueKey((
      visibleRoute,
      visibleRoute.route.requiresSession ? userId : null,
      _homeRevision,
    ));

    return Navigator(
      key: navigatorKey,
      pages: [
        if (showChecking)
          const _CustomerPage(
            key: ValueKey('checking-session'),
            child: Scaffold(body: Center(child: CircularProgressIndicator())),
          )
        else ...[
          if (canShowHome)
            _CustomerPage(
              key: ValueKey((CustomerRoute.home, _homeRevision)),
              child: buildPage(customerLocation(CustomerRoute.home)),
            ),
          if (visibleRoute.route != CustomerRoute.home)
            _CustomerPage(
              key: pageKey,
              child: buildPage(visibleRoute),
            ),
        ],
      ],
      onDidRemovePage: (page) {
        if (_route.route != CustomerRoute.home && page.key == pageKey) {
          _route = customerLocation(CustomerRoute.home);
          notifyListeners();
        }
      },
    );
  }

  @override
  void dispose() {
    ++_validation;
    _expiryTimer?.cancel();
    unawaited(_sessionSubscription.cancel());
    super.dispose();
  }
}

class _CustomerPage extends Page<void> {
  const _CustomerPage({required super.key, required this.child});

  final Widget child;

  @override
  Route<void> createRoute(BuildContext context) => PageRouteBuilder<void>(
        settings: this,
        pageBuilder: (_, __, ___) => child,
        transitionDuration: Duration.zero,
        reverseTransitionDuration: Duration.zero,
      );
}
