import 'package:scum_with_friends/online/scum_network.dart';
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
library host_snapshot;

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
