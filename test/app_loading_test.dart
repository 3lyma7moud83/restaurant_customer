import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:restaurant_customer/core/localization/app_localizations.dart';
import 'package:restaurant_customer/core/theme/app_theme.dart';
import 'package:restaurant_customer/core/ui/app_loading.dart';
import 'package:restaurant_customer/widgets/restaurants_grid_section.dart';

const _capture = Key('loading-capture');

Widget _host(Widget child,
        {bool dark = false,
        bool reduced = false,
        GlobalKey<NavigatorState>? navigator}) =>
    RepaintBoundary(
      key: _capture,
      child: MaterialApp(
          debugShowCheckedModeBanner: false,
          locale: const Locale('ar'),
          supportedLocales: AppLocalizations.supportedLocales,
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate
          ],
          navigatorKey: navigator,
          theme: dark ? AppTheme.dark() : AppTheme.light(),
          builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(disableAnimations: reduced),
              child: Directionality(
                  textDirection: TextDirection.rtl, child: child!)),
          home: Scaffold(body: child)),
    );

Future<int> _frame(WidgetTester tester, {String? name}) async =>
    (await tester.runAsync(() async {
      final image = await tester
          .renderObject<RenderRepaintBoundary>(find.byKey(_capture))
          .toImage(pixelRatio: 1);
      try {
        final rgba = await image.toByteData(format: ui.ImageByteFormat.rawRgba);
        var hash = 2166136261;
        for (final byte in rgba!.buffer.asUint8List()) {
          hash = ((hash ^ byte) * 16777619) & 0xffffffff;
        }
        final path = Platform.environment['VISUAL_CAPTURE_DIR'];
        if (path != null && name != null) {
          final png = await image.toByteData(format: ui.ImageByteFormat.png);
          await File('$path/$name.png').writeAsBytes(png!.buffer.asUint8List());
        }
        return hash;
      } finally {
        image.dispose();
      }
    }))!;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpAll(() async {
    for (final entry in {
      'Cairo': 'assets/fonts/Cairo-Regular.ttf',
      'MaterialIcons': 'fonts/MaterialIcons-Regular.otf'
    }.entries) {
      await (FontLoader(entry.key)..addFont(rootBundle.load(entry.value)))
          .load();
    }
  });
  for (final dark in [false, true]) {
    testWidgets(
        'RTL shimmer changes actual pixels and reduced motion stays static ($dark)',
        (tester) async {
      const child = Center(
          child: SizedBox(
              width: 280,
              height: 100,
              child: AppShimmer(child: AppSkeletonBlock(height: 100))));
      await tester.pumpWidget(_host(child, dark: dark));
      await tester.pump(const Duration(milliseconds: 200));
      final first = await _frame(tester);
      await tester.pump(const Duration(milliseconds: 600));
      expect(await _frame(tester), isNot(first));
      await tester.pumpWidget(_host(child, dark: dark, reduced: true));
      await tester.pump();
      final still = await _frame(tester);
      await tester.pump(const Duration(seconds: 2));
      expect(await _frame(tester), still);
      expect(tester.binding.hasScheduledFrame, isFalse);
      await tester.pumpWidget(const SizedBox());
    });

    for (final layout in AppSkeletonLayout.values) {
      testWidgets('bounded skeleton $layout, dark=$dark, compact/wide',
          (tester) async {
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetDevicePixelRatio);
        addTearDown(tester.view.resetPhysicalSize);
        for (final width in [320.0, 390.0, 1200.0]) {
          tester.view.physicalSize = Size(width, 844);
          await tester
              .pumpWidget(_host(AppPageSkeleton(layout: layout), dark: dark));
          await tester.pump(const Duration(milliseconds: 700));
          expect(tester.takeException(), isNull);
          if (width == 390) {
            await _frame(tester,
                name: 'skeleton_${layout.name}_${dark ? 'dark' : 'light'}');
          }
        }
        await tester.pumpWidget(const SizedBox());
        await tester.pump();
        expect(tester.binding.hasScheduledFrame, isFalse);
      });
    }
  }

  testWidgets(
      'ticker pauses under another route, disabled TickerMode and lifecycle',
      (tester) async {
    final navigator = GlobalKey<NavigatorState>();
    const loading = AppShimmer(child: AppSkeletonBlock(height: 100));
    await tester.pumpWidget(_host(loading, navigator: navigator));
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isTrue);
    navigator.currentState!.push(AppTheme.platformPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('Other page'))));
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    navigator.currentState!.pop();
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    expect(tester.binding.hasScheduledFrame, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    await tester.pump();
    expect(tester.binding.hasScheduledFrame, isFalse);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await tester
        .pumpWidget(_host(const TickerMode(enabled: false, child: loading)));
    await tester.pumpAndSettle();
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pumpWidget(const SizedBox());
  });

  testWidgets(
      'feed loading/success/cached refresh/error/empty preserve data and retry once',
      (tester) async {
    var loading = true, error = false;
    var rows = <Map<String, dynamic>>[];
    final search = ValueNotifier('');
    addTearDown(search.dispose);
    late StateSetter update;
    var retries = 0;
    final row = {
      'id': 'local-loading',
      'restaurant_id': 'local-loading',
      'restaurant_name': 'مطعم محفوظ',
      'name': 'مطعم محفوظ',
      'image_url': ''
    };
    await tester.pumpWidget(_host(StatefulBuilder(builder: (context, setState) {
      update = setState;
      return RestaurantsGridSection(
          loading: loading,
          hasError: error,
          restaurants: rows,
          searchQueryListenable: search,
          onRefresh: () async {
            retries++;
          },
          emptyStateBuilder: (_) => const Center(child: Text('Empty result')),
          errorStateBuilder: (_) => AppLoadError(
              message: 'Offline',
              onRetry: () {
                retries++;
              }),
          onRestaurantTap: (_, __) {});
    })));
    await tester.pump(const Duration(milliseconds: 400));
    expect(find.byType(AppShimmer), findsWidgets);
    update(() {
      loading = false;
      rows = [row];
    });
    await tester.pumpAndSettle();
    final original = tester.element(find.text('مطعم محفوظ'));
    expect(find.byType(AppShimmer), findsNothing);
    update(() {
      loading = true;
    });
    await tester.pump();
    expect(tester.element(find.text('مطعم محفوظ')), same(original));
    expect(find.byType(AppShimmer), findsNothing);
    update(() {
      loading = false;
      error = true;
    });
    await tester.pumpAndSettle();
    expect(find.text('مطعم محفوظ'), findsOneWidget);
    expect(find.byType(AppLoadError), findsOneWidget);
    await tester.tap(find.byIcon(Icons.refresh_rounded));
    expect(retries, 1);
    update(() {
      rows = [];
    });
    await tester.pumpAndSettle();
    expect(find.text('Offline'), findsOneWidget);
    expect(find.byType(AppShimmer), findsNothing);
    update(() {
      error = false;
    });
    await tester.pumpAndSettle();
    expect(find.text('Empty result'), findsOneWidget);
    expect(find.byType(AppShimmer), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
