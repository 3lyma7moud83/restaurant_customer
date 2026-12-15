import 'package:flutter_test/flutter_test.dart';
import 'package:restaurant_customer/services/customer_address_service.dart';
import 'package:restaurant_customer/services/orders_service.dart';

void main() {
  test('existing saved address reads its coordinate pair without rounding', () {
    final address = CustomerAddress.fromRow({
      'id': 'address',
      'user_id': 'customer',
      'full_address': 'Address',
      'lat': 30.123456789,
      'lng': 31.987654321,
    });
    expect(address.lat, 30.123456789);
    expect(address.lng, 31.987654321);
  });

  test('order queue round trip preserves the supplied coordinate pair', () {
    const input = CreateOrderInput(
      userId: 'customer',
      restaurantId: 'restaurant',
      customerName: 'Customer',
      customerPhone: '123',
      address: 'Address',
      customerLat: 30.123456789,
      customerLng: 31.987654321,
      totalPrice: 10,
      deliveryCost: 2,
      items: [],
    );
    final payload = input.toQueuePayload();
    final restored = CreateOrderInput.fromQueuePayload(payload);
    expect(payload['customer_lat'], input.customerLat);
    expect(payload['customer_lng'], input.customerLng);
    expect(restored.customerLat, input.customerLat);
    expect(restored.customerLng, input.customerLng);
  });
}
