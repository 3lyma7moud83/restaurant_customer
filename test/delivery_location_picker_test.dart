import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:geolocator/geolocator.dart';
import 'package:restaurant_customer/cart/select_address_page.dart';
import 'package:restaurant_customer/core/location/delivery_gps_service.dart';
import 'package:restaurant_customer/core/location/location_service.dart';

class _MemoryTiles extends TileProvider {
  final image = MemoryImage(base64Decode(
      'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/a0sAAAAASUVORK5CYII='));

  @override
  ImageProvider getImage(TileCoordinates coordinates, TileLayer options) =>
      image;
}

void main() {
  testWidgets('GPS coordinates are confirmed without rounding', (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final gps = DeliveryGpsService(
      serviceEnabled: () async => true,
      checkPermission: () async => LocationPermission.whileInUse,
      currentPosition: () async => Position(
        latitude: 30.123456789,
        longitude: 31.987654321,
        timestamp: DateTime.now(),
        accuracy: 5,
        altitude: 0,
        altitudeAccuracy: 0,
        heading: 0,
        headingAccuracy: 0,
        speed: 0,
        speedAccuracy: 0,
      ),
    );
    Map<String, dynamic>? selected;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return Scaffold(
          body: TextButton(
        onPressed: () async {
          selected = await Navigator.of(context).push<Map<String, dynamic>>(
            MaterialPageRoute(
                builder: (_) => SelectAddressPage(
                      gpsService: gps,
                      tileProvider: _MemoryTiles(),
                      addressLookup: (_) async =>
                          const LocationAddressDetails(address: 'GPS address'),
                    )),
          );
        },
        child: const Text('open'),
      ));
    })));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    await tester.tap(find.text('تأكيد الموقع'));
    await tester.pumpAndSettle();
    expect(selected?['lat'], 30.123456789);
    expect(selected?['lng'], 31.987654321);
  });

  testWidgets('second manual edit wins over a delayed first address lookup',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final firstLookup = Completer<LocationAddressDetails?>();
    var lookups = 0;
    Map<String, dynamic>? selected;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return Scaffold(
          body: TextButton(
        onPressed: () async {
          selected = await Navigator.of(context).push<Map<String, dynamic>>(
            MaterialPageRoute(
                builder: (_) => SelectAddressPage(
                      initialLat: 30.123456789,
                      initialLng: 31.987654321,
                      initialAddress: 'Saved address',
                      tileProvider: _MemoryTiles(),
                      addressLookup: (_) {
                        lookups++;
                        return lookups == 1
                            ? firstLookup.future
                            : Future.value(const LocationAddressDetails(
                                address: 'Final address'));
                      },
                    )),
          );
        },
        child: const Text('open'),
      ));
    })));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final controller =
        tester.widget<FlutterMap>(find.byType(FlutterMap)).mapController!;
    final topLeft = tester.getTopLeft(find.byType(FlutterMap));
    await tester.dragFrom(
        topLeft + const Offset(200, 200), const Offset(100, 10));
    await tester.pump(const Duration(seconds: 1));
    expect(lookups, 1);
    await tester.dragFrom(
        topLeft + const Offset(200, 200), const Offset(-50, 40));
    await tester.pump(const Duration(seconds: 1));
    await tester.pump();
    final finalPoint = controller.camera.center;
    expect(lookups, 2);
    await tester.tap(find.text('تأكيد الموقع'));
    await tester.pumpAndSettle();
    firstLookup
        .complete(const LocationAddressDetails(address: 'Stale address'));
    await tester.pump();
    expect(selected?['lat'], finalPoint.latitude);
    expect(selected?['lng'], finalPoint.longitude);
    expect(selected?['address'], 'Final address');
  });

  testWidgets('editing an existing address keeps its saved pin and text',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    var gpsCalls = 0;
    final gps = DeliveryGpsService(serviceEnabled: () async {
      gpsCalls++;
      return false;
    });
    Map<String, dynamic>? selected;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return Scaffold(
          body: TextButton(
        onPressed: () async {
          selected = await Navigator.of(context).push<Map<String, dynamic>>(
            MaterialPageRoute(
                builder: (_) => SelectAddressPage(
                      initialLat: 30.123456789,
                      initialLng: 31.987654321,
                      initialAddress: 'Saved address',
                      gpsService: gps,
                      tileProvider: _MemoryTiles(),
                    )),
          );
        },
        child: const Text('open'),
      ));
    })));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    expect(gpsCalls, 0);
    await tester.tap(find.text('تأكيد الموقع'));
    await tester.pumpAndSettle();
    expect(selected?['lat'], 30.123456789);
    expect(selected?['lng'], 31.987654321);
    expect(selected?['address'], 'Saved address');
  });

  testWidgets('manual movement survives a late GPS fix and confirms the pin',
      (tester) async {
    await tester.binding.setSurfaceSize(const Size(1000, 1200));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final pendingFix = Completer<Position>();
    final gps = DeliveryGpsService(
      serviceEnabled: () async => true,
      checkPermission: () async => LocationPermission.whileInUse,
      currentPosition: () => pendingFix.future,
    );
    Map<String, dynamic>? selected;
    await tester.pumpWidget(MaterialApp(home: Builder(builder: (context) {
      return Scaffold(
          body: TextButton(
        onPressed: () async {
          selected = await Navigator.of(context).push<Map<String, dynamic>>(
            MaterialPageRoute(
                builder: (_) => SelectAddressPage(
                      gpsService: gps,
                      tileProvider: _MemoryTiles(),
                      addressLookup: (_) async => const LocationAddressDetails(
                          address: 'Selected address'),
                    )),
          );
        },
        child: const Text('open'),
      ));
    })));
    await tester.tap(find.text('open'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    final map = tester.widget<FlutterMap>(find.byType(FlutterMap));
    final controller = map.mapController!;
    final start = controller.camera.center;
    final topLeft = tester.getTopLeft(find.byType(FlutterMap));
    await tester.dragFrom(
        topLeft + const Offset(200, 200), const Offset(120, 30));
    await tester.pump(const Duration(seconds: 1));
    final manual = controller.camera.center;
    expect(manual, isNot(start));
    pendingFix.complete(Position(
      latitude: 29,
      longitude: 32,
      timestamp: DateTime.now(),
      accuracy: 5,
      altitude: 0,
      altitudeAccuracy: 0,
      heading: 0,
      headingAccuracy: 0,
      speed: 0,
      speedAccuracy: 0,
    ));
    await tester.pumpAndSettle();
    expect(controller.camera.center, manual);
    await tester.tap(find.text('تأكيد الموقع'));
    await tester.pumpAndSettle();
    expect(selected?['lat'], manual.latitude);
    expect(selected?['lng'], manual.longitude);
    expect(selected?['address'], 'Selected address');
  });
}
