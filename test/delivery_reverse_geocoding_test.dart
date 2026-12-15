import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:restaurant_customer/core/location/location_service.dart';

void main() {
  test(
      'reads street, neighborhood, locality and city without changing coordinates',
      () async {
    final client = MockClient((request) async {
      expect(request.url.path, contains('/31.111111,30.111111.json'));
      return http.Response(
          jsonEncode({
            'features': [
              {
                'place_type': ['address'],
                'text': 'Street',
                'address': '12',
                'context': [
                  {'id': 'neighborhood.1', 'text': 'Neighborhood'},
                  {'id': 'locality.1', 'text': 'Locality'},
                  {'id': 'place.1', 'text': 'City'},
                ],
                'center': [1, 2],
              },
            ],
          }),
          200);
    });
    final result = await LocationService.getAddressDetails(
        lat: 30.111111, lng: 31.111111, token: 'test', client: client);
    expect(result?.address, 'Street - Neighborhood - Locality - City');
    expect(result?.houseNumber, '12');
    client.close();
  });

  test('accepts missing address components', () async {
    final client = MockClient((_) async => http.Response(
        jsonEncode({
          'features': [
            {
              'place_type': ['place'],
              'text': 'City'
            }
          ]
        }),
        200));
    final result = await LocationService.getAddressDetails(
        lat: 30.222222, lng: 31.222222, token: 'test', client: client);
    expect(result?.address, 'City');
    expect(result?.houseNumber, isNull);
    client.close();
  });

  test('returns no address on HTTP failure', () async {
    final client = MockClient((_) async => http.Response('', 503));
    expect(
      await LocationService.getAddressDetails(
          lat: 30.333333, lng: 31.333333, token: 'test', client: client),
      isNull,
    );
    client.close();
  });

  test('coalesces concurrent requests for the same pin', () async {
    var calls = 0;
    final response = Completer<http.Response>();
    final client = MockClient((_) {
      calls++;
      return response.future;
    });
    final first = LocationService.getAddressDetails(
        lat: 30.444444, lng: 31.444444, token: 'test', client: client);
    final second = LocationService.getAddressDetails(
        lat: 30.444444, lng: 31.444444, token: 'test', client: client);
    response.complete(http.Response(
        jsonEncode({
          'features': [
            {
              'place_type': ['place'],
              'text': 'City'
            }
          ]
        }),
        200));
    final results = await Future.wait([first, second]);
    expect(calls, 1);
    expect(results.every((result) => result?.address == 'City'), isTrue);
    client.close();
  });
}
