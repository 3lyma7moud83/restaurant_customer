@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/core/navigation/customer_web_router.dart';

void main() {
  test('route patterns are unique and every page is accounted for', () {
    final patterns = CustomerRoute.values
        .map((route) => route.path.replaceAll(RegExp(r':[a-z]+'), ':id'));
    expect(patterns.toSet(), hasLength(CustomerRoute.values.length));

    final pageBuilder = File('lib/main.dart').readAsStringSync();
    final documentedExceptions = {
      'SelectAddressPage', // Temporary checkout and profile sheet.
      'MapboxSelectLocationPage', // Unused wrapper for the same picker.
      'OrdersListPage', // Compatibility wrapper for OrdersPage.
      'OrdersHistoryPage', // Compatibility wrapper for OrdersPage.
      'OrderStatusPage', // Unused compatibility widget.
      'ChangePasswordPage', // Unused legacy account widget.
      'DeleteAccountPage', // Unused legacy account widget.
    };
    final files = Directory('lib').listSync(recursive: true).whereType<File>();
    final declarations = RegExp(
      r'class ([A-Z]\w*Page) extends (?:StatelessWidget|StatefulWidget)',
    );
    final unregistered = <String>[];
    for (final file in files.where((file) => file.path.endsWith('.dart'))) {
      for (final match in declarations.allMatches(file.readAsStringSync())) {
        final widget = match.group(1)!;
        if (!pageBuilder.contains('$widget(') &&
            !documentedExceptions.contains(widget)) {
          unregistered.add(widget);
        }
      }
    }
    expect(unregistered, isEmpty);
  });
}
