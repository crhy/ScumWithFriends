/// The one operation the host-authoritative Scum protocol needs from a
/// transport: deliver one JSON message to one peer.
///
/// In a live game the reliable ordered WebRTC `game` data channel of
/// `PeerMesh` implements this ([PeerMesh.send] wraps [PeerMesh.sendGame]);
/// tests use [InMemoryScumTransport].
abstract class ScumTransport {
  /// Sends [message] to [peerId]. Returns false when the peer is not
  /// currently reachable over this transport.
  Future<bool> send(String peerId, Map<String, dynamic> message);
}

/// Adapts the historical [sendToPeer] callback style to [ScumTransport] so
/// existing call sites keep working unchanged.
class PeerSenderTransport implements ScumTransport {
  final Future<bool> Function(String peerId, Map<String, dynamic> message)
      sender;

  const PeerSenderTransport(this.sender);

  @override
  Future<bool> send(String peerId, Map<String, dynamic> message) =>
      sender(peerId, message);
}

/// A [ScumTransport] that delivers messages to in-process peers. Tests use it
/// to run a whole online room (host and guests) with no network at all.
class InMemoryScumTransport implements ScumTransport {
  final List<(String peerId, Map<String, dynamic> message)> sent = [];
  final Map<String, void Function(Map<String, dynamic> message)> _handlers =
      {};

  /// Registers the in-process receiver for [peerId], if any.
  void registerPeer(
    String peerId,
    void Function(Map<String, dynamic> message) handler,
  ) {
    _handlers[peerId] = handler;
  }

  @override
  Future<bool> send(String peerId, Map<String, dynamic> message) async {
    final handler = _handlers[peerId];
    if (handler == null) return false;
    sent.add((peerId, message));
    handler(message);
    return true;
  }
}
