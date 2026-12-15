import 'package:flutter/material.dart';
import '../../core/orders/order_status_utils.dart';
import '../../core/ui/app_motion.dart';

List<String> customerTimeline(String? raw) {
  final status = resolveOrderStatus(raw);
  if (status.stage == OrderStatusStage.cancelled) return [status.text];
  if (status.stage == OrderStatusStage.unknown) {
    return ['جارٍ تحديث حالة الطلب'];
  }
  // delivered is the project's driver-handoff/transit state, not customer receipt.
  return [
    'تم استلام الطلب',
    'قيد التحضير',
    'السائق في الطريق',
    'بانتظار تأكيد الاستلام',
    'اكتمل الطلب'
  ];
}

class OrderTimeline extends StatelessWidget {
  const OrderTimeline({super.key, required this.status});
  final String? status;
  @override
  Widget build(BuildContext context) {
    final info = resolveOrderStatus(status), labels = customerTimeline(status);
    final current = switch (info.stage) {
      OrderStatusStage.pending => 0,
      OrderStatusStage.accepted => 1,
      OrderStatusStage.onTheWay => 2,
      OrderStatusStage.awaitingCustomerConfirmation => 3,
      OrderStatusStage.completed => 4,
      _ => 0
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      for (var i = 0; i < labels.length; i++)
        Padding(
            padding: const EdgeInsets.symmetric(vertical: 5),
            child: Row(children: [
              AnimatedContainer(
                  duration:
                      AppMotion.duration(context, AppMotion.contentDuration),
                  padding: const EdgeInsets.all(5),
                  decoration: BoxDecoration(
                      shape: BoxShape.circle,
                      color: i <= current
                          ? info.color
                          : Theme.of(context)
                              .colorScheme
                              .surfaceContainerHighest),
                  child: Icon(
                      i < current
                          ? Icons.check_rounded
                          : i == current
                              ? info.icon
                              : Icons.circle_outlined,
                      size: 16,
                      color: i <= current
                          ? Colors.white
                          : Theme.of(context).colorScheme.onSurfaceVariant)),
              const SizedBox(width: 10),
              Expanded(
                  child: Text(labels[i],
                      style: TextStyle(
                          fontWeight:
                              i == current ? FontWeight.w800 : FontWeight.w400,
                          color: i <= current
                              ? Theme.of(context).colorScheme.onSurface
                              : Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant))),
              if (i == current && labels.length > 1)
                const Text('الآن', style: TextStyle(fontSize: 12)),
            ])),
    ]);
  }
}
