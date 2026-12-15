import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:restaurant_customer/core/localization/app_localizations.dart';
import 'package:restaurant_customer/pages/app_content_page.dart';
import 'package:restaurant_customer/pages/home_page.dart';
import 'package:restaurant_customer/services/app_content_service.dart';
import 'package:restaurant_customer/services/installed_app_version.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

PackageInfo _info(String version) => PackageInfo(
      appName: 'test',
      packageName: 'test.customer',
      version: version,
      buildNumber: '1',
      buildSignature: '',
    );

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('installed version comes from package metadata', () async {
    expect(
        await loadInstalledAppVersion(
            loadPackageInfo: () async => _info(' 2.0.1 ')),
        'v2.0.1');
  });

  test('empty version and platform errors do not fabricate a version',
      () async {
    expect(
        await loadInstalledAppVersion(loadPackageInfo: () async => _info('  ')),
        isNull);
    expect(
      await loadInstalledAppVersion(
          loadPackageInfo: () async => throw StateError('unavailable')),
      isNull,
    );
  });

  group('installed version and published content', () {
    var requests = 0;
    setUpAll(() async {
      SharedPreferences.setMockInitialValues({});
      PackageInfo.setMockInitialValues(
        appName: 'test',
        packageName: 'test.customer',
        version: '2.0.1',
        buildNumber: '1',
        buildSignature: '',
      );
      await Supabase.initialize(
        url: 'https://version-test.invalid',
        publishableKey: 'local-ui-test-placeholder',
        authOptions: const FlutterAuthClientOptions(
          autoRefreshToken: false,
          persistSession: false,
          detectSessionInUri: false,
        ),
        httpClient: MockClient((request) async {
          requests++;
          expect(request.url.host, 'version-test.invalid');
          return http.Response(
              jsonEncode([
                {
                  'id': 'fixture',
                  'entry_key': 'app_settings',
                  'title': 'App Version',
                  'content': 'v1.0.0',
                  'language': 'en',
                  'is_active': true,
                }
              ]),
              200,
              headers: {'content-type': 'application/json'});
        }),
      );
    });

    tearDownAll(() async => Supabase.instance.dispose());

    Widget host(Widget child) => MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: const [
            AppLocalizations.delegate,
            GlobalMaterialLocalizations.delegate,
            GlobalWidgetsLocalizations.delegate,
            GlobalCupertinoLocalizations.delegate,
          ],
          supportedLocales: AppLocalizations.supportedLocales,
          home: child,
        );

    testWidgets('drawer shows installed version without a CMS request',
        (tester) async {
      final requestsBefore = requests;
      await tester.pumpWidget(host(Scaffold(
        drawer: HomeMainDrawer(client: Supabase.instance.client),
      )));
      tester.state<ScaffoldState>(find.byType(Scaffold)).openDrawer();
      await tester.pumpAndSettle();
      await tester.drag(find.byType(ListView).first, const Offset(0, -700));
      await tester.pumpAndSettle();
      expect(find.text('v2.0.1'), findsOneWidget);
      expect(find.text('v1.0.0'), findsNothing);
      expect(requests, requestsBefore);
    });

    testWidgets('details distinguish installed version from published content',
        (tester) async {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        'reference_v1:customer_content:${jsonEncode([
              'anonymous',
              'app_settings:en'
            ])}',
        jsonEncode({
          'at': DateTime.now().millisecondsSinceEpoch,
          'rows': [
            {
              'id': 'fixture',
              'entry_key': 'app_settings',
              'title': 'App Version',
              'content': 'v1.0.0',
              'language': 'en',
              'is_active': true,
            }
          ]
        }),
      );
      await tester.pumpWidget(host(const AppContentPage(
        section: AppContentSection.appSettings,
        fallbackTitle: 'App Version',
      )));
      await tester.pumpAndSettle();
      expect(find.text('Installed version: v2.0.1'), findsOneWidget);
      expect(find.text('Published version information'), findsOneWidget);
      expect(find.text('v1.0.0'), findsOneWidget);
    });
  });
}
