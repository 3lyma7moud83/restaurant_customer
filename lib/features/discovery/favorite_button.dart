import 'package:flutter/material.dart';
import '../../core/auth/auth_navigation_guard.dart';
import '../../core/ui/app_motion.dart';
import 'discovery_scope.dart';

class FavoriteButton extends StatelessWidget {
  const FavoriteButton({super.key, required this.kind, required this.targetId});
  final String kind, targetId;
  @override
  Widget build(BuildContext context) {
    final session = DiscoveryScope.maybeOf(context);
    if (session == null || targetId.isEmpty) return const SizedBox.shrink();
    final controller = session.favorites;
    return AnimatedBuilder(
        animation: controller,
        builder: (context, _) {
          final saved = controller.contains(kind, targetId);
          return IconButton.filledTonal(
            tooltip: saved ? 'إزالة من المفضلة' : 'إضافة إلى المفضلة',
            isSelected: saved,
            onPressed: controller.loading ||
                    controller.pending.contains('$kind:$targetId')
                ? null
                : () async {
                    if (!await ensureUserAuthenticated(context) ||
                        !context.mounted) {
                      return;
                    }
                    final ok = await controller.toggle(kind, targetId);
                    if (!ok && context.mounted) {
                      ScaffoldMessenger.of(context).showSnackBar(const SnackBar(
                          content: Text('تعذر حفظ المفضلة. أعد المحاولة.')));
                    }
                  },
            icon: AnimatedSwitcher(
                duration: AppMotion.duration(context, AppMotion.microDuration),
                child: Icon(
                    saved
                        ? Icons.favorite_rounded
                        : Icons.favorite_border_rounded,
                    key: ValueKey(saved),
                    size: 20)),
          );
        });
  }
}
