import 'dart:async';
import 'dart:ui';

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'core/auth/oauth_callback_cleaner.dart';
import 'core/config/mapbox_setup.dart';
import 'core/navigation/customer_web_router.dart';
import 'core/localization/app_localizations.dart';
import 'core/localization/locale_controller.dart';
import 'core/config/env.dart';
import 'core/services/error_logger.dart';
import 'core/theme/app_theme.dart';
import 'core/theme/theme_controller.dart';
import 'core/ui/web_startup_splash.dart';
import 'core/ui/app_motion.dart';
import 'cart/cart_provider.dart';
import 'cart/cart_page.dart';
import 'pages/restaurant_menu_page.dart';
import 'pages/order_details_page.dart';
import 'pages/order_tracking_page.dart';
import 'pages/order_chat_page.dart';
import 'pages/delivery_issue_page.dart';
import 'services/restaurants_service.dart';
import 'services/orders_service.dart';
import 'pages/home_page.dart';
import 'pages/app_content_page.dart';
import 'pages/terms_page.dart';
import 'pages/auth/login_page.dart';
import 'pages/auth/widgets/profile_page.dart';
import 'pages/orders_page.dart';
import 'pages/restaurants_page.dart';
import 'pages/splash_video_screen.dart';
import 'services/app_content_service.dart';
import 'services/notifications/app_notification_service.dart';
import 'services/session_manager.dart';
import 'features/discovery/discovery_scope.dart';
import 'features/discovery/discovery_pages.dart';
import 'features/discovery/inbox_page.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (kIsWeb) usePathUrlStrategy();
  _bootstrapLog('Widgets binding initialized.');
  _configureGlobalErrorHandling();
  _bootstrapLog('Global error handling configured.');

  // Paint immediately while the existing bootstrap restores the session.
  // The splash covers the destination; it never replaces its Navigator route.
  runApp(SplashVideoScreen<_StartupConfiguration>(
    initialization: _prepareStartup(),
    destinationBuilder: (context, startup) => CustomerApp(
      bootstrapResult: startup.result,
      initialThemeMode: startup.themeMode,
    ),
    errorBuilder: (context, error, stack) => const CustomerApp(
      bootstrapResult: BootstrapResult.fail('app.bootstrap_env_error'),
    ),
  ));
  _bootstrapLog('runApp executed.');
}

Future<_StartupConfiguration> _prepareStartup() async {
  final results = await Future.wait<Object>([
    _bootstrap(),
    ThemeController.loadInitialMode(),
  ]);
  final bootstrapResult = results[0] as BootstrapResult;
  final initialThemeMode = results[1] as ThemeMode;
  _bootstrapLog(
    'Bootstrap completed. ok=${bootstrapResult.ok}, '
    'message=${bootstrapResult.message ?? 'none'}.',
  );
  return _StartupConfiguration(bootstrapResult, initialThemeMode);
}

class _StartupConfiguration {
  const _StartupConfiguration(this.result, this.themeMode);

  final BootstrapResult result;
  final ThemeMode themeMode;
}

class CustomerApp extends StatefulWidget {
  const CustomerApp({
    super.key,
    required this.bootstrapResult,
    this.initialThemeMode = ThemeMode.light,
  });

  final BootstrapResult bootstrapResult;
  final ThemeMode initialThemeMode;

  @override
  State<CustomerApp> createState() => _CustomerAppState();
}

class _CustomerAppState extends State<CustomerApp> {
  late final LocaleController _localeController = LocaleController();
  late final ThemeController _themeController = ThemeController(
    initialMode: widget.initialThemeMode,
  );
  CustomerWebRouter? _webRouter;

