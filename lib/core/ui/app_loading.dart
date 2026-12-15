import 'package:flutter/material.dart';

import '../localization/app_localizations.dart';
import 'app_design.dart';
import 'app_motion.dart';

/// One ticker per placeholder group; never fetches data or delays content.
class AppShimmer extends StatefulWidget {
  const AppShimmer({super.key, required this.child});
  final Widget child;

  /// Freeze an outgoing placeholder while the existing content fade completes.
  static Widget switcherLayout(Widget? current, List<Widget> previous) => Stack(
        alignment: Alignment.center,
        children: [
          for (final child in previous)
            TickerMode(enabled: false, child: child),
          if (current != null) current,
        ],
      );

  @override
  State<AppShimmer> createState() => _AppShimmerState();
}

class _AppShimmerState extends State<AppShimmer>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final _controller = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 1600),
  );
  bool _enabled = false;
  bool _foreground = true;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _foreground = state == null || state == AppLifecycleState.resumed;
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _enabled = !AppMotion.reduceMotion(context) &&
        TickerMode.valuesOf(context).enabled &&
        (ModalRoute.isCurrentOf(context) ?? true);
    _syncTicker();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _foreground = state == AppLifecycleState.resumed;
    _syncTicker();
  }

  void _syncTicker() {
    if (_enabled && _foreground) {
      if (!_controller.isAnimating) _controller.repeat();
    } else {
      _controller.stop();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final dark = Theme.of(context).brightness == Brightness.dark;
    final direction = Directionality.of(context) == TextDirection.rtl ? -1 : 1;
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: AnimatedBuilder(
          animation: _controller,
          child: widget.child,
          builder: (context, child) {
            if (AppMotion.reduceMotion(context)) return child!;
            return ShaderMask(
              blendMode: BlendMode.srcATop,
              shaderCallback: (bounds) => LinearGradient(
                begin: Alignment((-2.5 + _controller.value * 5) * direction, 0),
                end: Alignment((-1.0 + _controller.value * 5) * direction, .2),
                colors: [
                  Colors.transparent,
                  Colors.white.withValues(alpha: dark ? .07 : .34),
                  Colors.transparent,
                ],
                stops: const [.15, .5, .85],
                tileMode: TileMode.clamp,
              ).createShader(bounds),
              child: child,
            );
          },
        ),
      ),
    );
  }
}

class AppSkeletonBlock extends StatelessWidget {
  const AppSkeletonBlock(
      {super.key, this.width, this.height = 12, this.radius = 6});
  const AppSkeletonBlock.circle({super.key, required double size})
      : width = size,
        height = size,
        radius = 999;
  final double? width;
  final double height;
  final double radius;

  @override
  Widget build(BuildContext context) => Container(
        width: width,
        height: height,
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surfaceContainerHighest,
          borderRadius: BorderRadius.circular(radius),
        ),
      );
}

/// Image bounds come from the real image slot, including its existing crop.
class AppImageSkeleton extends StatelessWidget {
  const AppImageSkeleton({super.key});
  @override
  Widget build(BuildContext context) => const AppShimmer(
        child: SizedBox.expand(child: AppSkeletonBlock(radius: 0)),
      );
}

enum AppSkeletonLayout {
  orders,
  orderDetails,
  tracking,
  profile,
  cart,
  article,
  chat
}

/// Layout-specific content shapes, kept separate from data and cache services.
class AppPageSkeleton extends StatelessWidget {
  const AppPageSkeleton({super.key, required this.layout});
  final AppSkeletonLayout layout;

