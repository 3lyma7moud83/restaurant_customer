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
  notFound('/not-found');

  const CustomerRoute(this.path, {this.requiresSession = false});

  final String path;
  final bool requiresSession;
}

class CustomerRouteParser extends RouteInformationParser<CustomerRoute> {
  const CustomerRouteParser();

  @override
  Future<CustomerRoute> parseRouteInformation(
    RouteInformation routeInformation,
  ) {
    final path = routeInformation.uri.path.replaceFirst(RegExp(r'/+$'), '');
    return SynchronousFuture(
      CustomerRoute.values.firstWhere(
        (route) => route.path == (path.isEmpty ? '/' : path),
        orElse: () => CustomerRoute.notFound,
      ),
    );
  }

  @override
  RouteInformation restoreRouteInformation(CustomerRoute configuration) =>
      RouteInformation(uri: Uri(path: configuration.path));
}

typedef CustomerRouteSession = ({String userId, DateTime? expiresAt});

class CustomerWebRouter extends RouterDelegate<CustomerRoute>
    with ChangeNotifier, PopNavigatorRouterDelegateMixin<CustomerRoute> {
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
  final Widget Function(CustomerRoute) buildPage;
  final VoidCallback? onSessionReady;
  late final StreamSubscription<CustomerRouteSession?> _sessionSubscription;
  CustomerRoute _route = CustomerRoute.home;
  CustomerRouteSession? _verifiedSession;
  Timer? _expiryTimer;
  bool _checking = false;
  bool _allowGuestHome = true;
  bool _guest = false;
  bool _preservePublicStack = false;
  int _homeRevision = 0;
  int _validation = 0;

  @override
  CustomerRoute get currentConfiguration => _route;

  bool get hasVerifiedSession =>
      _verifiedSession != null && _isCurrent(_verifiedSession!);

  @override
  Future<void> setNewRoutePath(CustomerRoute configuration) {
    _route = configuration;
    _skipLoginIfSignedIn();
    return SynchronousFuture(null);
  }

  static bool open(BuildContext context, CustomerRoute route) {
    final router = Router.maybeOf(context);
    final delegate = router?.routerDelegate;
    if (delegate is! CustomerWebRouter) return false;
    Router.navigate(context, () {
      delegate.setNewRoutePath(route);
      delegate.notifyListeners();
    });
    return true;
  }

  void requireLogin() {
    if (!_route.requiresSession) _route = CustomerRoute.login;
    _updateSession(null, allowGuestHome: false);
  }

  void _skipLoginIfSignedIn() {
    if (_verifiedSession != null && _route == CustomerRoute.login) {
      _route = CustomerRoute.home;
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
            _route.requiresSession ||
            _route == CustomerRoute.login);
    final visibleRoute =
        userId == null && (_route.requiresSession || !canShowHome)
            ? CustomerRoute.login
            : _route;
    final pageKey = ValueKey((
      visibleRoute,
      visibleRoute.requiresSession ? userId : null,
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
              child: buildPage(CustomerRoute.home),
            ),
          if (visibleRoute != CustomerRoute.home)
            _CustomerPage(
              key: pageKey,
              child: buildPage(visibleRoute),
            ),
        ],
      ],
      onDidRemovePage: (page) {
        if (_route != CustomerRoute.home && page.key == pageKey) {
          _route = CustomerRoute.home;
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