  @override
  void initState() {
    super.initState();
    unawaited(_localeController.initialize());
    if (kIsWeb) clearOAuthCallbackParameters();
    if (kIsWeb && widget.bootstrapResult.ok) {
      final auth = Supabase.instance.client.auth;
      final sessionManager = SessionManager.instance;
      final router = CustomerWebRouter(
        navigatorKey: SessionManager.navigatorKey,
        initialSession: _routeSession(auth.currentSession),
        sessionChanges: auth.onAuthStateChange.map(
          (state) => _routeSession(state.session),
        ),
        validateSession: () async =>
            _routeSession(await sessionManager.ensureValidSession()),
        buildPage: _webPage,
        onSessionReady: AppNotificationService
            .instance.markUiReadyForNotificationNavigation,
      );
      _webRouter = router;
      sessionManager.onLoginRequired = router.requireLogin;
      AppNotificationService.instance.captureInitialWebLaunchNotificationTap();
    }
    // FCM can deliver an initial-message tap before MaterialApp has created
    // its Navigator. Release the notification service's pending tap queue only
    // after that first frame, so startup/auth restoration cannot discard the
    // intended order route.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // The HTML splash overlay is above Flutter's surface. Signal only after
      // Flutter has rendered its first frame so a successful bootstrap cannot
      // leave a black document-level overlay over the running application.
      // This is a no-op on non-web platforms via the conditional export.
      notifyWebStartupSplashReady();

      if (!mounted || !widget.bootstrapResult.ok) {
        return;
      }
      AppNotificationService.instance.markUiReadyForNotificationNavigation();
      unawaited(AppNotificationService.instance.initialize());
    });
  }

  @override
  void dispose() {
    if (_webRouter case final router?) {
      if (SessionManager.instance.onLoginRequired == router.requireLogin) {
        SessionManager.instance.onLoginRequired = null;
      }
      router.dispose();
    }
    _localeController.dispose();
    _themeController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return CartProviderWrapper(
      child: AppThemeScope(
        controller: _themeController,
        child: AppLocaleScope(
          controller: _localeController,
          child: AnimatedBuilder(
            animation: Listenable.merge([_localeController, _themeController]),
            builder: (context, _) {
              if (_webRouter case final router?) {
                return MaterialApp.router(
                  routerDelegate: router,
                  routeInformationParser: const CustomerRouteParser(),
                  scaffoldMessengerKey: ErrorLogger.scaffoldMessengerKey,
                  debugShowCheckedModeBanner: false,
                  builder: (context, child) => DiscoveryHost(child: child!),
                  title: 'delivery-mat3mk',
                  theme: AppTheme.light(),
                  darkTheme: AppTheme.dark(),
                  themeMode: _themeController.themeMode,
                  themeAnimationStyle: AppMotion.overlayStyle(context),
                  scrollBehavior: const _AppScrollBehavior(),
                  locale: _localeController.locale,
                  supportedLocales: AppLocalizations.supportedLocales,
                  localizationsDelegates: _localizationsDelegates,
                );
              }
              return MaterialApp(
                navigatorKey: SessionManager.navigatorKey,
                scaffoldMessengerKey: ErrorLogger.scaffoldMessengerKey,
                debugShowCheckedModeBanner: false,
                builder: widget.bootstrapResult.ok
                    ? (context, child) => DiscoveryHost(child: child!)
                    : null,
                title: 'delivery-mat3mk',
                theme: AppTheme.light(),
                darkTheme: AppTheme.dark(),
                themeMode: _themeController.themeMode,
                themeAnimationStyle: AppMotion.overlayStyle(context),
                scrollBehavior: const _AppScrollBehavior(),
                locale: _localeController.locale,
                supportedLocales: AppLocalizations.supportedLocales,
                localizationsDelegates: _localizationsDelegates,
                home: widget.bootstrapResult.ok
                    ? const _SessionGate()
                    : _BootstrapErrorScreen(
                        messageKey: widget.bootstrapResult.message ??
                            ErrorLogger.userMessage,
                      ),
              );
            },
          ),
        ),
      ),
    );
  }
}

const _localizationsDelegates = [
  AppLocalizations.delegate,
  GlobalMaterialLocalizations.delegate,
  GlobalWidgetsLocalizations.delegate,
  GlobalCupertinoLocalizations.delegate,
];

CustomerRouteSession? _routeSession(Session? session) {
  if (session == null) return null;
  return (
    userId: session.user.id,
    expiresAt: DateTime.fromMillisecondsSinceEpoch(
      (session.expiresAt ?? 0) * 1000,
      isUtc: true,
    ),
  );
}

