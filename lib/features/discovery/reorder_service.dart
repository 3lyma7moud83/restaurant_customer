import 'dart:convert';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../cart/cart_provider.dart';
import '../../services/orders_service.dart';
import '../../services/restaurants_service.dart';
import 'discovery_repository.dart';

class ReorderPlan {
  ReorderPlan(this.restaurantId, this.lines, this.changes);
  final String restaurantId;
  final List<CartItem> lines;
  final List<String> changes;
  double get total => lines.fold(0, (sum, line) => sum + line.price * line.qty);
}

/// Pure reconciliation. Legacy name candidates require explicit review; they
/// never authorize checkout, infer variants, or use a historical price.
ReorderPlan reconcileReorder(String restaurantId,
    List<Map<String, dynamic>> previous, List<Map<String, dynamic>> current,
    {bool allowLegacyCandidates = false}) {
  final lines = <CartItem>[];
  final changes = <String>[];
  for (final old in previous) {
    var id = '${old['item_id'] ?? ''}';
    final label = '${old['item_name'] ?? old['name'] ?? 'صنف'}';
    final legacy = id.isEmpty && allowLegacyCandidates;
    final candidates = current.where((r) =>
        r['restaurant_id'] == restaurantId &&
        (legacy ? '${r['name']}'.trim() == label.trim() : r['id'] == id));
    final rawQty = num.tryParse('${old['qty'] ?? old['quantity'] ?? 1}');
    final qty =
        rawQty != null && rawQty.isFinite && rawQty == rawQty.roundToDouble()
            ? rawQty.toInt()
            : 0;
    if ((!legacy && id.isEmpty) ||
        candidates.length != 1 ||
        qty < 1 ||
        qty > 99) {
      changes.add('$label: غير متاح أو لا يمكن التحقق من هويته.');
      continue;
    }
    final item = candidates.single;
    id = '${item['id']}';
    if (legacy) {
      changes.add(
          '$label: طلب قديم بلا معرف صنف؛ اقتراح مطابق بالاسم فقط. تحقق منه قبل الإضافة.');
    }
    final variantId = '${old['variant_id'] ?? ''}'.trim();
    final variants =
        (item['item_variants'] as List? ?? []).whereType<Map>().toList();
    Map? variant;
    if (variantId.isNotEmpty) {
      final matched = variants.where((v) => v['id'] == variantId);
      if (matched.length != 1) {
        changes.add('$label: الخيار السابق لم يعد متاحًا.');
        continue;
      }
      variant = matched.single;
    } else if (variants.isNotEmpty ||
        '${old['variant_name'] ?? ''}'.isNotEmpty) {
      changes.add('$label: راجع اختيار الحجم من قائمة المطعم.');
      continue;
    }
    if ((old['modifiers'] as List? ?? []).isNotEmpty) {
      changes.add('$label: الإضافات القديمة تحتاج اختيارًا جديدًا.');
      continue;
    }
    final price =
        num.tryParse('${variant?['price'] ?? item['price']}')?.toDouble();
    if (price == null || !price.isFinite || price < 0) {
      changes.add('$label: السعر الحالي غير متاح.');
      continue;
    }
    final oldPrice =
        num.tryParse('${old['variant_price'] ?? old['price']}')?.toDouble();
    if (oldPrice != price) {
      changes.add('$label: السعر الحالي ${price.toStringAsFixed(2)} ج.م.');
    }
    lines.add(CartItem(
        id: CartController.lineItemId(itemId: id, variantId: variantId),
        itemId: id,
        name: '${item['name']}',
        price: price,
        image: '${item['image_url'] ?? ''}',
        qty: qty,
        variantId: variantId,
        variantName: '${variant?['name'] ?? ''}',
        note: '${old['note'] ?? old['notes'] ?? ''}'));
  }
  return ReorderPlan(restaurantId, lines, changes);
}

class ReorderService {
  ReorderService(this.client);
  final SupabaseClient client;
  Future<ReorderPlan> prepare(
      {required String orderId,
      required double lat,
      required double lng}) async {
    final user = client.auth.currentUser?.id;
    if (user == null) throw StateError('يرجى تسجيل الدخول.');
    final order = await OrdersService.getOrderById(orderId,
        userId: user, forceRefresh: true);
    if (client.auth.currentUser?.id != user ||
        order == null ||
        order['customer_id'] != user) {
      throw StateError('تعذر التحقق من ملكية الطلب.');
    }
    final restaurantId = '${order['restaurant_id']}';
    final nearby = await RestaurantsService.getNearby(
        latitude: lat, longitude: lng, forceRefresh: true);
    if (!nearby
        .any((r) => RestaurantsService.restaurantIdOf(r) == restaurantId)) {
      throw StateError('المطعم غير متاح الآن للتوصيل إلى موقعك.');
    }
    dynamic raw = order['items'];
    if (raw is String) {
      try {
        raw = jsonDecode(raw);
      } catch (_) {
        raw = null;
      }
    }
    final previous = raw is List
        ? raw.whereType<Map>().map((r) => Map<String, dynamic>.from(r)).toList()
        : <Map<String, dynamic>>[];
    if (previous.isEmpty) {
      throw StateError(
          'الطلب القديم لا يحتوي معرفات أصناف موثوقة. افتح قائمة المطعم للاختيار.');
    }
    final ids = previous
        .map((r) => '${r['item_id'] ?? ''}')
        .where((s) => RegExp(r'^[0-9a-fA-F-]{36}$').hasMatch(s))
        .toSet()
        .toList();
    final current = <Map<String, dynamic>>[];
    for (var i = 0; i < ids.length; i += 50) {
      final batch = ids.skip(i).take(50).toList();
      current.addAll(await client
          .from('items')
          .select(DiscoveryRepository.itemColumns)
          .eq('restaurant_id', restaurantId)
          .inFilter('id', batch));
    }
    final legacyNames = previous
        .where((r) => '${r['item_id'] ?? ''}'.isEmpty)
        .map((r) => '${r['item_name'] ?? r['name'] ?? ''}'.trim())
        .where((s) => s.isNotEmpty)
        .toSet()
        .toList();
    for (var i = 0; i < legacyNames.length; i += 20) {
      final batch = legacyNames.skip(i).take(20).toList();
      final candidates = await client
          .from('items')
          .select(DiscoveryRepository.itemColumns)
          .eq('restaurant_id', restaurantId)
          .inFilter('name', batch)
          .limit(201);
      // A truncated group cannot establish uniqueness; require manual selection.
      if (candidates.length < 201) {
        for (final candidate in candidates) {
          if (!current.any((r) => r['id'] == candidate['id'])) {
            current.add(candidate);
          }
        }
      }
    }
    if (client.auth.currentUser?.id != user) {
      throw StateError('تغيّر الحساب. أعد المحاولة.');
    }
    return reconcileReorder(restaurantId, previous, current,
        allowLegacyCandidates: true);
  }
}
