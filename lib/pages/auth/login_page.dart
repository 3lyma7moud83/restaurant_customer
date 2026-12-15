import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

import '../../core/ui/app_motion.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../../core/localization/app_localizations.dart';
import '../../core/errors/error_handler.dart';
import '../../core/theme/app_theme.dart';
import '../../core/ui/app_components.dart';
import '../../core/ui/input_focus_guard.dart';
import '../../core/ui/responsive.dart';
import '../../services/google_auth_service.dart';
import '../../services/notifications/app_notification_service.dart';
import '../../services/profile_service.dart';
import '../home_page.dart';

enum _AuthMode { login, register }

enum _AuthAction { none, email, google }

class LoginPage extends StatefulWidget {
  const LoginPage({super.key, this.managedNavigation = false});

  /// Routes managed by the web router react to the auth event themselves.
  final bool managedNavigation;

  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage>
    with SingleTickerProviderStateMixin {
  final SupabaseClient _supabase = Supabase.instance.client;
  final ProfileService _profileService = ProfileService();
  final GoogleAuthService _googleAuthService = GoogleAuthService();

  final TextEditingController _emailController = TextEditingController();
  final TextEditingController _passwordController = TextEditingController();
  final TextEditingController _nameController = TextEditingController();
  final TextEditingController _phoneController = TextEditingController();

  final FocusNode _emailFocusNode = FocusNode();
  final FocusNode _passwordFocusNode = FocusNode();
  final FocusNode _nameFocusNode = FocusNode();
  final FocusNode _phoneFocusNode = FocusNode();
  final ScrollController _formScrollController = ScrollController();

  late final AnimationController _introController = AnimationController(
    vsync: this,
    duration: AppMotion.pageDuration,
  );
  bool _introStarted = false;
  late final StreamSubscription<AuthState> _authSubscription =
      _supabase.auth.onAuthStateChange.listen((event) {
    if (event.session?.user != null) {
      unawaited(_finishAuthSuccess());
    }
  });

  _AuthMode _mode = _AuthMode.login;
  _AuthAction _activeAction = _AuthAction.none;
  bool _loading = false;
  bool _navigated = false;
  String? _errorText;
  String? _successText;

  List<FocusNode> get _authFocusNodes => [
        _emailFocusNode,
        _passwordFocusNode,
        _nameFocusNode,
        _phoneFocusNode,
      ];

  @override
  void initState() {
    super.initState();
    for (final node in _authFocusNodes) {
      node.addListener(_handleAnyFieldFocusChange);
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (AppMotion.reduceMotion(context)) {
      _introController.value = 1;
      _introStarted = true;
    } else if (!_introStarted) {
      _introStarted = true;
      _introController.forward();
    }
  }

  void _handleAnyFieldFocusChange() {
    if (!_authFocusNodes.any((node) => node.hasFocus)) {
      return;
    }

    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) {
        return;
      }
      final focusedContext = FocusManager.instance.primaryFocus?.context;
      if (focusedContext == null) {
        return;
      }

      Scrollable.ensureVisible(
        focusedContext,
        alignment: 0.24,
        duration: AppMotion.duration(context, AppMotion.contentDuration),
        curve: AppTheme.emphasizedCurve,
      );
    });
  }

  @override
  void dispose() {
    _authSubscription.cancel();
    _introController.dispose();
    _formScrollController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _nameController.dispose();
    _phoneController.dispose();
    for (final node in _authFocusNodes) {
      node.removeListener(_handleAnyFieldFocusChange);
    }
    _emailFocusNode.dispose();
    _passwordFocusNode.dispose();
    _nameFocusNode.dispose();
    _phoneFocusNode.dispose();
    super.dispose();
  }

  Future<void> _loginWithEmail() async {
    final email = _emailController.text.trim();
    final password = _passwordController.text.trim();
    if (!_isValidEmail(email)) {
      _setFeedback(error: context.tr('auth.invalid_email'));
      return;
    }
    if (password.isEmpty) {
      _setFeedback(error: context.tr('auth.password_required'));
      return;
    }

    await _runAuthAction(_AuthAction.email, () async {
      await _supabase.auth.signInWithPassword(
        email: email,
        password: password,
      );
      await _profileService.getOrCreateProfile();
      await AppNotificationService.instance.syncTokenIfPossible();
      await _finishAuthSuccess();
    });
  }

  Future<void> _registerWithEmail() async {
    final name = _nameController.text.trim();
    final phone = _phoneController.text.trim();
    final email = _emailController.text.trim();
    final password = _passwordController.text.trim();

    if (name.isEmpty) {
      _setFeedback(error: context.tr('auth.name_required'));
      return;
    }
    if (phone.length < 8) {
      _setFeedback(error: context.tr('auth.invalid_phone'));
      return;
    }
    if (!_isValidEmail(email)) {
      _setFeedback(error: context.tr('auth.invalid_email'));
      return;
    }
    if (password.isEmpty) {
      _setFeedback(error: context.tr('auth.password_required'));
      return;
    }

    await _runAuthAction(_AuthAction.email, () async {
      final response = await _supabase.auth.signUp(
        email: email,
        password: password,
        data: {
          'name': name,
          'phone': phone,
        },
      );

      if (response.session == null) {
        if (!mounted) {
          return;
        }
        setState(() {
          _loading = false;
          _mode = _AuthMode.login;
          _successText = context.tr('auth.account_created_check_email');
          _errorText = null;
        });
        return;
      }

      await _profileService.updateProfile(
        name: name,
        phone: phone,
      );
      await AppNotificationService.instance.syncTokenIfPossible();
      await _finishAuthSuccess();
    });
  }

  Future<void> _loginWithGoogle() async {
    await _runAuthAction(_AuthAction.google, () async {
      final cancelledMessage = context.tr('auth.google_cancelled');
      final redirectingMessage = context.tr('auth.google_redirecting');
      final result = await _googleAuthService.signIn();
      if (!mounted) {
        return;
      }
      switch (result.status) {
        case GoogleAuthStatus.cancelled:
          _setFeedback(error: result.message ?? cancelledMessage);
          return;
        case GoogleAuthStatus.redirecting:
          _setFeedback(
            success: redirectingMessage,
          );
          return;
        case GoogleAuthStatus.success:
          await AppNotificationService.instance.syncTokenIfPossible();
          await _finishAuthSuccess();
          return;
        case GoogleAuthStatus.failed:
          _setFeedback(
            error: result.message ?? context.tr('auth.google_failed_generic'),
          );
          return;
      }
    });
  }

  Future<void> _runAuthAction(
    _AuthAction action,
    Future<void> Function() actionHandler,
  ) async {
    if (_loading) {
      return;
    }

    setState(() {
      _loading = true;
      _activeAction = action;
      _errorText = null;
      _successText = null;
    });

    try {
      await actionHandler();
    } on AuthException catch (error, stack) {
      final appError = await ErrorHandler.handle(
        error: error,
        stackTrace: stack,
        module: 'login_page.auth_exception',
        screen: 'login_page',
        action: action.name,
        showToUser: false,
      );
      _setFeedback(error: appError.userMessage);
    } catch (error, stack) {
      final appError = await ErrorHandler.handle(
        error: error,
        stackTrace: stack,
        module: 'login_page.auth_action',
        screen: 'login_page',
        action: action.name,
        showToUser: false,
      );
      _setFeedback(error: appError.userMessage);
    } finally {
      if (mounted && !_navigated) {
        setState(() {
          _loading = false;
          _activeAction = _AuthAction.none;
        });
      }
    }
  }

  Future<void> _finishAuthSuccess() async {
    if (!mounted || _navigated) {
      return;
    }
    _navigated = true;

    if (mounted) {
      setState(() {
        _loading = false;
        _activeAction = _AuthAction.none;
        _errorText = null;
        _successText = context.tr('auth.login_success');
      });
    }

    await InputFocusGuard.prepareForUiTransition(context: context);
    if (!mounted) {
      return;
    }

    if (widget.managedNavigation) {
      return;
    }
    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
      return;
    }

    navigator.pushAndRemoveUntil(
      AppTheme.platformPageRoute(builder: (_) => const HomePage()),
      (_) => false,
    );
  }

  void _setFeedback({
    String? error,
    String? success,
  }) {
    if (!mounted) {
      return;
    }
    setState(() {
      _errorText = error;
      _successText = success;
    });
  }

  bool _isValidEmail(String email) {
    return RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(email);
  }

  void _handleBackNavigation() {
    unawaited(_handleBackNavigationInternal());
  }

  Future<void> _handleBackNavigationInternal() async {
    await InputFocusGuard.prepareForUiTransition(context: context);
    if (!mounted) {
      return;
    }

    final navigator = Navigator.of(context);
    if (navigator.canPop()) {
      navigator.pop();
      return;
    }

    navigator.pushAndRemoveUntil(
      AppTheme.platformPageRoute(builder: (_) => const HomePage()),
      (_) => false,
    );
  }

  void _handleModeChanged(_AuthMode? nextMode) {
    if (_loading || nextMode == null || nextMode == _mode) {
      return;
    }
    unawaited(_switchMode(nextMode));
  }

  Future<void> _switchMode(_AuthMode nextMode) async {
    await InputFocusGuard.prepareForUiTransition(context: context);
    if (!mounted || _loading || nextMode == _mode) {
      return;
    }

    setState(() {
      _mode = nextMode;
      _errorText = null;
      _successText = null;
    });
  }

  @override
  Widget build(BuildContext context) {
    final animation = _introController.drive(
      CurveTween(curve: AppTheme.emphasizedCurve),
    );

    return Scaffold(
      resizeToAvoidBottomInset: true,
      backgroundColor: Theme.of(context).scaffoldBackgroundColor,
      body: Stack(
        children: [
          const IgnorePointer(child: _LoginBackground()),
          SafeArea(
            child: FadeTransition(
              opacity: animation,
              child: SlideTransition(
                position: Tween<Offset>(
                  begin: const Offset(0, 0.08),
                  end: Offset.zero,
                ).animate(animation),
                child: LayoutBuilder(
                  builder: (context, viewportConstraints) {
                    final mediaQuery = MediaQuery.of(context);
                    final view = View.of(context);
                    final width = viewportConstraints.maxWidth;
                    final bottomInset = math.max(
                      mediaQuery.viewInsets.bottom,
                      view.viewInsets.bottom / view.devicePixelRatio,
                    );
                    final keyboardVisible = bottomInset > 0 ||
                        (!kIsWeb &&
                            defaultTargetPlatform == TargetPlatform.android &&
                            viewportConstraints.maxHeight < 1100);
                    final isCompact = width < 360;
                    final basePadding = AppResponsive.pagePadding(width);
                    final formMaxWidth = width >= 1024
                        ? 560.0
                        : width >= 700
                            ? 520.0
                            : 460.0;
                    final cardPadding = EdgeInsets.all(
                      isCompact ? 16 : (width >= 900 ? 24 : 22),
                    );
                    final segmentHorizontalPadding = isCompact ? 12.0 : 18.0;
                    final contentPadding = EdgeInsets.fromLTRB(
                      basePadding.left,
                      keyboardVisible ? 10 : 16,
                      basePadding.right,
                      (kIsWeb ? 22.0 : 14.0) + (bottomInset * 0.18),
                    );
                    final minHeight = (viewportConstraints.maxHeight -
                            contentPadding.vertical)
                        .clamp(0.0, double.infinity);

                    return SingleChildScrollView(
                      controller: _formScrollController,
                      physics: AppTheme.bouncingScrollPhysics,
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.manual,
                      padding: contentPadding,
                      child: ConstrainedBox(
                        constraints: BoxConstraints(minHeight: minHeight),
                        child: Center(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(maxWidth: formMaxWidth),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                Align(
                                  alignment: AlignmentDirectional.centerStart,
                                  child: IconButton(
                                    onPressed: _handleBackNavigation,
                                    icon: const Icon(Icons.arrow_back_rounded),
                                  ),
                                ),
                                if (!keyboardVisible) ...[
                                  const SizedBox(height: 12),
                                  const _LoginHero(),
                                  const SizedBox(height: 24),
                                ] else
                                  const SizedBox(height: 6),
                                AppCard(
                                  padding: cardPadding,
                                  child: AutofillGroup(
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        AppText(
                                          context.tr('auth.title'),
                                          role: AppTextRole.title,
                                          align: TextAlign.right,
                                        ),
                                        const SizedBox(height: 8),
                                        AppText(
                                          _mode == _AuthMode.login
                                              ? context.tr(
                                                  'auth.subtitle_login',
                                                )
                                              : context.tr(
                                                  'auth.subtitle_register',
                                                ),
                                          role: AppTextRole.caption,
                                          align: TextAlign.right,
                                        ),
                                        const SizedBox(height: 18),
                                        Directionality(
                                          textDirection: TextDirection.ltr,
                                          child:
                                              CupertinoSlidingSegmentedControl<
                                                  _AuthMode>(
                                            groupValue: _mode,
                                            onValueChanged: _handleModeChanged,
                                            children: {
                                              _AuthMode.login: Padding(
                                                padding: EdgeInsets.symmetric(
                                                  horizontal:
                                                      segmentHorizontalPadding,
                                                  vertical: 8,
                                                ),
                                                child: Text(
                                                  context.tr('auth.login_tab'),
                                                ),
                                              ),
                                              _AuthMode.register: Padding(
                                                padding: EdgeInsets.symmetric(
                                                  horizontal:
                                                      segmentHorizontalPadding,
                                                  vertical: 8,
                                                ),
                                                child: Text(
                                                  context.tr(
                                                    'auth.register_tab',
                                                  ),
                                                ),
                                              ),
                                            },
                                          ),
                                        ),
                                        const SizedBox(height: 20),
                                        if (_mode == _AuthMode.register) ...[
                                          AppInput(
                                            controller: _nameController,
                                            focusNode: _nameFocusNode,
                                            label: context.tr('auth.name'),
                                            hint: context.tr('auth.name_hint'),
                                            prefixIcon: CupertinoIcons.person,
                                            textInputAction:
                                                TextInputAction.next,
                                            onSubmitted: (_) =>
                                                _phoneFocusNode.requestFocus(),
                                          ),
                                          const SizedBox(height: 14),
                                          AppInput(
                                            controller: _phoneController,
                                            focusNode: _phoneFocusNode,
                                            label: context.tr('auth.phone'),
                                            hint: context.tr(
                                              'auth.phone_hint',
                                            ),
                                            prefixIcon: CupertinoIcons.phone,
                                            keyboardType: TextInputType.phone,
                                            textInputAction:
                                                TextInputAction.next,
                                            onSubmitted: (_) =>
                                                _emailFocusNode.requestFocus(),
                                          ),
                                          const SizedBox(height: 14),
                                        ],
                                        AppInput(
                                          controller: _emailController,
                                          focusNode: _emailFocusNode,
                                          label: context.tr('auth.email'),
                                          hint: 'name@example.com',
                                          prefixIcon: CupertinoIcons.mail,
                                          keyboardType:
                                              TextInputType.emailAddress,
                                          textInputAction: TextInputAction.next,
                                          onSubmitted: (_) =>
                                              _passwordFocusNode.requestFocus(),
                                        ),
                                        const SizedBox(height: 14),
                                        AppInput(
                                          controller: _passwordController,
                                          focusNode: _passwordFocusNode,
                                          label: context.tr('auth.password'),
                                          hint: '••••••••',
                                          prefixIcon: CupertinoIcons.lock,
                                          obscureText: true,
                                          textInputAction: TextInputAction.done,
                                          onSubmitted: (_) =>
                                              _mode == _AuthMode.login
                                                  ? _loginWithEmail()
                                                  : _registerWithEmail(),
                                        ),
                                        if (_errorText != null ||
                                            _successText != null) ...[
                                          const SizedBox(height: 16),
                                          _FeedbackBanner(
                                            message:
                                                _errorText ?? _successText!,
                                            isError: _errorText != null,
                                          ),
                                        ],
                                        const SizedBox(height: 18),
                                        AppButton(
                                          label: _mode == _AuthMode.login
                                              ? context.tr(
                                                  'auth.login_button',
                                                )
                                              : context.tr(
                                                  'auth.create_account_button',
                                                ),
                                          loading: _loading &&
                                              _activeAction ==
                                                  _AuthAction.email,
                                          onPressed: _mode == _AuthMode.login
                                              ? _loginWithEmail
                                              : _registerWithEmail,
                                        ),
                                        const SizedBox(height: 12),
                                        Row(
                                          children: [
                                            const Expanded(
                                              child: Divider(),
                                            ),
                                            Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                horizontal: 12,
                                              ),
                                              child: AppText(
                                                context.tr('common.or'),
                                                role: AppTextRole.caption,
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onSurfaceVariant,
                                              ),
                                            ),
                                            const Expanded(
                                              child: Divider(),
                                            ),
                                          ],
                                        ),
                                        const SizedBox(height: 12),
                                        AppButton(
                                          label: context.tr(
                                            'auth.continue_google',
                                          ),
                                          variant: AppButtonVariant.secondary,
                                          icon: const Icon(
                                            CupertinoIcons.globe,
                                          ),
                                          loading: _loading &&
                                              _activeAction ==
                                                  _AuthAction.google,
                                          onPressed: _loading
                                              ? null
                                              : _loginWithGoogle,
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                                Padding(
                                  padding: EdgeInsets.only(
                                    top: keyboardVisible ? 12 : 18,
                                  ),
                                  child: AppText(
                                    context.tr('auth.terms'),
                                    role: AppTextRole.caption,
                                    align: TextAlign.center,
                                    color: Theme.of(context)
                                        .colorScheme
                                        .onSurfaceVariant,
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  },
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _LoginBackground extends StatelessWidget {
  const _LoginBackground();

  @override
  Widget build(BuildContext context) {
    return Stack(
      children: [
        Positioned(
          top: -120,
          right: -40,
          child: Container(
            width: 220,
            height: 220,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color:
                  Theme.of(context).colorScheme.primary.withValues(alpha: 0.10),
            ),
          ),
        ),
        Positioned(
          left: -80,
          bottom: 120,
          child: Container(
            width: 180,
            height: 180,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: Theme.of(context)
                  .colorScheme
                  .onSurface
                  .withValues(alpha: 0.035),
            ),
          ),
        ),
      ],
    );
  }
}

class _LoginHero extends StatelessWidget {
  const _LoginHero();

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        Align(
          alignment: Alignment.centerRight,
          child: Container(
            width: 74,
            height: 74,
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              borderRadius: BorderRadius.circular(26),
              boxShadow: [
                BoxShadow(
                  color: AppTheme.colorsOf(context).shadow,
                  blurRadius: 24,
                  offset: Offset(0, 16),
                ),
              ],
            ),
            child: Icon(
              CupertinoIcons.bag_fill,
              color: Theme.of(context).colorScheme.primary,
              size: 34,
            ),
          ),
        ),
        const SizedBox(height: 18),
        AppText(
          context.tr('auth.hero_title'),
          role: AppTextRole.hero,
          align: TextAlign.right,
        ),
        const SizedBox(height: 10),
        AppText(
          context.tr('auth.hero_subtitle'),
          role: AppTextRole.body,
          align: TextAlign.right,
          color: Theme.of(context).colorScheme.onSurfaceVariant,
        ),
      ],
    );
  }
}

class _FeedbackBanner extends StatelessWidget {
  const _FeedbackBanner({
    required this.message,
    required this.isError,
  });

  final String message;
  final bool isError;

  @override
  Widget build(BuildContext context) {
    return AppCard(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      radius: 22,
      backgroundColor: isError
          ? AppTheme.colorsOf(context).dangerContainer
          : AppTheme.colorsOf(context).successContainer,
      borderColor: isError
          ? AppTheme.colorsOf(context).danger
          : AppTheme.colorsOf(context).success,
      child: Row(
        children: [
          Flexible(
            fit: FlexFit.loose,
            child: AppText(
              message,
              role: AppTextRole.caption,
              align: TextAlign.right,
              color: isError
                  ? AppTheme.colorsOf(context).danger
                  : AppTheme.colorsOf(context).success,
            ),
          ),
          const SizedBox(width: 10),
          Icon(
            isError
                ? CupertinoIcons.exclamationmark_circle
                : CupertinoIcons.check_mark_circled_solid,
            color: isError
                ? AppTheme.colorsOf(context).danger
                : AppTheme.colorsOf(context).success,
            size: 18,
          ),
        ],
      ),
    );
  }
}
