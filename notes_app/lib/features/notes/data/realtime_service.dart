import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'notes_api.dart';

/// Singleton WebSocket client for backend-pushed change events.
/// Events: {"type":"note.upsert","noteId":...} / {"type":"note.delete","noteId":...}
class RealtimeService {
  RealtimeService._();
  static final RealtimeService instance = RealtimeService._();

  WebSocketChannel? _channel;
  StreamSubscription? _sub;
  Timer? _reconnectTimer;
  bool _disposed = false;

  final _controller = StreamController<Map<String, dynamic>>.broadcast();
  Stream<Map<String, dynamic>> get events => _controller.stream;

  /// Fires each time the socket (re)connects — used to flush the sync queue.
  final _connected = StreamController<void>.broadcast();
  Stream<void> get onConnected => _connected.stream;

  /// Fires when the socket drops.
  final _disconnected = StreamController<void>.broadcast();
  Stream<void> get onDisconnected => _disconnected.stream;

  bool _isConnected = false;
  bool get isConnected => _isConnected;

  /// Set false in tests to avoid opening sockets.
  bool enabled = true;

  void connect() {
    if (_disposed || !enabled || _channel != null) return;
    try {
      _channel = WebSocketChannel.connect(Uri.parse(NotesApi.wsUrl));
      _channel!.ready.then((_) {
        if (!_disposed) {
          _isConnected = true;
          _connected.add(null);
        }
      });
      _sub = _channel!.stream.listen(
        (data) {
          try {
            _controller.add(jsonDecode(data as String) as Map<String, dynamic>);
          } catch (_) {}
        },
        onDone: _scheduleReconnect,
        onError: (_) => _scheduleReconnect(),
        cancelOnError: false,
      );
    } catch (_) {
      _scheduleReconnect();
    }
  }

  void _scheduleReconnect() {
    final wasConnected = _isConnected;
    _isConnected = false;
    _channel = null;
    _sub?.cancel();
    _sub = null;
    if (wasConnected) _disconnected.add(null);
    if (_disposed) return;
    _reconnectTimer?.cancel();
    _reconnectTimer = Timer(const Duration(seconds: 3), connect);
  }

  void dispose() {
    _disposed = true;
    _reconnectTimer?.cancel();
    _sub?.cancel();
    _channel?.sink.close();
    _controller.close();
    _connected.close();
    _disconnected.close();
  }
}