Widget _webPage(CustomerLocation location) => switch (location.route) {
      CustomerRoute.home => const HomePage(),
      CustomerRoute.login => const LoginPage(managedNavigation: true),
      CustomerRoute.restaurants => const RestaurantsPage(),
      CustomerRoute.search => const CatalogSearchPage(),
      CustomerRoute.orders => const OrdersPage(),
      CustomerRoute.profile => const ProfilePage(),
      CustomerRoute.favorites => const FavoritesPage(),
      CustomerRoute.notifications => const InboxPage(),
      CustomerRoute.support => _webContent(
          AppContentSection.supportSettings,
          'drawer.support',
        ),
      CustomerRoute.privacy => _webContent(
          AppContentSection.privacyPolicy,
          'drawer.privacy',
        ),
      CustomerRoute.security => _webContent(
          AppContentSection.securityPolicy,
          'drawer.security',
        ),
      CustomerRoute.terms => const TermsPage(),
      CustomerRoute.menu ||
      CustomerRoute.product ||
      CustomerRoute.category =>
        _RouteResource(
          load: () => _loadRestaurantRoute(location),
          page: (row) {
            final manager = RestaurantsService.managerIdOf(row);
            if (manager.isEmpty ||
                RestaurantsService.restaurantIdOf(row) != location.id) {
              return const _UnknownPage();
            }
            return RestaurantMenuPage(
              managerId: manager,
              restaurantId: location.id!,
              restaurantName: RestaurantsService.restaurantNameOf(row),
              initialItemId: location.route == CustomerRoute.product
                  ? location.child
                  : null,
              initialCategoryId: row['_routeCategory'] as String?,
            );
          },
        ),
      CustomerRoute.cart => Builder(
          builder: (context) => CartPage(
              restaurantId: CartProvider.read(context).restaurantId ?? '')),
      CustomerRoute.order ||
      CustomerRoute.tracking ||
      CustomerRoute.chat ||
      CustomerRoute.issue =>
        _RouteResource(
          load: () =>
              OrdersService.getOrderById(location.id!, forceRefresh: true),
          page: (row) {
            final owner = Supabase.instance.client.auth.currentUser?.id;
            if (owner == null || row['customer_id'] != owner) {
              return const _UnknownPage();
            }
            return switch (location.route) {
              CustomerRoute.tracking =>
                OrderTrackingPage(orderId: location.id!),
              CustomerRoute.chat => OrderChatPage(orderId: location.id!),
              CustomerRoute.issue => const {
                  'awaiting_customer_confirmation',
                  'customer_waiting_confirmation'
                }.contains(row['status'])
                    ? DeliveryIssuePage(order: row)
                    : const _UnknownPage(),
              _ => OrderDetailsPage(orderId: location.id!),
            };
          },
        ),
      CustomerRoute.notFound => const _UnknownPage(),
    };

Future<Map<String, dynamic>?> _loadRestaurantRoute(
    CustomerLocation location) async {
  final id = location.id!;
  final restaurant = Supabase.instance.client.auth.currentUser == null
      ? await RestaurantsService.getPublicRestaurantForLink(id)
      : await RestaurantsService.getRestaurantDetails(id);
  if (restaurant == null) return null;
  if (location.child == null) return restaurant;
  final item = location.route == CustomerRoute.product;
  final selected = await Supabase.instance.client
      .from(item ? 'items' : 'categories')
      .select(item ? 'category_id' : 'id')
      .eq(item ? 'restaurant_id' : 'manager_id',
          item ? id : RestaurantsService.managerIdOf(restaurant))
      .eq('id', location.child!)
      .maybeSingle();
  final category = selected?[item ? 'category_id' : 'id'];
  return category is String
      ? {...restaurant, '_routeCategory': category}
      : null;
}

Widget _webContent(AppContentSection section, String titleKey) => Builder(
      builder: (context) => AppContentPage(
        section: section,
        fallbackTitle: context.tr(titleKey),
      ),
    );

class _RouteResource extends StatefulWidget {
  const _RouteResource({required this.load, required this.page});

  final Future<Map<String, dynamic>?> Function() load;
  final Widget Function(Map<String, dynamic>) page;

  @override
  State<_RouteResource> createState() => _RouteResourceState();
}

class _RouteResourceState extends State<_RouteResource> {
  late final Future<Map<String, dynamic>?> _resource = widget.load();

  @override
  Widget build(BuildContext context) => FutureBuilder(
        future: _resource,
        builder: (context, snapshot) {
          if (snapshot.connectionState != ConnectionState.done) {
            return const Scaffold(
                body: Center(child: CircularProgressIndicator()));
          }
          final row = snapshot.data;
          return row == null ? const _UnknownPage() : widget.page(row);
        },
      );
}

class _UnknownPage extends StatelessWidget {
  const _UnknownPage();

  @override
  Widget build(BuildContext context) {
    final arabic = Localizations.localeOf(context).languageCode == 'ar';
    return Scaffold(
      appBar:
          AppBar(title: Text(arabic ? 'الصفحة غير موجودة' : 'Page not found')),
      body: Center(
        child: TextButton(
          onPressed: () => Navigator.of(context).maybePop(),
          child: Text(arabic ? 'الصفحة الرئيسية' : 'Home'),
        ),
      ),
    );
  }
}

class BootstrapResult {
  const BootstrapResult._({
    required this.ok,
    this.message,
  });

  final bool ok;
  final String? message;

  const BootstrapResult.ok() : this._(ok: true);
  const BootstrapResult.fail(String message)
      : this._(ok: false, message: message);
}

