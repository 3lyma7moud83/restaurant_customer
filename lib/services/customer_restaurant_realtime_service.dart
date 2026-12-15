import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

import '../core/realtime/realtime_channel_controller.dart';
import 'restaurants_service.dart';

typedef RestaurantFeedControllerFactory = RealtimeChannelController Function(
  SupabaseClient client,
  Future<void> Function(bool didReconnect) onSubscribed,
);

typedef RestaurantFeedChannelFactory = RealtimeChannel Function(
  SupabaseClient client,
  String channelName,
  void Function(PostgresChangePayload payload) onChange,
);

/// A single, non-sensitive invalidation signal shared by Home and Restaurants.
/// The nearby RPC remains the authority for visibility, location and ordering.
class CustomerRestaurantRealtimeService {
  CustomerRestaurantRealtimeService({
    required SupabaseClient client,
    RestaurantFeedControllerFactory? controllerFactory,
    RestaurantFeedChannelFactory? channelFactory,
    VoidCallback? invalidateCache,
  })  : _client = client,
        _controllerFactory = controllerFactory,
        _channelFactory = channelFactory,
        _invalidateCache =
            invalidateCache ?? RestaurantsService.invalidateListCaches;

  static final CustomerRestaurantRealtimeService instance =
      CustomerRestaurantRealtimeService(client: Supabase.instance.client);

  final SupabaseClient _client;
  final RestaurantFeedControllerFactory? _controllerFactory;
  final RestaurantFeedChannelFactory? _channelFactory;
  final VoidCallback _invalidateCache;
  final Set<VoidCallback> _listeners = <VoidCallback>{};
  RealtimeChannelController? _controller;
  Future<void>? _disposeInFlight;
  int? _lastRevision;

  @visibleForTesting
  int get debugListenerCount => _listeners.length;

  void addListener(VoidCallback listener) {
    if (!_listeners.add(listener) ||
        _controller != null ||
        _disposeInFlight != null) {
      return;
    }
    _startController();
  }

  void _startController() {
    final controller = _controllerFactory?.call(_client, (didReconnect) async {
          if (didReconnect) _notifyListeners();
        }) ??
        RealtimeChannelController(
          client: _client,
          topicPrefix: 'customer-restaurant-feed',
          closeOnBackground: true,
          onSubscribed: (didReconnect) async {
            if (didReconnect) _notifyListeners();
          },
        );
    _controller = controller;
    controller.subscribe((client, channelName) {
      return _channelFactory?.call(client, channelName, _handleChange) ??
          client.channel(channelName).onPostgresChanges(
                event: PostgresChangeEvent.update,
                schema: 'public',
                table: 'customer_restaurant_feed_revision',
                filter: const PostgresChangeFilter(
                  type: PostgresChangeFilterType.eq,
                  column: 'id',
                  value: '1',
                ),
                callback: _handleChange,
              );
    });
  }

  Future<void> removeListener(VoidCallback listener) async {
    if (!_listeners.remove(listener) || _listeners.isNotEmpty) return;
    final controller = _controller;
    _controller = null;
    if (controller == null) return;
    final disposal = controller.dispose();
    _disposeInFlight = disposal;
    try {
      await disposal;
    } finally {
      if (identical(_disposeInFlight, disposal)) {
        _disposeInFlight = null;
        if (_listeners.isNotEmpty && _controller == null) _startController();
      }
    }
  }

  void _handleChange(PostgresChangePayload payload) {
    final next = int.tryParse(payload.newRecord['revision']?.toString() ?? '');
    if (next != null) {
      if (_lastRevision != null && next <= _lastRevision!) return;
      _lastRevision = next;
    }
    _notifyListeners();
  }

  void _notifyListeners() {
    _invalidateCache();
    for (final listener in _listeners.toList(growable: false)) {
      if (_listeners.contains(listener)) listener();
    }
  }
}
