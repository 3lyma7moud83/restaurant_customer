import 'package:restaurant_customer/core/navigation/customer_web_router.dart';
import 'package:flutter/material.dart';
import '../../cart/cart_page.dart';
import '../../cart/cart_provider.dart';
import '../../core/theme/app_theme.dart';
import '../../core/ui/app_motion.dart';
import 'discovery_scope.dart';
import 'reorder_service.dart';

class ReorderButton extends StatefulWidget {
  const ReorderButton({super.key, required this.orderId, this.prepare});
  final String orderId;
  final Future<ReorderPlan> Function(String orderId, double lat, double lng)?
      prepare;
  @override
  State<ReorderButton> createState() => _ReorderButtonState();
}

class _ReorderButtonState extends State<ReorderButton> {
  bool _busy = false;
  Future<void> _reorder() async {
    if (_busy) return;
    setState(() => _busy = true);
    final cart = CartProvider.read(context),
        session = DiscoveryScope.maybeOf(context)!;
    final owner = session.client.auth.currentUser?.id;
    try {
      await cart.ready;
      if (!mounted ||
          owner == null ||
          session.client.auth.currentUser?.id != owner) {
        return;
      }
      if (cart.isLocked) {
        throw StateError('السلة مرتبطة بطلب جاري. أكمله أولًا.');
      }
      final lat = session.lat ?? cart.deliveryLat,
          lng = session.lng ?? cart.deliveryLng;
      if (lat == null || lng == null) {
        throw StateError('حدد موقع التوصيل من الرئيسية أولًا.');
      }
      final fingerprint = cart.reviewFingerprint;
      final plan = await (widget.prepare?.call(widget.orderId, lat, lng) ??
              ReorderService(session.client)
                  .prepare(orderId: widget.orderId, lat: lat, lng: lng))
          .timeout(const Duration(seconds: 20));
      if (!mounted || session.client.auth.currentUser?.id != owner) return;
      if (plan.lines.isEmpty) throw StateError(plan.changes.join('\n'));
      final confirmed = await showDialog<bool>(
          context: context,
          animationStyle: AppMotion.overlayStyle(context),
          builder: (context) => AlertDialog(
                  title: const Text('مراجعة إعادة الطلب'),
                  content: SingleChildScrollView(
                      child: Column(
                          mainAxisSize: MainAxisSize.min,
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                        if (cart.items.isNotEmpty)
                          const Text(
                              'ستُستبدل محتويات السلة الحالية بعد موافقتك. لن يتم إرسال طلب تلقائيًا.'),
                        for (final line in plan.lines) ...[
                          Text(
                              '${line.qty} × ${line.displayName} — ${line.price.toStringAsFixed(2)} ج.م'),
                          if (line.note.isNotEmpty)
                            Text('ملاحظة: ${line.note}'),
                        ],
                        const SizedBox(height: 12),
                        Text(
                            'إجمالي الأصناف ${plan.total.toStringAsFixed(2)} ج.م قبل التوصيل'),
                        for (final change in plan.changes)
                          Padding(
                              padding: const EdgeInsets.only(top: 8),
                              child: Text(change)),
                      ])),
                  actions: [
                    TextButton(
                        onPressed: () => Navigator.pop(context, false),
                        child: const Text('إلغاء')),
                    FilledButton(
                        onPressed: () => Navigator.pop(context, true),
                        child: const Text('إضافة للسلة'))
                  ]));
      if (!mounted ||
          confirmed != true ||
          session.client.auth.currentUser?.id != owner) {
        return;
      }
      if (!cart.applyReviewedReorder(
          expectedFingerprint: fingerprint,
          restaurantId: plan.restaurantId,
          lines: plan.lines)) {
        throw StateError('تغيرت السلة أثناء المراجعة. أعد المحاولة.');
      }
      if (CustomerWebRouter.open(context, CustomerRoute.cart)) {
        return;
      }
      await Navigator.of(context).push(AppTheme.platformPageRoute(
          motion: AppRouteMotion.checkout,
          builder: (_) => CartPage(restaurantId: plan.restaurantId)));
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(
            content: Text(e is StateError
                ? e.message.toString()
                : 'تعذر مراجعة الطلب. تحقق من الاتصال وأعد المحاولة.')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => OutlinedButton.icon(
      onPressed: _busy ? null : _reorder,
      icon: Icon(_busy ? Icons.hourglass_top_rounded : Icons.replay_rounded),
      label: Text(_busy ? 'جارٍ المراجعة…' : 'اطلب مرة أخرى'));
}