void _configureGlobalErrorHandling() {
  FlutterError.onError = (details) {
    FlutterError.presentError(details);
    unawaited(
      ErrorLogger.logError(
        module: 'main.flutter_error',
        error: details.exception,
        stack: details.stack,
      ),
    );
    ErrorLogger.showUserMessage();
  };

  PlatformDispatcher.instance.onError = (error, stack) {
    unawaited(
      ErrorLogger.logError(
        module: 'main.platform_dispatcher',
        error: error,
        stack: stack,
      ),
    );
    ErrorLogger.showUserMessage();
    return true;
  };
}

Future<BootstrapResult> _bootstrap() async {
  _bootstrapLog('Loading environment assets...');
  try {
    await AppEnv.load();
    _bootstrapLog(
      'Environment loaded from ${AppEnv.loadedFile} '
      '(APP_ENV=${AppEnv.environment}).',
    );
  } catch (error, stack) {
    _bootstrapLog('Environment load failed: $error');
    await ErrorLogger.logError(
      module: 'bootstrap.app_env.load',
      error: error,
      stack: stack,
    );
    return const BootstrapResult.fail('app.bootstrap_env_error');
  }

  _bootstrapLog('Configuring map provider...');
  try {
    final configured = await configureMapboxAccessToken(AppEnv.mapboxToken);
    if (configured) {
      _bootstrapLog('Mapbox native token configured.');
    } else {
      _bootstrapLog('Mapbox native SDK skipped on this platform.');
    }
  } catch (error, stack) {
    _bootstrapLog('Mapbox token setup failed: $error');
    await ErrorLogger.logError(
      module: 'bootstrap.mapbox.setAccessToken',
      error: error,
      stack: stack,
    );
  }

  _bootstrapLog('Initializing Supabase...');
  try {
    if (!_isSupabaseInitialized()) {
      await Supabase.initialize(
        url: AppEnv.supabaseUrl,
        publishableKey: AppEnv.supabaseAnonKey,
        authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: true,
          detectSessionInUri: true,
        ),
      );
      _bootstrapLog('Supabase initialized.');
    } else {
      _bootstrapLog('Supabase already initialized.');
    }
  } catch (error, stack) {
    _bootstrapLog('Supabase initialization failed: $error');
    await ErrorLogger.logError(
      module: 'bootstrap.supabase.initialize',
      error: error,
      stack: stack,
    );
    return const BootstrapResult.fail('app.bootstrap_supabase_error');
  }

  _bootstrapLog('Initializing session manager...');
  try {
    await SessionManager.instance.initialize();
    _bootstrapLog('Session manager initialized.');
  } catch (error, stack) {
    _bootstrapLog('Session manager initialization failed: $error');
    await ErrorLogger.logError(
      module: 'bootstrap.session_manager.initialize',
      error: error,
      stack: stack,
    );
    return const BootstrapResult.fail('app.bootstrap_session_error');
  }

  // Restore pending error reports even when this launch has no new errors.
  try {
    await ErrorLogger.initialize();
  } catch (_) {
    _bootstrapLog('Error reporting initialization failed.');
  }

  return const BootstrapResult.ok();
}

bool _isSupabaseInitialized() {
  try {
    Supabase.instance.client;
    return true;
  } catch (_) {
    return false;
  }
}

void _bootstrapLog(String message) {
  debugPrint('[bootstrap] $message');
}

class _BootstrapErrorScreen extends StatelessWidget {
  const _BootstrapErrorScreen({
    required this.messageKey,
  });

  final String messageKey;

  @override
  Widget build(BuildContext context) {
    final resolvedMessage =
        messageKey.startsWith('app.') ? context.tr(messageKey) : messageKey;
    return Scaffold(
      appBar: AppBar(title: Text(context.tr('app.bootstrap_failed_title'))),
      body: Padding(
        padding: const EdgeInsets.all(16),
        child: Text(
          resolvedMessage,
          style: const TextStyle(fontSize: 15),
        ),
      ),
    );
  }
}

class _SessionGate extends StatelessWidget {
  const _SessionGate();

  @override
  Widget build(BuildContext context) {
    final client = Supabase.instance.client;

    return StreamBuilder<AuthState>(
      stream: client.auth.onAuthStateChange,
      builder: (context, _) => const HomePage(),
    );
  }
}

class _AppScrollBehavior extends MaterialScrollBehavior {
  const _AppScrollBehavior();

  @override
  ScrollPhysics getScrollPhysics(BuildContext context) {
    return AppTheme.bouncingScrollPhysics;
  }

  @override
  Set<PointerDeviceKind> get dragDevices => const {
        PointerDeviceKind.touch,
        PointerDeviceKind.mouse,
        PointerDeviceKind.stylus,
        PointerDeviceKind.invertedStylus,
        PointerDeviceKind.unknown,
      };

  @override
  Widget buildOverscrollIndicator(
    BuildContext context,
    Widget child,
    ScrollableDetails details,
  ) {
    return child;
  }
}
