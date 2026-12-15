import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import 'package:restaurant_customer/core/orders/delivery_confirmation_ui.dart';
import 'package:restaurant_customer/core/stability/session_security_service.dart';
import 'package:restaurant_customer/core/theme/app_theme.dart';
import 'package:restaurant_customer/pages/delivery_issue_page.dart';
import 'package:restaurant_customer/services/session_manager.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final requests = <Map<String, dynamic>>[];
  final reportReceived = Completer<void>();
  setUpAll(() async {
    SharedPreferences.setMockInitialValues({});
    await Supabase.initialize(
      url: 'https://delivery-issue-fixture.invalid',
      publishableKey: 'fixture-only',
      httpClient: MockClient((request) async {
        expect(request.url.host, 'delivery-issue-fixture.invalid');
        final reporting =
            request.url.path.endsWith('/rpc/report_delivery_issue');
        if (reporting) {
          requests.add(jsonDecode(request.body) as Map<String, dynamic>);
          reportReceived.complete();
        }
        final revocation =
            request.url.path.endsWith('/rpc/check_session_revocation');
        return http.Response(
          reporting
              ? '{"ok":true,"complaint_id":"fixture"}'
              : revocation
                  ? '{"is_valid":true}'
                  : '[]',
          200,
          request: request,
          headers: {'content-type': 'application/json'},
        );
      }),
      authOptions: const FlutterAuthClientOptions(
        autoRefreshToken: false,
        persistSession: false,
        detectSessionInUri: false,
      ),
    );
    final expiry = DateTime.now().millisecondsSinceEpoch ~/ 1000 + 3600;
    String segment(Map<String, Object> value) =>
        base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');
    final token = '${segment({'alg': 'HS256', 'typ': 'JWT'})}.'
        '${segment({'sub': 'fixture-user', 'exp': expiry})}.fixture';
    await Supabase.instance.client.auth.recoverSession(jsonEncode({
      'access_token': token,
      'refresh_token': 'fixture-only',
      'token_type': 'bearer',
      'expires_at': expiry,
      'expires_in': 3600,
      'user': {
        'id': 'fixture-user',
        'aud': 'authenticated',
        'created_at': '2026-01-01T00:00:00Z',
      },
    }));
    await SessionSecurityService.instance.initialize();
  });
  tearDownAll(() async {
    await SessionManager.instance.dispose();
    await Supabase.instance.dispose();
  });

  testWidgets(
      'delivery issue opens from confirmation and submits order versions',
      (tester) async {
    const order = {
      'id': 'fixture-order',
      'receipt_number': 'TEST-01',
      'authoritative_state_version': 7,
      'order_version': 9,
    };
    await tester.pumpWidget(MaterialApp(
      theme: AppTheme.light(),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            child: const Text('Open'),
            onPressed: () async {
              final report = await showDeliveryConfirmationDialog(
                context: context,
                order: order,
                onConfirm: () async =>
                    fail('Reporting must not confirm delivery'),
              );
              if (report == true && context.mounted) {
                await Navigator.of(context).push(
                  MaterialPageRoute<void>(
                    builder: (_) => const DeliveryIssuePage(order: order),
                  ),
                );
              }
            },
          ),
        ),
      ),
    ));
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('لم أستلم الطلب'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('الإبلاغ عن مشكلة في التسليم'));
    await tester.pumpAndSettle();
    expect(find.byType(DeliveryIssuePage), findsOneWidget);
    await tester.runAsync(() async {
      await tester.tap(find.text('الطلب ناقص'));
      await reportReceived.future.timeout(const Duration(seconds: 5));
      await Future<void>.delayed(Duration.zero);
    });
    await tester.pumpAndSettle();
    expect(requests, [
      {
        'p_order_id': 'fixture-order',
        'p_reason': 'الطلب ناقص',
        'p_authoritative_state_version': 7,
        'p_order_version': 9,
      }
    ]);
    expect(find.byType(DeliveryIssuePage), findsNothing);
  });
}
