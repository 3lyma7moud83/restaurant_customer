import 'dart:async';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/material.dart';
import '../../core/ui/app_motion.dart';

class NetworkStatus extends ChangeNotifier {
  bool offline = false;
  bool _disposed = false;
  int _event = 0;
  StreamSubscription<List<ConnectivityResult>>? _subscription;
  void start() {
    final connectivity = Connectivity();
    _subscription = connectivity.onConnectivityChanged.listen((value) {
      _event++;
      accept(value);
    });
    final event = _event;
    connectivity.checkConnectivity().then((value) {
      if (event == _event) accept(value);
    }, onError: (_) {});
  }

  void accept(List<ConnectivityResult> value) {
    if (_disposed) return;
    final next =
        value.isEmpty || value.every((r) => r == ConnectivityResult.none);
    if (offline == next) return;
    offline = next;
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    _subscription?.cancel();
    super.dispose();
  }
}

class NetworkBanner extends StatelessWidget {
  const NetworkBanner({super.key, required this.status, required this.child});
  final NetworkStatus status;
  final Widget child;
  @override
  Widget build(BuildContext context) => AnimatedBuilder(
      animation: status,
      builder: (context, _) {
        final banner = status.offline
            ? Material(
                color: Theme.of(context).colorScheme.secondaryContainer,
                child: SafeArea(
                    bottom: false,
                    child: Padding(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 12, vertical: 6),
                        child: Row(children: [
                          const Icon(Icons.wifi_off_rounded, size: 18),
                          const SizedBox(width: 8),
                          Expanded(
                              child: Text(
                                  Localizations.localeOf(context)
                                              .languageCode ==
                                          'ar'
                                      ? 'أنت غير متصل. البيانات المحفوظة متاحة وقد تكون قديمة.'
                                      : 'Offline. Saved data may be out of date.',
                                  style: const TextStyle(fontSize: 12))),
                        ]))))
            : const SizedBox.shrink();
        return Column(children: [
          if (AppMotion.reduceMotion(context))
            banner
          else
            AnimatedSize(duration: AppMotion.contentDuration, child: banner),
          Expanded(child: child),
        ]);
      });
}