  Widget _panel(BuildContext context, List<Widget> children) => Container(
        padding: const EdgeInsets.all(16),
        margin: const EdgeInsets.only(bottom: 16),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(AppDesign.cardRadius),
          border:
              Border.all(color: Theme.of(context).colorScheme.outlineVariant),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: children,
        ),
      );

  List<Widget> _lines({int count = 3}) => [
        for (var i = 0; i < count; i++) ...[
          AppSkeletonBlock(width: i.isEven ? 160 : 230),
          const SizedBox(height: 14),
        ],
      ];

  Widget _row() => Row(children: [
        const AppSkeletonBlock(width: 58, height: 58, radius: 14),
        const SizedBox(width: 12),
        Expanded(
            child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const AppSkeletonBlock(width: 130),
            const SizedBox(height: 12),
            const AppSkeletonBlock(width: 80)
          ],
        )),
      ]);

  @override
  Widget build(BuildContext context) {
    final panels = switch (layout) {
      AppSkeletonLayout.orders => [
          for (var i = 0; i < 3; i++)
            _panel(context, [
              _row(),
              const SizedBox(height: 20),
              ..._lines(count: 2),
            ]),
        ],
      AppSkeletonLayout.profile => [
          _panel(context, [
            const Center(child: AppSkeletonBlock.circle(size: 64)),
            const SizedBox(height: 20),
            ..._lines(count: 2)
          ]),
          for (var i = 0; i < 2; i++)
            _panel(context, [
              const AppSkeletonBlock(width: 120, height: 16),
              const SizedBox(height: 20),
              const AppSkeletonBlock(height: 52, radius: 14),
              const SizedBox(height: 12),
              const AppSkeletonBlock(height: 52, radius: 14),
              const SizedBox(height: 16),
              const AppSkeletonBlock(height: 48, radius: 16),
            ]),
        ],
      AppSkeletonLayout.chat => [
          for (var i = 0; i < 5; i++)
            Align(
              alignment: i.isEven
                  ? AlignmentDirectional.centerStart
                  : AlignmentDirectional.centerEnd,
              child: Padding(
                  padding: const EdgeInsets.only(bottom: 16),
                  child: AppSkeletonBlock(
                      width: i.isEven ? 220 : 160, height: 48, radius: 16)),
            ),
        ],
      AppSkeletonLayout.article => [
          _panel(context, [_row()]),
          _panel(context, [..._lines(count: 10)]),
        ],
      AppSkeletonLayout.orderDetails ||
      AppSkeletonLayout.tracking ||
      AppSkeletonLayout.cart =>
        [
          _panel(context,
              [_row(), const SizedBox(height: 20), ..._lines(count: 2)]),
          if (layout == AppSkeletonLayout.tracking)
            _panel(context, [
              const AppSkeletonBlock(height: 180, radius: 16),
              const SizedBox(height: 16),
              ..._lines(count: 2),
            ]),
          _panel(context, [
            for (var i = 0; i < 3; i++) ...[
              _row(),
              const SizedBox(height: 16),
            ]
          ]),
          _panel(context, [
            ..._lines(count: 3),
            const AppSkeletonBlock(height: 48, radius: 16)
          ]),
        ],
    };
    return Semantics(
        label: Localizations.localeOf(context).languageCode == 'ar'
            ? 'جارٍ التحميل'
            : 'Loading',
        liveRegion: true,
        child: AppShimmer(
            child: ListView(
          physics: const NeverScrollableScrollPhysics(),
          padding: AppDesign.pagePadding,
          children: panels,
        )));
  }
}

class AppLoadError extends StatelessWidget {
  const AppLoadError({super.key, required this.message, required this.onRetry});
  final String message;
  final VoidCallback onRetry;

  static String messageFor(BuildContext context) =>
      Localizations.localeOf(context).languageCode == 'ar'
          ? 'تعذر تحميل البيانات. تحقق من الاتصال وأعد المحاولة.'
          : 'Unable to load. Check your connection and try again.';
  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(mainAxisSize: MainAxisSize.min, children: [
          Icon(Icons.wifi_off_rounded,
              color: Theme.of(context).colorScheme.onSurfaceVariant),
          const SizedBox(height: 12),
          Text(message, textAlign: TextAlign.center),
          const SizedBox(height: 8),
          TextButton.icon(
              onPressed: onRetry,
              icon: const Icon(Icons.refresh_rounded),
              label: Text(context.tr('common.retry'))),
        ]),
      );
}
