import 'package:scum_with_friends/online/scum_network.dart';
import 'package:scum_with_friends/online/scum_transport.dart';
import 'package:scum_with_friends/scum/scum.dart';

/// Host-migration groundwork (ROADMAP v0.2, UX "v0.2 host migration should
/// snapshot canonical state to an elected guest"): the host keeps its
/// canonical [ScumMatch] shipped to ONE elected guest as `host_snapshot`
/// messages, strictly increasing, so that guest can take the room over if the
/// host drops. The takeover itself is the host-migration task; that task is
/// the only consumer of what this stores.
///
/// Election is deterministic without any coordination, exactly like Discover's
/// "lowest pubkey among all active seekers" (docs/PROTOCOL.md): a peerId IS
/// the install's 64-char hex pubkey, so the lowest hex peerId among the
/// human guests is the same successor on every device. Cats and the host are
/// never elected.

/// The lowest hex peerId among [humanGuestPeerIds], or null when there is no
/// human guest to hand the room to. [hostPeerId] (seat 0) and cats are never
/// candidates - cats have no peerId, so callers pass humans only, and the
/// host is skipped explicitly here.
String? electedSuccessor(String hostPeerId, List<String> humanGuestPeerIds) {
  String? successor;
  for (final peerId in humanGuestPeerIds) {
    if (peerId == hostPeerId) continue;
    if (successor == null || peerId.compareTo(successor) < 0) {
      successor = peerId;
    }
  }
  return successor;
}

/// A canonical snapshot of the host's match, sealed for the wire. Randomness
/// is used only for future deals, so no rng state travels: the successor
/// continues dealing with its own rng.
Map<String, dynamic> buildSnapshot(String hostPeerId, int seq, ScumMatch match) {
  return {
    'type': 'host_snapshot',
    'protocolVersion': ScumNetworkHost.protocolVersion,
    'seq': seq,
    'from': hostPeerId,
    'match': match.toJson(),
  };
}

/// True when [message] is a usable host snapshot: it is a `host_snapshot`
/// speaking our protocol version, it came from the host we know, and its seq
/// is strictly greater than the last one accepted - the f252 replay /
/// out-of-order rule verbatim, so duplicate or decreasing copies are dropped.
bool validateSnapshot(
  Map<String, dynamic> message,
  String hostPeerId,
  int? lastSeq,
) {
  if (message['type'] != 'host_snapshot') return false;
  if (message['protocolVersion'] != ScumNetworkHost.protocolVersion) return false;
  if (message['from'] != hostPeerId) return false;
  final seq = message['seq'];
  if (seq is! int) return false;
  if (lastSeq != null && seq <= lastSeq) return false;
  return true;
}

/// The other seat's peerId, when a seat still holds one.
String? _peerOf(OnlineSeat seat) => seat.isCat ? null : seat.peerId;

/// The survivors of a host drop: every seat still holding a human peerId
/// except the adopted host's own (the successor plays its own seat, and a
/// cat seat has nobody to re-host). Seat indices never move, so these are
/// exactly the seats that must reach the adopted host.
List<String> survivorPeers(String newHostPeerId, List<OnlineSeat> seats) => [
  for (final seat in seats)
    if (_peerOf(seat) != null && _peerOf(seat) != newHostPeerId)
      _peerOf(seat)!,
];

/// Survivors' re-host (f282, ROADMAP v0.2 "survivors' re-host pending"): once
/// the elected successor has adopted the snapshot it IS the host, and every
/// remaining survivor seat's game channel still points at the departed host.
/// This is the signal that points them at the new one: `rehost_survivors` on
/// the very game channel the adopted host has just opened, carrying our
/// protocol version (no bump) and the seq of the snapshot the migration was
/// built from, so a survivor knows which adoption it is being told about.
/// No new transport exists: it rides the existing [ScumTransport] (the live
/// room uses `PeerMesh`, whose game channel is re-opened on the WebRTC
/// connection the mesh already shares with every human).
Map<String, dynamic> buildRehostSignal(
  String newHostPeerId,
  int seq,
  List<String> survivorPeerIds,
) {
  return {
    'type': 'rehost_survivors',
    'protocolVersion': ScumNetworkHost.protocolVersion,
    'seq': seq,
    'from': newHostPeerId,
    'survivors': survivorPeerIds,
  };
}

/// True when [message] is a usable re-host signal from [newHostPeerId]: the
/// same wire gate as the snapshot, the same f252 replay rule on the signal's
/// own seq ([lastRehostSeq] is the last one this survivor accepted), plus the
/// survivor's own seat actually being on the list. A survivor never holds a
/// snapshot - only the elected successor ever does - so the seq is anchored
/// per signal, and the election rule (below, in the lobby) is what proves the
/// sender really is this migration's host.
bool validateRehostSignal(
  Map<String, dynamic> message,
  String newHostPeerId,
  String selfPeerId,
  int? lastRehostSeq,
) {
  if (message['type'] != 'rehost_survivors') return false;
  if (message['protocolVersion'] != ScumNetworkHost.protocolVersion) {
    return false;
  }
  if (message['from'] != newHostPeerId) return false;
  final seq = message['seq'];
  if (seq is! int) return false;
  if (lastRehostSeq != null && seq <= lastRehostSeq) return false;
  final survivors = message['survivors'];
  if (survivors is! List) return false;
  return survivors.contains(selfPeerId);
}

/// Emits the re-host signal to each [survivorPeerIds] over [transport],
/// reusing the room's existing game-channel wiring: nothing here builds a
/// connection, it only points the seats the adopted host already reached at
/// their new host.
Future<void> rehostSurvivors(
  ScumTransport transport,
  String newHostPeerId,
  int seq,
  List<String> survivorPeerIds,
) async {
  if (survivorPeerIds.isEmpty) return;
  final signal = buildRehostSignal(newHostPeerId, seq, survivorPeerIds);
  for (final peerId in survivorPeerIds) {
    await transport.send(peerId, signal);
  }
}
