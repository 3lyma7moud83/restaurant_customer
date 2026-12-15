import 'package:restaurant_customer/core/navigation/customer_web_router.dart';
import 'dart:async';
import 'package:flutter/material.dart';
import '../../core/theme/app_theme.dart';
import '../../core/ui/app_loading.dart';
import '../../pages/order_details_page.dart';
import '../../pages/order_tracking_page.dart';
import '../../core/orders/order_status_utils.dart';
import '../../services/orders_service.dart';
import '../../core/orders/order_ui.dart';
import 'discovery_pages.dart';
import 'discovery_scope.dart';
import 'inbox_controller.dart';

class InboxPage extends StatefulWidget {
  const InboxPage({super.key});
  @override
  State<InboxPage> createState() => _InboxPageState();
}

class _InboxPageState extends State<InboxPage> with WidgetsBindingObserver {
  bool _started = false, _opening = false;
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (!_started) {
      _started = true;
      final s = DiscoveryScope.maybeOf(context)!;
      s.startInbox();
      s.inbox.load();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      DiscoveryScope.maybeOf(context)?.inbox.load();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  Future<void> _open(InboxEntry entry) async {
    if (_opening) return;
    setState(() => _opening = true);
    final session = DiscoveryScope.maybeOf(context)!,
        user = session.inbox.userId;
    try {
      final marked = await session.inbox.markRead(entry);
      if (!mounted || session.inbox.userId != user) return;
      if (!marked) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('تعذر حفظ حالة القراءة.')));
      }
      if (entry.orderId == null || user == null) return;
      // Ignore arbitrary URLs. Resolve the ID against the current customer's
      // owned order before selecting the existing tracking/details destination.
      final order = await OrdersService.getOrderById(entry.orderId!,
          userId: user, forceRefresh: true);
      if (!mounted || session.inbox.userId != user) return;
      if (order == null || order['customer_id'] != user) {
        throw StateError('Order unavailable');
      }
      if (CustomerWebRouter.open(
          context,
          shouldOpenTrackingPageForOrderStatus(order['status']?.toString())
              ? CustomerRoute.tracking
              : CustomerRoute.order,
          id: entry.orderId)) {
        return;
      }
      await Navigator.of(context).push(AppTheme.platformPageRoute(
          builder: (_) =>
              shouldOpenTrackingPageForOrderStatus(order['status']?.toString())
                  ? OrderTrackingPage(orderId: entry.orderId!)
                  : OrderDetailsPage(orderId: entry.orderId!)));
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('تعذر فتح الطلب المرتبط بالإشعار.')));
      }
    } finally {
      if (mounted) setState(() => _opening = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final controller = DiscoveryScope.maybeOf(context)!.inbox;
    return Scaffold(
        appBar: AppBar(title: const Text('الإشعارات')),
        body: AnimatedBuilder(
            animation: controller,
            builder: (context, _) {
              if (controller.userId == null) {
                return const DiscoveryEmpty(
                    icon: Icons.person_outline,
                    text: 'سجّل الدخول لعرض إشعاراتك');
              }
              if (controller.loading && controller.entries.isEmpty) {
                return const AppPageSkeleton(layout: AppSkeletonLayout.orders);
              }
              return RefreshIndicator(
                  onRefresh: () => controller.load(force: true),
                  child: Column(children: [
                    if (controller.error != null)
                      AppLoadError(
                          message:
                              'تعذر تحديث الإشعارات. البيانات المحفوظة قد تكون قديمة.',
                          onRetry: () => controller.load(force: true)),
                    Expanded(
                        child: controller.entries.isEmpty
                            ? ListView(
                                physics: const AlwaysScrollableScrollPhysics(),
                                children: const [
                                    SizedBox(height: 80),
                                    DiscoveryEmpty(
                                        icon: Icons.notifications_none_rounded,
                                        text: 'لا توجد إشعارات حتى الآن')
                                  ])
                            : ListView.builder(
                                physics: const AlwaysScrollableScrollPhysics(),
                                itemCount: controller.entries.length +
                                    (controller.hasMore ? 1 : 0),
                                itemBuilder: (context, index) {
                                  if (index == controller.entries.length) {
                                    return TextButton(
                                        onPressed: controller.loading
                                            ? null
                                            : () => controller.load(more: true),
                                        child: Text(controller.loading
                                            ? 'جارٍ التحميل…'
                                            : 'إشعارات أقدم'));
                                  }
                                  final entry = controller.entries[index];
                                  return ListTile(
                                      tileColor: entry.isRead
                                          ? null
                                          : Theme.of(context)
                                              .colorScheme
                                              .primaryContainer
                                              .withValues(alpha: .25),
                                      leading: Icon(
                                          entry.isRead
                                              ? Icons.notifications_none_rounded
                                              : Icons
                                                  .notifications_active_outlined,
                                          color: entry.isRead
                                              ? null
                                              : Theme.of(context)
                                                  .colorScheme
                                                  .primary),
                                      title: Text(entry.title,
                                          style: TextStyle(
                                              fontWeight: entry.isRead
                                                  ? FontWeight.w500
                                                  : FontWeight.w800)),
                                      subtitle: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(entry.body),
                                            const SizedBox(height: 5),
                                            Text(
                                                formatOrderDate(
                                                    entry.createdAt.toLocal()),
                                                style: const TextStyle(
                                                    fontSize: 11)),
                                            if (!entry.isRead)
                                              const Text('غير مقروء',
                                                  style:
                                                      TextStyle(fontSize: 11))
                                          ]),
                                      trailing: entry.orderId == null
                                          ? null
                                          : const Icon(
                                              Icons.chevron_left_rounded),
                                      onTap: _opening ? null : () => unawaited(_open(entry)));
                                })),
                  ]));
            }));
  }
}
