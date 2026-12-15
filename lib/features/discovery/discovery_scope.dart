import 'dart:async';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../../core/realtime/realtime_channel_controller.dart';
import 'discovery_repository.dart';
import 'favorites_controller.dart';
import 'inbox_controller.dart';
import 'inbox_repository.dart';
import 'network_status.dart';

class DiscoverySession {
  DiscoverySession(this.client) {
    favorites = FavoritesController(DiscoveryRepository(client));
    inbox = InboxController(
        InboxRepository(client, offline: () => network.offline));
  }
  final SupabaseClient client;
  late final FavoritesController favorites;
  late final InboxController inbox;
  final NetworkStatus network = NetworkStatus();
  List<Map<String, dynamic>> feed = [];
  double? lat, lng;
  StreamSubscription<AuthState>? _auth;
  RealtimeChannelController? _channel;
  Timer? _refreshDebounce;
  bool _inboxStarted = false;
  String? _owner;
  void start() {
    network.start();
    _bind();
    _auth = client.auth.onAuthStateChange.listen((_) => _bind());
    network.addListener(_networkChanged);
  }

  void _bind() {
    final user = client.auth.currentUser?.id;
    if (_owner == user) return;
    final restartInbox = _inboxStarted;
    _owner = user;
    feed = [];
    lat = null;
    lng = null;
    favorites.bind(user);
    inbox.bind(user);
    _refreshDebounce?.cancel();
    _channel?.dispose();
    _channel = null;
    _inboxStarted = false;
    if (restartInbox && user != null) {
      startInbox();
      inbox.load(force: true);
    }
  }

  void _networkChanged() {
    // Only the inbox that has actually been visited refreshes on reconnect.
    if (!network.offline && _inboxStarted) _scheduleRefresh();
  }

  void _scheduleRefresh() {
    _refreshDebounce?.cancel();
    _refreshDebounce =
        Timer(const Duration(milliseconds: 600), () => inbox.load(force: true));
  }

  void startInbox() {
    if (_inboxStarted || _owner == null) return;
    _inboxStarted = true;
    final user = _owner!;
    _channel = RealtimeChannelController(
        client: client,
        topicPrefix: 'customer-inbox-$user',
        onSubscribed: (reconnected) async {
          if (reconnected) await inbox.load(force: true);
        });
    _channel!.subscribe((client, name) => client
        .channel(name)
        .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'customer_notifications',
            filter: PostgresChangeFilter(
                type: PostgresChangeFilterType.eq,
                column: 'customer_user_id',
                value: user),
            callback: (_) => _scheduleRefresh())
        .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'notifications',
            filter: PostgresChangeFilter(
                type: PostgresChangeFilterType.eq,
                column: 'user_id',
                value: user),
            callback: (_) => _scheduleRefresh())
        .onPostgresChanges(
            event: PostgresChangeEvent.insert,
            schema: 'public',
            table: 'notifications',
            filter: PostgresChangeFilter(
                type: PostgresChangeFilterType.eq,
                column: 'recipient_user_id',
                value: user),
            callback: (_) => _scheduleRefresh()));
  }

  void dispose() {
    _auth?.cancel();
    _refreshDebounce?.cancel();
    _channel?.dispose();
    network.removeListener(_networkChanged);
    network.dispose();
    favorites.dispose();
    inbox.dispose();
  }
}

class DiscoveryScope extends InheritedWidget {
  const DiscoveryScope(
      {super.key, required this.session, required super.child});
  final DiscoverySession session;
  static DiscoverySession? maybeOf(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<DiscoveryScope>()?.session;
  @override
  bool updateShouldNotify(DiscoveryScope oldWidget) =>
      oldWidget.session != session;
}

class DiscoveryHost extends StatefulWidget {
  const DiscoveryHost({super.key, required this.child});
  final Widget child;
  @override
  State<DiscoveryHost> createState() => _DiscoveryHostState();
}

class _DiscoveryHostState extends State<DiscoveryHost> {
  late final session = DiscoverySession(Supabase.instance.client)..start();
  @override
  void initState() {
    super.initState();
    session;
  }

  @override
  void dispose() {
    session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => DiscoveryScope(
      session: session,
      child: NetworkBanner(status: session.network, child: widget.child));
}
