import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart'
    show RTCVideoView, RTCVideoViewObjectFit;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:scum_with_friends/bot_level.dart';
import 'package:scum_with_friends/cards/card.dart';
import 'package:scum_with_friends/common_ui.dart'
    show BotLevelDropdown, catImageForIndex;

import '../diagnostics/crash_report.dart';
import 'discover.dart';
import 'friends.dart';
import 'host_snapshot.dart';
import 'identity.dart';
import 'online_call.dart';
import 'online_cards.dart';
import 'peer_mesh.dart';
import 'scum_network.dart';
import 'signaling_client.dart';

enum OnlineLobbyMode { host, join }

/// Persisted with the other call defaults: when true, the microphone is
/// muted by default and live only while the Talk button is held
/// (docs/UX.md "Voice and video").
const String kPrefPushToTalk = 'callPushToTalk';

/// Persist the push-to-talk option with the other call defaults, so the
/// next call starts with it (like the remembered device selections).
Future<void> _rememberPushToTalk(OnlineCall call) async {
  final prefs = await SharedPreferences.getInstance();
  await prefs.setBool(kPrefPushToTalk, call.pushToTalk);
}

class OnlineLobbyPage extends StatefulWidget {
  final OnlineLobbyMode mode;

  /// A Discover match hands us its signaling client and room; the lobby
  /// starts connected instead of asking for a room code.
  final DiscoverOutcome? discover;

  const OnlineLobbyPage.host({super.key})
    : mode = OnlineLobbyMode.host,
      discover = null;
  const OnlineLobbyPage.join({super.key})
    : mode = OnlineLobbyMode.join,
      discover = null;

  OnlineLobbyPage.discover({super.key, required DiscoverOutcome discover})
    : mode = discover.isHost ? OnlineLobbyMode.host : OnlineLobbyMode.join,
      discover = discover;

  @override
  State<OnlineLobbyPage> createState() => _OnlineLobbyPageState();
}

class _OnlineLobbyPageState extends State<OnlineLobbyPage> {
  static const _prefMicMuted = 'callMicMuted';
  static const _prefCameraEnabled = 'callCameraEnabled';
  static const _prefMicDevice = 'callMicDeviceId';
  static const _prefCameraDevice = 'callCameraDeviceId';

  /// rhY can flip the Discover camera-off default by setting this pref true.
  static const _prefDiscoverCameraEnabled = 'discoverCameraEnabled';

  bool get _discoverMode => widget.discover != null;

  final nameController = TextEditingController();
  final codeController = TextEditingController();

  SignalingClient? signaling;
  RoomReady? room;
  PeerMesh? mesh;
  StreamSubscription<Map<String, dynamic>>? meshSubscription;
  StreamSubscription<GameChannelMessage>? gameSubscription;
  StreamSubscription<OnlineScumView>? hostViewSubscription;

  List<SignalingPeer> peers = [];
  final Set<String> gameChannelReadyPeers = {};

  /// This guest's own outbound command number: the host keeps the highest it
  /// has seen for this seat and drops any command that is not strictly
  /// greater, so a reconnect replay cannot apply a move twice.
  int _outboundSeq = 0;

  /// Humans in this room (id -> name); every one is saved to the local
  /// friends store once the match is over.
  final Map<String, String> _matchHumans = {};

  /// Peers whose direct peer-to-peer connection failed (no TURN, by
  /// design): they get a plain-words message and a cat in their seat.
  final Set<String> _p2pBlocked = {};

  /// Seat names this lobby registered with the crash reporter (f279): the
  /// exact set to forget when the room closes, so the reporter never holds
  /// an opponent's name past the room that registered it.
  final Set<String> _registeredSeatNames = {};

  /// Register every human name in this room except our own seat (the values
  /// of the room's id->name map and the current peers) with the crash
  /// reporter (f279). Registered when the room opens and whenever the humans
  /// map changes, so a crash at any point has the current opponent names
  /// scrubbed out of its report.
  void registerOpponentSeatNames() {
    final selfId = room?.selfId;
    final opponents = <String>{
      for (final peer in peers)
        if (peer.id != selfId && peer.name.trim().isNotEmpty) peer.name,
      for (final entry in _matchHumans.entries)
        if (entry.key != selfId && entry.value.trim().isNotEmpty) entry.value,
    };
    if (opponents.isEmpty) return;
    CrashReporter.registerSensitive(opponents);
    _registeredSeatNames.addAll(opponents);
  }

  /// Forget the names this room registered (room close/leave) so stale seat
  /// names do not outlive the room.
  void clearOpponentSeatNames() {
    if (_registeredSeatNames.isEmpty) return;
    CrashReporter.clearSensitive(_registeredSeatNames);
    _registeredSeatNames.clear();
  }

  /// f283: this install's own privacy strings registered while the room is
  /// open - every saved friend nickname, our own seat display name and the
  /// room/invite topic string - the exact set to forget when the room
  /// closes, so the reporter never holds our own data past the session.
  final Set<String> _registeredOwnPrivacy = {};

  /// Register the local user's own privacy with the crash reporter: the
  /// friend nicknames in the local friends store, our own seat display name
  /// and the room/invite topic. Registered when the store/room is known so
  /// a live crash can never echo our own data; cleared on dispose.
  Future<void> registerOwnPrivacy() async {
    final store = await FriendsStore.open();
    if (!mounted) return;
    final values = CrashReporter.registerOwnSensitive(
      friends: store,
      ownSeatName: nameController.text,
      roomTopic: room?.roomCode,
    );
    _registeredOwnPrivacy.addAll(values);
  }

  void clearOwnPrivacy() {
    if (_registeredOwnPrivacy.isEmpty) return;
    CrashReporter.clearSensitive(_registeredOwnPrivacy);
    _registeredOwnPrivacy.clear();
  }

  ScumNetworkHost? hostGame;
  BotLevel botLevel = BotLevel.defaultLevel;
  OnlineScumView? view;

  /// Host-migration seam (f261): the latest `host_snapshot` this guest has
  /// validated while it is the elected successor. The host-migration
  /// takeover (f264) consumes it; it is never applied to [view].
  Map<String, dynamic>? hostSnapshotForMigration;
  int? _hostSnapshotSeq;

  /// True once this guest adopted the room (f264): commands now go to the
  /// adopted host's own seat instead of the dead host's connection.
  bool _adoptedTakeover = false;

  /// Survivors' re-host (f282), survivor side: the adopted host that named
  /// itself to this seat with `rehost_survivors`, so its game commands ride
  /// that game channel instead of the dead host's, and the seq of the last
  /// re-host signal accepted (the f252 replay rule, anchored per signal -
  /// an ordinary survivor never holds a snapshot, only the successor does).
  String? _rehostedHostPeerId;
  int? _lastRehostSeq;

  bool connecting = false;
  bool gameStarted = false;
  bool microphoneFailed = false;
  String? errorText;
  String? gameErrorText;

  bool get isHost => widget.mode == OnlineLobbyMode.host;

  @override
  void initState() {
    super.initState();
    _loadName();
    unawaited(_loadBotLevel());
    if (widget.discover != null) unawaited(_connect());
  }

  Future<void> _loadName() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('onlineDisplayName');
    if (saved != null && mounted) nameController.text = saved;
  }

  Future<void> _connect() async {
    if (connecting || room != null) return;
    final name = nameController.text.trim();
    if (!_discoverMode) {
      if (name.isEmpty) {
        setState(() => errorText = 'Enter your name first.');
        return;
      }
      if (!isHost && normalizeRoomCode(codeController.text).length < 6) {
        setState(() => errorText = 'Enter the room code from your friend.');
        return;
      }
    }

    setState(() {
      connecting = true;
      errorText = null;
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      if (name.isNotEmpty) await prefs.setString('onlineDisplayName', name);

      // Fully peer-to-peer: our install's Nostr keypair is our identity,
      // signaling rides public relays, and STUN comes from one config file.
      final RoomReady ready;
      if (_discoverMode) {
        // Matched by Discover: the signaling client and the room already
        // exist; the lobby just takes them over.
        signaling = widget.discover!.signaling;
        ready = widget.discover!.room;
      } else {
        final identity = await ScumIdentity.loadOrCreate();
        final client = SignalingClient(identity: identity);
        signaling = client;
        ready = isHost
            ? await client.createRoom(displayName: name)
            : await client.joinRoom(
                roomCode: codeController.text,
                displayName: name,
              );
      }

      final peerMesh = PeerMesh(signaling: signaling!, room: ready);
      mesh = peerMesh;

      // Settings remember your devices and defaults.
      final callPrefs = await SharedPreferences.getInstance();
      peerMesh.preferredMicDeviceId = callPrefs.getString(_prefMicDevice);
      peerMesh.preferredCameraDeviceId = callPrefs.getString(_prefCameraDevice);

      // Push-to-talk is applied before start so the very first capture is
      // already muted: with the option on the mic is live only while the
      // Talk button is held.
      await peerMesh.setPushToTalk(callPrefs.getBool(kPrefPushToTalk) == true);

      // Attach mesh/game listeners before start so microphone errors or a fast
      // host game-state message cannot be lost while WebRTC initializes.
      meshSubscription = peerMesh.events.listen(_onMeshEvent);
      gameSubscription = peerMesh.gameMessages.listen(_onGameMessage);
      await peerMesh.start();
      if (callPrefs.getBool(_prefMicMuted) == true) {
        await peerMesh.setMuted(true);
      }
      if (callPrefs.getBool(_prefCameraEnabled) == false) {
        await peerMesh.setCameraEnabled(false);
      }
      if (_discoverMode &&
          callPrefs.getBool(_prefDiscoverCameraEnabled) != true) {
        // Discover games start mic-on, camera-off: each player turns
        // their camera on themselves. rhY can flip this default by
        // setting the 'discoverCameraEnabled' pref to true.
        await peerMesh.setCameraEnabled(false);
      }

      if (!mounted) return;
      setState(() {
        room = ready;
        peers = List.of(ready.peers);
        connecting = false;
      });
      // f279: the room is open - register the opponent seat names with the
      // crash reporter so a live online crash can never carry one.
      registerOpponentSeatNames();
      // f283: the room and the friends store are both known now: register
      // our own seat name, the saved friend nicknames and the room topic
      // for the life of the session (cleared on dispose).
      unawaited(registerOwnPrivacy());
    } on SignalingException catch (error) {
      if (!mounted) return;
      setState(() {
        connecting = false;
        errorText = error.message;
      });
    } catch (error) {
      if (!mounted) return;
      setState(() {
        connecting = false;
        errorText = 'Could not connect: $error';
      });
    }
  }

  void _onMeshEvent(Map<String, dynamic> event) {
    if (!mounted) return;
    switch (event['type']) {
      case 'peer_joined':
        final peer = SignalingPeer.fromJson(
          Map<String, dynamic>.from(event['peer'] as Map),
        );
        setState(() {
          if (!peers.any((p) => p.id == peer.id)) peers.add(peer);
        });
        // A peer is an install's pubkey, so a friend who dropped inside the
        // reconnect grace is the same peerId: they reclaim the seat they kept.
        if ((isHost || _adoptedTakeover) && gameStarted && hostGame != null) {
          if (hostGame!.seatIsAway(peer.id)) {
            _matchHumans[peer.id] = peer.name;
            unawaited(hostGame!.resumeSeat(peer.id));
          }
        }
        // f279: the humans map changed: keep the registered seat names
        // current so a crash at any point scrubs the right names.
        registerOpponentSeatNames();
        break;
      case 'peer_left':
        final peerId = event['peerId'] as String;
        setState(() {
          peers.removeWhere((p) => p.id == peerId);
          gameChannelReadyPeers.remove(peerId);
        });
        _rememberFriend(peerId);
        if ((isHost || _adoptedTakeover) && gameStarted) {
          // Hold the seat, do not hand it to a cat yet: scum_network runs the
          // cat takeover when the grace window expires.
          unawaited(hostGame?.markPeerAway(peerId));
        }
        // f279: a seat left: re-register the humans map that remains.
        registerOpponentSeatNames();
        break;
      case 'ice_failed':
        final peerId = event['peerId'] as String;
        String? seenName;
        for (final p in peers) {
          if (p.id == peerId) {
            seenName = p.name;
            break;
          }
        }
        final name = _matchHumans[peerId] ?? seenName ?? 'your friend';
        setState(() {
          _p2pBlocked.add(peerId);
          errorText =
              "Couldn't connect to $name directly - their network blocks "
              'peer-to-peer. A cat can take that seat.';
        });
        if ((isHost || _adoptedTakeover) && gameStarted) {
          unawaited(hostGame?.replaceDisconnectedPeerWithCat(peerId));
        }
        break;
      case 'room_invite':
        _offerInvite(
          event['from'] as String,
          event['name'] as String? ?? 'A friend',
          event['roomCode'] as String? ?? '',
        );
        break;
      case 'room_closed':
        // Host-migration takeover (f264) slice 1: the ONE guest holding the
        // host's latest validated snapshot - it can only be the elected
        // successor among the humans that remain - takes the room over
        // instead of the room ending. Every other room_closed path keeps
        // its old behavior exactly.
        if (gameStarted &&
            !isHost &&
            hostGame == null &&
            _adoptHostRoomIfSuccessor()) {
          break;
        }
        setState(() {
          errorText = 'The host left, so this online game has ended.';
          gameStarted = false;
        });
        break;
      case 'error':
      case 'socket_error':
        setState(() {
          errorText = event['message'] as String? ?? 'Signaling error.';
        });
        break;
      case 'socket_closed':
        if (!gameStarted) {
          setState(() => errorText = 'The signaling connection closed.');
        }
        break;
      case 'voice_error':
        setState(() => microphoneFailed = true);
        break;
      case 'game_channel_state':
        final state = event['state'].toString();
        final peerId = event['peerId'] as String;
        setState(() {
          if (state.contains('Open')) {
            gameChannelReadyPeers.add(peerId);
          } else if (state.contains('Closed')) {
            gameChannelReadyPeers.remove(peerId);
          }
        });
        // If the host already started while a channel was negotiating, send a
        // fresh view as soon as it opens. A game channel that closes is how a
        // killed app or a dead network shows up: hold the seat in the
        // reconnect grace instead of stalling the round forever.
        // A device that holds the room - the original host, or the guest
        // that adopted it (f264) - owns these lifecycle paths.
        final holdsRoom = isHost || _adoptedTakeover;
        if (holdsRoom && gameStarted && state.contains('Open')) {
          final game = hostGame;
          if (game != null && game.rehostPendingFor(peerId)) {
            // Survivors' re-host (f282): the channel only just finished
            // negotiating, so the signal pointing it at the adopted host was
            // not deliverable when the room was adopted. Send it now.
            unawaited(game.rehostSurvivors(onlyPeerId: peerId));
          } else if (game != null && game.seatIsAway(peerId)) {
            unawaited(game.resumeSeat(peerId));
          } else {
            unawaited(game?.broadcast());
          }
        } else if (holdsRoom && gameStarted && state.contains('Closed')) {
          unawaited(hostGame?.markPeerAway(peerId));
        }
        break;
    }
  }

  Future<void> _onGameMessage(GameChannelMessage packet) async {
    if (isHost) {
      await hostGame?.acceptPeerMessage(packet.peerId, packet.message);
      return;
    }
    switch (packet.message['type']) {
      case 'game_state':
        final nextView = OnlineScumView.fromJson(
          Map<String, dynamic>.from(packet.message['view'] as Map),
        );
        if (!mounted) return;
        setState(() {
          view = nextView;
          gameStarted = true;
          gameErrorText = null;
        });
        break;
      case 'game_error':
        if (!mounted) return;
        setState(() {
          gameErrorText =
              packet.message['message'] as String? ??
              'The host rejected that action.';
        });
        break;
      case 'host_snapshot':
        // Host-migration groundwork (f261). An elected successor keeps the
        // latest validated canonical snapshot for the host-migration task
        // that will one day take the room over. It is never applied to the
        // local game view and never forwarded on.
        final hostPeerId = room?.hostId;
        if (hostPeerId != null &&
            packet.peerId == hostPeerId &&
            validateSnapshot(packet.message, hostPeerId, _hostSnapshotSeq)) {
          hostSnapshotForMigration = packet.message;
          _hostSnapshotSeq = packet.message['seq'] as int;
        }
        break;
      case 'rehost_survivors':
        // Survivors' re-host (f282): the adopted host points this seat's game
        // channel at itself, so the survivor keeps its seat instead of losing
        // it to a cat. It is trusted exactly the way the room trusts a host:
        // the sender must be THE elected successor (the same deterministic
        // lowest-hex election as f261/f264, the departed host passed as the
        // host) and the signal must pass validateRehostSignal.
        final deadHostPeerId = room?.hostId;
        final selfId = room?.selfId;
        final newHostPeerId = packet.peerId;
        if (isHost || hostGame != null || _rehostedHostPeerId != null) break;
        if (deadHostPeerId == null || selfId == null) break;
        if (newHostPeerId == selfId) break;
        final remainingHumans = [
          selfId,
          for (final peer in peers)
            if (peer.id != selfId &&
                peer.id != deadHostPeerId &&
                !_p2pBlocked.contains(peer.id))
              peer.id,
        ];
        if (electedSuccessor(deadHostPeerId, remainingHumans) !=
            newHostPeerId) {
          break;
        }
        if (!validateRehostSignal(
          packet.message,
          newHostPeerId,
          selfId,
          _lastRehostSeq,
        )) {
          break;
        }
        _lastRehostSeq = packet.message['seq'] as int;
        _rehostedHostPeerId = newHostPeerId;
        // Re-register the seat on the channel the adopted host just opened.
        // Its next broadcast carries this seat's filtered view, and this
        // install's own commands ride the same channel from now on.
        unawaited(
          mesh?.sendGame(newHostPeerId, {
            'type': 'rehost_ack',
            'peerId': selfId,
            'protocolVersion': ScumNetworkHost.protocolVersion,
          }),
        );
        break;
    }
  }

  bool get _allGuestGameChannelsReady {
    if (!isHost || room == null) return false;
    final guestIds = peers
        .where((peer) => peer.id != room!.selfId)
        .map((peer) => peer.id)
        .where((id) => !_p2pBlocked.contains(id));
    return guestIds.every(gameChannelReadyPeers.contains);
  }

  Future<void> _loadBotLevel() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() => botLevel = BotLevel.fromName(prefs.getString('botLevel')));
  }

  void _setBotLevel(BotLevel level) {
    setState(() => botLevel = level);
    unawaited(
      SharedPreferences.getInstance().then(
        (prefs) => prefs.setString('botLevel', level.name),
      ),
    );
  }

  Future<void> _startGame() async {
    if (!isHost || room == null || mesh == null || gameStarted) return;
    if (!_allGuestGameChannelsReady) {
      setState(() {
        errorText =
            'A friend is still connecting. Give the voice/game link a moment.';
      });
      return;
    }

    final orderedPeers = <SignalingPeer>[
      ...peers.where((p) => p.id == room!.hostId),
      ...peers.where((p) => p.id != room!.hostId),
    ];
    _matchHumans.clear();
    for (final peer in orderedPeers) {
      _matchHumans[peer.id] = peer.name;
    }
    // A peer whose direct peer-to-peer connection was blocked by their
    // network does not play: the host continues with a cat in that seat.
    final humans = [
      for (final peer in orderedPeers)
        if (!_p2pBlocked.contains(peer.id)) HumanPlayer(peer.id, peer.name),
    ];
    final game = ScumNetworkHost(
      humans: humans,
      transport: mesh!,
      botLevel: botLevel,
    );
    hostGame = game;
    hostViewSubscription = game.localViews.listen((nextView) {
      if (!mounted) return;
      setState(() {
        view = nextView;
        gameStarted = true;
      });
    });
    signaling!.setRoomLocked(true);
    setState(() {
      gameStarted = true;
      errorText = null;
    });
    await game.broadcast();
  }

  /// Host-migration takeover (f264) slice 1: when the host drops, this
  /// install adopts the room ONLY if it holds the host's latest validated
  /// snapshot AND is the elected successor among the humans that remain
  /// (the same deterministic lowest-hex rule as f261, with the departed
  /// host passed as the host). Seats come from the last view this guest
  /// saw, seat indices intact, so the snapshot's scores and round
  /// positions never move; the successor plays its own seat and the
  /// departed host plus every p2p-blocked human seat becomes a cat through
  /// the existing cat-replacement machinery. The reachable survivors keep
  /// their seats instead (f282): the adopted host opens a fresh game
  /// channel to each one - on the WebRTC connection the mesh already
  /// shares with every human - and points that seat at itself with
  /// `rehost_survivors`, which the survivor answers by re-registering.
  /// Returns false when the room should end the old way.
  bool _adoptHostRoomIfSuccessor() {
    final snapshot = hostSnapshotForMigration;
    final snapshotSeq = _hostSnapshotSeq;
    final hostPeerId = room?.hostId;
    final selfId = room?.selfId;
    final lastView = view;
    if (snapshot == null ||
        snapshotSeq == null ||
        hostPeerId == null ||
        selfId == null ||
        lastView == null ||
        hostGame != null) {
      return false;
    }
    // The humans that remain: this install plus every peer still in the
    // room that is not the departed host and not p2p-blocked (a cat
    // already holds such a seat).
    final remainingHumans = [
      selfId,
      for (final peer in peers)
        if (peer.id != selfId &&
            peer.id != hostPeerId &&
            !_p2pBlocked.contains(peer.id))
          peer.id,
    ];
    if (electedSuccessor(hostPeerId, remainingHumans) != selfId) return false;

    final seats = List<OnlineSeat>.from(lastView.seats);
    if (!seats.any((seat) => seat.peerId == selfId)) return false;

    final ScumNetworkHost game;
    try {
      game = ScumNetworkHost.adopted(
        snapshot: snapshot,
        successorPeerId: selfId,
        adoptedSeats: seats,
        snapshotSeq: snapshotSeq,
        transport: mesh,
        botLevel: botLevel,
      );
    } on ArgumentError {
      // The stored copy failed the guest-side gate after all, or there is
      // no mesh to adopt with: end the room the old way.
      return false;
    }
    hostGame = game;
    _adoptedTakeover = true;
    hostViewSubscription = game.localViews.listen((nextView) {
      if (!mounted) return;
      setState(() {
        view = nextView;
        gameStarted = true;
      });
    });
    // The signaling room is gone: the departed host's seat and every seat
    // their network refused to reach go to cats.
    //
    // Survivors' re-host (f282): a reachable human does NOT lose their seat
    // to a cat. Their game channel died with the old host, so the adopted
    // host opens the reliable ordered `game` channel again on the WebRTC
    // connection this mesh already shares with every human, and points the
    // seat at itself. A signal for a channel still negotiating is repeated
    // by the game_channel_state handler below.
    for (final seat in seats) {
      final peerId = seat.peerId;
      if (peerId == null ||
          seat.isCat ||
          peerId == hostPeerId ||
          peerId == selfId ||
          _p2pBlocked.contains(peerId)) {
        continue;
      }
      unawaited(mesh?.openGameChannelTo(peerId));
    }
    unawaited(() async {
      await game.replaceDisconnectedPeerWithCat(hostPeerId);
      for (final seat in seats) {
        final peerId = seat.peerId;
        if (peerId != null &&
            !seat.isCat &&
            peerId != hostPeerId &&
            peerId != selfId &&
            _p2pBlocked.contains(peerId)) {
          await game.replaceDisconnectedPeerWithCat(peerId);
        }
      }
      // Last, and only after the dead seats are cats: the signal names
      // exactly the surviving human seats, and the departed host's seat is
      // about to be lost.
      await game.rehostSurvivors();
    }());
    return true;
  }

  Future<void> _sendCommand(Map<String, dynamic> command) async {
    final payload = <String, dynamic>{'type': 'game_command', ...command};
    if (isHost || _adoptedTakeover) {
      final game = hostGame;
      if (game != null) await game.submitCommand(game.hostSeat, payload);
    } else {
      // A guest speaks the host's protocol version and numbers its own
      // commands so the host can drop anything replayed or out of order.
      payload['protocolVersion'] = ScumNetworkHost.protocolVersion;
      payload['seq'] = ++_outboundSeq;
      // Survivors' re-host (f282): once the adopted host has named itself to
      // this seat, the commands ride that game channel, not the dead host's.
      final target = _rehostedHostPeerId ?? room?.hostId;
      final sent = target == null
          ? false
          : await mesh?.sendGame(target, payload) ?? false;
      if (!sent && mounted) {
        setState(
          () => gameErrorText = 'The game connection to the host is not ready.',
        );
      }
    }
  }

  /// After a match, every human opponent is saved to the local friends
  /// store: pubkey, name, last played.
  Future<void> _rememberFriend(String peerId) async {
    // Strangers from a Discover match are never auto-added: the table
    // exit asks "Add <name> as a friend?" for each one instead.
    if (_discoverMode) return;
    final name = _matchHumans.remove(peerId);
    if (name == null) return;
    final store = await FriendsStore.open();
    await store.recordMatch(pubkey: peerId, name: name);
  }

  Future<void> _rememberAllFriends() async {
    if (_matchHumans.isEmpty) return;
    final store = await FriendsStore.open();
    for (final entry in _matchHumans.entries) {
      await store.recordMatch(pubkey: entry.key, name: entry.value);
    }
    _matchHumans.clear();
  }

  Future<void> _offerInvite(String hostPubkey, String name, String roomCode) async {
    await _rememberFriend(hostPubkey);
    // f283: the invite carries the inviter's display name and the room
    // topic: a crash while the dialog is open must not echo either, even
    // though the friend may not be in the store yet (first invite ever).
    final invite = CrashReporter.registerOwnSensitive(
      ownSeatName: name,
      roomTopic: roomCode,
    );
    _registeredOwnPrivacy.addAll(invite);
    if (room != null || gameStarted || roomCode.isEmpty) return;
    final join = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text('$name invited you'),
        content: Text('Join their Scum game (room code $roomCode)?'),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Decline'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Join'),
          ),
        ],
      ),
    );
    if (!mounted) return;
    if (join == true) {
      codeController.text = roomCode;
      await _connect();
    } else if (join == false) {
      await signaling?.respondToInvite(hostPubkey, false);
    }
  }

  Future<void> _showFriends() async {
    await showFriendsSheet(
      context,
      canInvite: isHost && signaling != null && room != null,
      signaling: signaling,
    );
    // f283: the sheet can rename or remove a friend: re-register so a new
    // nickname is scrubbed from any later crash report (the old one stays
    // registered until the session closes, which is strictly safer).
    await registerOwnPrivacy();
  }

  Future<void> _copyRoomCode() async {
    final code = room?.roomCode;
    if (code == null) return;
    await Clipboard.setData(ClipboardData(text: code));
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(const SnackBar(content: Text('Room code copied.')));
    }
  }

  @override
  void dispose() {
    nameController.dispose();
    codeController.dispose();
    meshSubscription?.cancel();
    gameSubscription?.cancel();
    hostViewSubscription?.cancel();
    // f279: the room is closing: the reporter must not hold an opponent's
    // seat name past the room that registered it.
    clearOpponentSeatNames();
    // f283: and not our own data either - friend nicknames, our own seat
    // name and the room topic live no longer than this lobby.
    clearOwnPrivacy();
    if (!_discoverMode) unawaited(_rememberAllFriends());
    hostGame?.close();
    mesh?.close();
    signaling?.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final currentRoom = room;
    return Scaffold(
      appBar: AppBar(
        title: Text(
          gameStarted
              ? 'Online Scum'
              : (widget.discover != null
                  ? 'Discover Game'
                  : (isHost ? 'Host Game' : 'Join Friends')),
        ),
        actions: [
          if (currentRoom != null && mesh != null) ..._callActions(mesh!),
          IconButton(
            key: const Key('friends_button'),
            tooltip: 'Friends',
            onPressed: _showFriends,
            icon: const Icon(Icons.people),
          ),
        ],
      ),
      body: SafeArea(
        child: gameStarted && view != null
            ? OnlineGameBody(
                view: view!,
                roomCode: currentRoom?.roomCode ?? '',
                gameError: gameErrorText,
                onCommand: _sendCommand,
                call: mesh,
                onLeaveTable: _leaveTable,
              )
            : currentRoom == null
            ? _connectionForm()
            : _lobby(currentRoom),
      ),
    );
  }

  /// Full video-chat chrome: mic, camera, quick off, leave call, leave table.
  List<Widget> _callActions(PeerMesh call) {
    final left = call.callLeft;
    final bothOff = call.micMuted && !call.cameraEnabled;
    return [
      if (call.pushToTalk) _TalkButton(call: call),
      IconButton(
        key: const Key('mic_toggle'),
        tooltip: call.micMuted ? 'Unmute microphone' : 'Mute microphone',
        onPressed: () {
          unawaited(call.setMuted(!call.micMuted));
          _rememberCallDefaults(call);
          setState(() {});
        },
        icon: Icon(call.micMuted ? Icons.mic_off : Icons.mic),
      ),
      TextButton.icon(
        key: const Key('push_to_talk_toggle'),
        onPressed: () {
          unawaited(call.setPushToTalk(!call.pushToTalk));
          unawaited(_rememberPushToTalk(call));
          setState(() {});
        },
        icon: Icon(
          call.pushToTalk ? Icons.radio_button_on : Icons.radio_button_off,
        ),
        label: Text(
          call.pushToTalk ? 'Push-to-talk: on' : 'Push-to-talk: off',
        ),
      ),
      if (call.cameraAvailable)
        IconButton(
          key: const Key('camera_toggle'),
          tooltip: call.cameraEnabled ? 'Turn camera off' : 'Turn camera on',
          onPressed: () {
            unawaited(call.setCameraEnabled(!call.cameraEnabled));
            _rememberCallDefaults(call);
            setState(() {});
          },
          icon: Icon(call.cameraEnabled ? Icons.videocam : Icons.videocam_off),
        ),
      IconButton(
        key: const Key('quick_off'),
        tooltip: bothOff ? 'Turn camera and mic on' : 'Turn camera and mic off',
        onPressed: () {
          final on = bothOff;
          unawaited(call.setMuted(!on));
          unawaited(call.setCameraEnabled(on));
          _rememberCallDefaults(call);
          setState(() {});
        },
        icon: Icon(bothOff ? Icons.power : Icons.power_off),
      ),
      IconButton(
        key: const Key('leave_call'),
        tooltip: left ? 'Return to call' : 'Leave call',
        onPressed: () {
          unawaited(left ? call.rejoinCall() : call.leaveCall());
          setState(() {});
        },
        icon: Icon(left ? Icons.call : Icons.call_end),
      ),
      IconButton(
        key: const Key('leave_table'),
        tooltip: 'Leave table',
        onPressed: _leaveTable,
        icon: const Icon(Icons.logout),
      ),
    ];
  }

  Future<void> _leaveTable() async {
    if (_discoverMode) await _offerAddStrangers();
    if (mounted) Navigator.of(context).maybePop();
  }

  /// After a Discover match, per player: "Add <name> as a friend?"
  /// Strangers are never added to Friends automatically.
  Future<void> _offerAddStrangers() async {
    final selfId = room?.selfId;
    for (final entry in List.of(_matchHumans.entries)) {
      if (entry.key == selfId) continue;
      if (!mounted) return;
      final add = await showDialog<bool>(
        context: context,
        builder: (dialogContext) => AlertDialog(
          title: Text('Add ${entry.value} as a friend?'),
          content: const Text(
            'You just played with this stranger. Friends stay on this '
            'device: nobody can add you.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: const Text('No'),
            ),
            FilledButton(
              key: Key('add_friend_${entry.key}'),
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: const Text('Add'),
            ),
          ],
        ),
      );
      if (add == true) {
        final store = await FriendsStore.open();
        await store.recordMatch(pubkey: entry.key, name: entry.value);
      }
      _matchHumans.remove(entry.key);
    }
  }

  Future<void> _rememberCallDefaults(PeerMesh call) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefMicMuted, call.micMuted);
    await prefs.setBool(_prefCameraEnabled, call.cameraEnabled);
  }

  Widget _connectionForm() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(isHost ? Icons.group_add : Icons.login, size: 54),
                  const SizedBox(height: 16),
                  TextField(
                    controller: nameController,
                    maxLength: 24,
                    textInputAction: TextInputAction.next,
                    decoration: const InputDecoration(
                      labelText: 'Your name',
                      border: OutlineInputBorder(),
                    ),
                  ),
                  if (!isHost) ...[
                    const SizedBox(height: 12),
                    TextField(
                      controller: codeController,
                      textCapitalization: TextCapitalization.characters,
                      maxLength: 12,
                      decoration: const InputDecoration(
                        labelText: 'Room code',
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ],
                  if (errorText != null) ...[
                    const SizedBox(height: 8),
                    Text(
                      errorText!,
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Theme.of(context).colorScheme.error,
                      ),
                    ),
                  ],
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      onPressed: connecting ? null : _connect,
                      child: connecting
                          ? const SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : Text(isHost ? 'Create Private Room' : 'Join Room'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _lobby(RoomReady currentRoom) {
    final emptySeats = 4 - peers.length;
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 520),
          child: Column(
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    children: [
                      const Text(
                        'Private room code',
                        style: TextStyle(fontWeight: FontWeight.w600),
                      ),
                      const SizedBox(height: 6),
                      SelectableText(
                        currentRoom.roomCode,
                        style: const TextStyle(
                          fontSize: 34,
                          fontWeight: FontWeight.w900,
                          letterSpacing: 4,
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _copyRoomCode,
                        icon: const Icon(Icons.copy),
                        label: const Text('Copy code'),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 16),
              Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    children: [
                      for (final peer in peers)
                        ListTile(
                          leading: Icon(
                            peer.isHost ? Icons.star : Icons.person,
                          ),
                          title: Text(peer.name),
                          subtitle: Text(peer.isHost ? 'Host' : 'Friend'),
                          trailing: peer.id == currentRoom.selfId
                              ? const Text('You')
                              : isHost
                              ? Icon(
                                  gameChannelReadyPeers.contains(peer.id)
                                      ? Icons.link
                                      : Icons.sync,
                                )
                              : null,
                        ),
                      for (var i = 0; i < emptySeats; i++)
                        const ListTile(
                          leading: Icon(Icons.pets),
                          title: Text('Cat'),
                          subtitle: Text('Fills this empty seat'),
                        ),
                    ],
                  ),
                ),
              ),
              if (microphoneFailed) ...[
                const SizedBox(height: 12),
                const Card(
                  child: Padding(
                    padding: EdgeInsets.all(14),
                    child: Row(
                      children: [
                        Icon(Icons.mic_off),
                        SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Microphone access was denied. You can still play, but voice chat is off on this device.',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
              if (errorText != null) ...[
                const SizedBox(height: 12),
                Text(
                  errorText!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
              ],
              const SizedBox(height: 18),
              if (isHost && peers.length < 4)
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const Text('Cats in the empty seats:  '),
                    BotLevelDropdown(
                      level: botLevel,
                      onChanged: _setBotLevel,
                      textStyle: const TextStyle(fontSize: 16, color: Color(0xFF17382C)),
                    ),
                  ],
                ),
              if (isHost)
                SizedBox(
                  width: double.infinity,
                  child: ElevatedButton.icon(
                    onPressed: _allGuestGameChannelsReady ? _startGame : null,
                    icon: const Icon(Icons.play_arrow),
                    label: Text(
                      peers.length == 1
                          ? 'Start with 3 Cats'
                          : _allGuestGameChannelsReady
                          ? 'Start Game'
                          : 'Connecting Friends...',
                    ),
                  ),
                )
              else
                const Text(
                  'Waiting for the host to start. Keep this screen open so voice can connect.',
                  textAlign: TextAlign.center,
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class OnlineGameBody extends StatefulWidget {
  final OnlineScumView view;
  final String roomCode;
  final String? gameError;
  final Future<void> Function(Map<String, dynamic> command) onCommand;

  /// The live voice+video call, when the room has one.
  final OnlineCall? call;

  /// Leave table: pop the online session.
  final VoidCallback? onLeaveTable;

  const OnlineGameBody({
    super.key,
    required this.view,
    required this.roomCode,
    required this.gameError,
    required this.onCommand,
    this.call,
    this.onLeaveTable,
  });

  @override
  State<OnlineGameBody> createState() => _OnlineGameBodyState();
}

class _OnlineGameBodyState extends State<OnlineGameBody> {
  final Set<String> tradeSelection = {};
  StreamSubscription<Map<String, dynamic>>? _callEvents;

  static const _playHold = Duration(milliseconds: 600);
  static const _wonHold = Duration(milliseconds: 1500);

  /// The state on screen, and the ones that arrived while it was being held.
  late OnlineScumView _shown;
  final List<OnlineScumView> _waiting = [];
  Timer? _hold;

  @override
  void initState() {
    super.initState();
    _shown = widget.view;
    _listenToCall();
  }

  void _listenToCall() {
    _callEvents?.cancel();
    _callEvents = widget.call?.callEvents.listen((_) {
      if (mounted) setState(() {});
    });
  }

  @override
  void didUpdateWidget(covariant OnlineGameBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.call, widget.call)) _listenToCall();
    if (identical(oldWidget.view, widget.view)) return;
    if (_hold?.isActive ?? false) {
      _waiting.add(widget.view);
    } else {
      _show(widget.view);
    }
  }

  /// Puts [next] on the table. A new play is held for a moment, and a finished
  /// trick or round for longer, before the state after it may be shown: like at
  /// a real table, nobody can play so fast that others miss a card.
  void _show(OnlineScumView next) {
    final previous = _shown;
    if (previous.roundsCompleted != next.roundsCompleted ||
        previous.roundStatus != next.roundStatus ||
        previous.tradeCardsRequired != next.tradeCardsRequired) {
      tradeSelection.clear();
    }
    _shown = next;
    final trickWon = next.trickActions.isEmpty && next.lastTrickActions.isNotEmpty;
    if (_plays(previous) == _plays(next)) return;
    _hold = Timer(trickWon || next.roundOver ? _wonHold : _playHold, () {
      if (_waiting.isEmpty || !mounted) return;
      setState(() => _show(_waiting.removeAt(0)));
    });
  }

  /// Everything played so far in this trick, as a comparable value.
  static String _plays(OnlineScumView v) => [
    v.roundsCompleted,
    for (final a in v.trickActions.isEmpty ? v.lastTrickActions : v.trickActions)
      '${a.player}:${a.cards}',
    v.trickActions.isEmpty,
  ].join('|');

  @override
  void dispose() {
    _callEvents?.cancel();
    _hold?.cancel();
    super.dispose();
  }

  List<String> _handTokens() => _shown.hand.isEmpty
      ? const []
      : _shown.hand.split(' ').where((s) => s.isNotEmpty).toList();

  String _prettyCards(String cards) {
    if (cards.isEmpty) return 'Pass';
    return cards
        .split(' ')
        .where((s) => s.isNotEmpty)
        .map((s) => PlayingCard.cardFromString(s).symbolString())
        .join(' ');
  }

  @override
  Widget build(BuildContext context) {
    final v = _shown;
    final Widget table = LayoutBuilder(
      builder: (context, constraints) {
        return SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 28),
          child: Center(
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 760),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      Expanded(
                        child: Text(
                          'Room ${widget.roomCode}  |  Round ${v.roundsCompleted + (v.matchOver ? 0 : 1)}/${v.totalRounds}',
                          style: const TextStyle(fontWeight: FontWeight.w700),
                        ),
                      ),
                      Text('You: ${v.localPlayer.name}'),
                    ],
                  ),
                  const SizedBox(height: 10),
                  _scoreboard(v),
                  const SizedBox(height: 12),
                  _trick(v),
                  const SizedBox(height: 12),
                  if (widget.gameError != null)
                    Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Text(
                        widget.gameError!,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ),
                  _actionArea(v),
                  const SizedBox(height: 14),
                  _hand(v),
                ],
              ),
            ),
          ),
        );
      },
    );

    if (widget.call == null) return table;
    return Stack(
      children: [
        Positioned.fill(child: table),
        Positioned(right: 10, bottom: 10, child: _selfView()),
      ],
    );
  }

  Widget _avatar(String name) => CircleAvatar(
    key: Key('seat_avatar-$name'),
    radius: 22,
    child: Text(
      name.isEmpty ? '?' : name.substring(0, 1).toUpperCase(),
      style: const TextStyle(fontWeight: FontWeight.w800),
    ),
  );

  /// Small self-view in a corner with the call's own toggles.
  Widget _selfView() {
    final call = widget.call!;
    final renderer = call.selfRenderer;
    final showVideo = renderer != null && call.cameraEnabled && !call.callLeft;
    return Column(
      key: const Key('self_view'),
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.end,
      children: [
        ClipRRect(
          key: const Key('self_video'),
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            width: 120,
            height: 90,
            child: showVideo
                ? RTCVideoView(
                    renderer,
                    mirror: true,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  )
                : _avatar(_shown.localPlayer.name),
          ),
        ),
        DecoratedBox(
          key: const Key('self_chrome'),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surface,
            borderRadius: const BorderRadius.vertical(
              bottom: Radius.circular(12),
            ),
            border: Border.all(
              color: call.selfSpeaking
                  ? Colors.green
                  : Theme.of(context).dividerColor,
              width: call.selfSpeaking ? 3 : 1,
            ),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              if (call.pushToTalk) _TalkButton(call: call),
              IconButton(
                key: const Key('self_mic'),
                tooltip: call.micMuted ? 'Unmute' : 'Mute',
                onPressed: () => call.setMuted(!call.micMuted),
                icon: Icon(call.micMuted ? Icons.mic_off : Icons.mic),
              ),
              TextButton(
                key: const Key('self_push_to_talk'),
                onPressed: () {
                  unawaited(call.setPushToTalk(!call.pushToTalk));
                  unawaited(_rememberPushToTalk(call));
                  setState(() {});
                },
                child: Text(
                  call.pushToTalk
                      ? 'Push-to-talk: on'
                      : 'Push-to-talk: off',
                ),
              ),
              if (call.cameraAvailable)
                IconButton(
                  key: const Key('self_camera'),
                  tooltip: call.cameraEnabled ? 'Camera off' : 'Camera on',
                  onPressed: () => call.setCameraEnabled(!call.cameraEnabled),
                  icon: Icon(
                    call.cameraEnabled ? Icons.videocam : Icons.videocam_off,
                  ),
                ),
              if (call.cameraEnabled)
                IconButton(
                  key: const Key('self_switch_camera'),
                  tooltip: 'Switch camera',
                  onPressed: call.switchCamera,
                  icon: const Icon(Icons.cameraswitch),
                ),
              IconButton(
                key: const Key('self_quick_off'),
                tooltip: call.micMuted && !call.cameraEnabled
                    ? 'Turn camera and mic on'
                    : 'Turn camera and mic off',
                onPressed: () {
                  final on = call.micMuted && !call.cameraEnabled;
                  call.setMuted(!on);
                  call.setCameraEnabled(on);
                },
                icon: Icon(Icons.video_call),
              ),
              IconButton(
                key: const Key('self_devices'),
                tooltip: 'Pick mic, camera or speaker',
                onPressed: () => _deviceSheet(context),
                icon: const Icon(Icons.tune),
              ),
              IconButton(
                key: const Key('self_leave_call'),
                tooltip: call.callLeft ? 'Return to call' : 'Leave call',
                onPressed: () => call.callLeft
                    ? call.rejoinCall()
                    : call.leaveCall(),
                icon: Icon(call.callLeft ? Icons.call : Icons.call_end),
              ),
            ],
          ),
        ),
      ],
    );
  }

  void _deviceSheet(BuildContext context) {
    final call = widget.call!;
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => _DeviceSheet(
        call: call,
        onChanged: () => setState(() {}),
        onDeviceSaved: _rememberCallDevice,
      ),
    );
  }

  Future<void> _rememberCallDevice(CallInputDevice device) async {
    final prefs = await SharedPreferences.getInstance();
    if (device.kind == CallInputDevice.audioInput) {
      await prefs.setString('callMicDeviceId', device.deviceId);
    } else if (device.kind == CallInputDevice.videoInput) {
      await prefs.setString('callCameraDeviceId', device.deviceId);
    }
  }

  Widget _seatLead(OnlineScumView v, int i) {
    final seat = v.seats[i];
    if (seat.isCat) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(12),
        child: Image.asset(
          catImageForIndex(seat.catImageIndex),
          width: 40,
          height: 40,
          fit: BoxFit.cover,
        ),
      );
    }
    final call = widget.call;
    final peerId = seat.peerId;
    late final Widget lead;
    if (call == null || peerId == null || i == v.localSeat) {
      lead = _avatar(seat.name);
    } else {
      final state = call.stateFor(peerId);
      final renderer = call.videoRendererFor(peerId);
      final showVideo = renderer != null && state.cameraOn;
      lead = SizedBox(
        key: Key('seat_video-$peerId'),
        width: 48,
        height: 48,
        child: Stack(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: SizedBox(
                width: 48,
                height: 48,
                child: showVideo
                    ? RTCVideoView(
                        renderer,
                        objectFit:
                            RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                      )
                    : _avatar(seat.name),
              ),
            ),
            if (state.speaking)
              Container(
                key: Key('seat_speaking-$peerId'),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.green, width: 3),
                ),
              ),
            if (!state.micOn)
              Positioned(
                right: 0,
                bottom: 0,
                child: Icon(
                  key: Key('seat_micoff-$peerId'),
                  Icons.mic_off,
                  size: 16,
                ),
              ),
            if (state.mutedForYou)
              Positioned(
                left: 0,
                bottom: 0,
                child: Icon(
                  key: Key('seat_mutedforyou-$peerId'),
                  Icons.volume_off,
                  size: 16,
                ),
              ),
          ],
        ),
      );
    }

    if (!seat.away) return lead;
    // The friend dropped but still holds this seat for a while: keep their
    // avatar greyed with a badge rather than removing them from the table.
    return Stack(
      children: [
        Opacity(opacity: 0.35, child: lead),
        Positioned(
          right: 0,
          bottom: 0,
          child: Icon(
            key: Key('seat_away-${peerId ?? i}'),
            Icons.wifi_off,
            size: 16,
            color: Theme.of(context).disabledColor,
          ),
        ),
      ],
    );
  }

  void _peerSheet(OnlineSeat seat, String peerId) {
    showModalBottomSheet<void>(
      context: context,
      builder: (sheetContext) => _PeerSheet(
        call: widget.call!,
        peerId: peerId,
        name: seat.name,
        onChanged: () => setState(() {}),
      ),
    );
  }

  Widget _scoreboard(OnlineScumView v) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(10),
        child: Column(
          children: [
            for (var i = 0; i < v.seats.length; i++)
              ListTile(
                dense: true,
                key: Key('seat-${v.seats[i].peerId ?? 'cat-$i'}'),
                onTap: !v.seats[i].isCat &&
                        v.seats[i].peerId != null &&
                        !v.seats[i].away &&
                        i != v.localSeat &&
                        widget.call != null
                    ? () => _peerSheet(v.seats[i], v.seats[i].peerId!)
                    : null,
                leading: _seatLead(v, i),
                title: Text(
                  '${v.seats[i].name}${i == v.localSeat ? ' (you)' : ''}',
                  style: TextStyle(
                    fontWeight: v.currentPlayer == i
                        ? FontWeight.w900
                        : FontWeight.w500,
                    color: v.seats[i].away
                        ? Theme.of(context).disabledColor
                        : null,
                  ),
                ),
                subtitle: Text(
                  '${v.roleNames.length == v.seats.length ? v.roleNames[i] : _roleForSeat(v, i)}  |  ${v.handCounts[i]} cards'
                  '${v.seats[i].away ? '  |  away' : ''}'
                  '${_networkWord(v, i)}',
                ),
                trailing: Text(
                  '${v.scores[i]} pts',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ),
          ],
        ),
      ),
    );
  }

  /// Words for a human seat's link quality; silent until it is measured (and
  /// for the local seat, cats, away seats, or when there is no call). Never
  /// colour alone - the lobby always says good / fair / poor in words.
  String _networkWord(OnlineScumView v, int seat) {
    final call = widget.call;
    final peerId = v.seats[seat].peerId;
    if (call == null ||
        peerId == null ||
        v.seats[seat].isCat ||
        v.seats[seat].away ||
        seat == v.localSeat) {
      return '';
    }
    final quality = call.stateFor(peerId).network;
    if (quality == NetworkQuality.unknown) return '  |  measuring';
    return '  |  network: ${quality.name}';
  }

  String _roleForSeat(OnlineScumView v, int seat) {    // The local role is explicit. Other roles can be inferred from finish
    // positions only after a round, so use neutral labels unless local.
    if (seat == v.localSeat) return v.role;
    final finish = v.finishPositions[seat];
    return finish == null ? 'Player' : 'Finished #${finish + 1}';
  }

  Widget _trick(OnlineScumView v) {
    // Until someone leads, the trick that was just won stays on the table.
    final justWon = v.trickActions.isEmpty && v.lastTrickActions.isNotEmpty;
    final actions = justWon ? v.lastTrickActions : v.trickActions;
    final winner = justWon
        ? actions.lastWhere((action) => !action.isPass).player
        : null;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              winner == null
                  ? 'Current trick'
                  : winner == v.localSeat
                  ? 'You won the trick'
                  : '${v.seats[winner].name} won the trick',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            if (actions.isEmpty)
              const Text('No cards played yet.')
            else
              Wrap(
                spacing: 14,
                runSpacing: 10,
                crossAxisAlignment: WrapCrossAlignment.end,
                children: [
                  for (final (i, action) in actions.indexed)
                    TweenAnimationBuilder<double>(
                      key: ValueKey('${v.roundsCompleted}-$i-${action.player}-${action.cards}'),
                      tween: Tween(begin: 0, end: 1),
                      duration: const Duration(milliseconds: 300),
                      curve: Curves.easeOutBack,
                      builder: (context, t, child) => Opacity(
                        opacity: t.clamp(0, 1),
                        child: Transform.scale(scale: 0.7 + 0.3 * t, child: child),
                      ),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (action.isPass)
                            const Padding(
                              padding: EdgeInsets.symmetric(vertical: 6),
                              child: Text('Pass', style: TextStyle(fontStyle: FontStyle.italic)),
                            )
                          else
                            CardFan(action.cards.split(' ')),
                          const SizedBox(height: 4),
                          Text(
                            v.seats[action.player].name,
                            style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w600),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }

  Widget _actionArea(OnlineScumView v) {
    if (v.matchOver) {
      final winners = [for (final seat in v.winningSeats) v.seats[seat].name];
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(20),
          child: Text(
            winners.length == 1
                ? '${winners.single} wins the match!'
                : 'Match tied: ${winners.join(', ')}',
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w900),
          ),
        ),
      );
    }

    if (v.roundOver) {
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: v.localSeat == v.hostSeat
              ? ElevatedButton(
                  onPressed: () => widget.onCommand({'command': 'next_round'}),
                  child: Text(
                    v.roundsCompleted + 1 >= v.totalRounds
                        ? 'Score Final Round'
                        : 'Score Round & Deal Next',
                  ),
                )
              : const Text(
                  'Round complete. Waiting for the host to deal the next round.',
                  textAlign: TextAlign.center,
                ),
        ),
      );
    }

    if (v.roundStatus == 'trading') {
      if (v.tradeCardsRequired == 0) {
        return Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Text(
              v.role == 'Scum' || v.role == 'Vice Scum'
                  ? 'Your required high-card trade is automatic. Waiting for the table.'
                  : 'Waiting for the other trades.',
              textAlign: TextAlign.center,
            ),
          ),
        );
      }
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            children: [
              Text(
                '${v.role}: choose ${v.tradeCardsRequired} card${v.tradeCardsRequired == 1 ? '' : 's'} to give away.',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 10),
              Wrap(
                spacing: 7,
                runSpacing: 7,
                children: [
                  for (final token in _handTokens())
                    Semantics(
                      button: true,
                      selected: tradeSelection.contains(token),
                      child: GestureDetector(
                        key: Key('trade_card-$token'),
                        onTap: () => setState(() {
                          if (!tradeSelection.remove(token) &&
                              tradeSelection.length < v.tradeCardsRequired) {
                            tradeSelection.add(token);
                          }
                        }),
                        child: CardFace(token, raised: tradeSelection.contains(token)),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 10),
              ElevatedButton(
                onPressed: tradeSelection.length == v.tradeCardsRequired
                    ? () {
                        final cards = tradeSelection.toList()..sort();
                        widget.onCommand({
                          'command': 'trade',
                          'cards': cards.join(' '),
                        });
                        setState(() => tradeSelection.clear());
                      }
                    : null,
                child: const Text('Confirm Trade'),
              ),
            ],
          ),
        ),
      );
    }

    if (v.currentPlayer != v.localSeat) {
      final name = v.currentPlayer >= 0
          ? v.seats[v.currentPlayer].name
          : 'table';
      return Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Text(
            'Waiting for $name...',
            textAlign: TextAlign.center,
            style: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      );
    }

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Text(
              'Your turn',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
            ),
            const SizedBox(height: 10),
            Wrap(
              alignment: WrapAlignment.center,
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final play in v.legalPlays)
                  ElevatedButton(
                    key: Key('play-$play'),
                    style: ElevatedButton.styleFrom(
                      padding: const EdgeInsets.all(8),
                      shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10),
                      ),
                    ),
                    onPressed: () =>
                        widget.onCommand({'command': 'play', 'cards': play}),
                    child: Semantics(
                      label: 'Play ${_prettyCards(play)}',
                      excludeSemantics: true,
                      child: CardFan(play.split(' '), width: 44),
                    ),
                  ),
                if (v.canPass)
                  OutlinedButton(
                    onPressed: () => widget.onCommand({'command': 'pass'}),
                    child: const Text('Pass'),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _hand(OnlineScumView v) {
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Your hand - ${v.role}',
              style: const TextStyle(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 10),
            Wrap(
              spacing: 7,
              runSpacing: 7,
              children: [
                for (final token in _handTokens())
                  CardFace(token),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// Hold-to-talk control, shown only while the push-to-talk option is on.
/// Press and hold (pointer down/up, with cancel) makes the microphone
/// live for exactly the hold. The state is in words, never colour alone:
/// "holding to talk" while held, "mic off (push-to-talk)" when idle.
class _TalkButton extends StatefulWidget {
  final OnlineCall call;

  const _TalkButton({required this.call});

  @override
  State<_TalkButton> createState() => _TalkButtonState();
}

class _TalkButtonState extends State<_TalkButton> {
  bool _held = false;

  void _hold(bool held) {
    if (_held != held) setState(() => _held = held);
    unawaited(widget.call.setTalkHeld(held));
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      key: const Key('talk_button'),
      onPointerDown: (_) => _hold(true),
      onPointerUp: (_) => _hold(false),
      onPointerCancel: (_) => _hold(false),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
        decoration: BoxDecoration(
          color: Theme.of(context).colorScheme.surface,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: Theme.of(context).dividerColor),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(_held ? Icons.mic : Icons.mic_off, size: 18),
            const SizedBox(width: 6),
            Text(_held ? 'holding to talk' : 'mic off (push-to-talk)'),
          ],
        ),
      ),
    );
  }
}

/// Tap an opponent's seat: video-call controls for that one seat.
class _PeerSheet extends StatefulWidget {
  final OnlineCall call;
  final String peerId;
  final String name;
  final VoidCallback onChanged;

  const _PeerSheet({
    required this.call,
    required this.peerId,
    required this.name,
    required this.onChanged,
  });

  @override
  State<_PeerSheet> createState() => _PeerSheetState();
}

class _PeerSheetState extends State<_PeerSheet> {
  @override
  Widget build(BuildContext context) {
    final state = widget.call.stateFor(widget.peerId);
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Text(
            widget.name,
            style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
          ),
          Text(
            [
              if (!state.micOn) 'Muted',
              if (!state.cameraOn) 'Camera off',
              if (state.speaking) 'Speaking',
              if (state.network != NetworkQuality.unknown)
                'network: ${state.network.name}',
            ].join(' - '),
          ),
          SwitchListTile(
            key: Key('peer_mute_for_you-${widget.peerId}'),
            title: const Text('Mute them for me'),
            value: state.mutedForYou,
            onChanged: (value) {
              widget.call.setPeerMutedForYou(widget.peerId, value);
              setState(() {});
              widget.onChanged();
            },
          ),
          SwitchListTile(
            key: Key('peer_hide_video-${widget.peerId}'),
            title: const Text('Hide their video for me'),
            value: state.videoHiddenForYou,
            onChanged: (value) {
              widget.call.setPeerVideoHiddenForYou(widget.peerId, value);
              setState(() {});
              widget.onChanged();
            },
          ),
          const SizedBox(height: 4),
          Row(
            children: [
              const Icon(Icons.volume_down),
              Expanded(
                child: Slider(
                  key: Key('peer_volume-${widget.peerId}'),
                  value: state.volume,
                  onChanged: (value) {
                    widget.call.setPeerVolume(widget.peerId, value);
                    setState(() {});
                    widget.onChanged();
                  },
                ),
              ),
              const Icon(Icons.volume_up),
            ],
          ),
        ],
      ),
    );
  }
}

/// Pick mic / camera / speaker where the platform allows.
class _DeviceSheet extends StatefulWidget {
  final OnlineCall call;
  final VoidCallback onChanged;
  final Future<void> Function(CallInputDevice device) onDeviceSaved;

  const _DeviceSheet({
    required this.call,
    required this.onChanged,
    required this.onDeviceSaved,
  });

  @override
  State<_DeviceSheet> createState() => _DeviceSheetState();
}

class _DeviceSheetState extends State<_DeviceSheet> {
  List<CallInputDevice>? _devices;
  String? _note;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    final devices = await widget.call.listDevices();
    if (!mounted) return;
    setState(() {
      _devices = devices;
    });
  }

  List<CallInputDevice> _ofKind(String kind) =>
      (_devices ?? const <CallInputDevice>[]).where((d) => d.kind == kind).toList();

  Future<void> _select(CallInputDevice device) async {
    final ok = await widget.call.selectDevice(device);
    if (!mounted) return;
    setState(() {
      _note = ok ? null : 'This device cannot be switched on this platform.';
    });
    if (ok) {
      await widget.onDeviceSaved(device);
      widget.onChanged();
    }
  }

  Widget _dropdown(String kind, String label, String key) {
    final options = _ofKind(kind);
    if (options.length < 2) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(label, style: const TextStyle(fontWeight: FontWeight.w700)),
          DropdownButtonFormField<CallInputDevice>(
            key: Key(key),
            items: [
              for (final device in options)
                DropdownMenuItem(
                  value: device,
                  child: Text(device.label.isEmpty ? device.deviceId : device.label),
                ),
            ],
            onChanged: (device) {
              if (device != null) _select(device);
            },
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (_devices == null) {
      return const Padding(
        padding: EdgeInsets.all(24),
        child: CircularProgressIndicator(),
      );
    }
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Devices',
            style: TextStyle(fontSize: 18, fontWeight: FontWeight.w900),
          ),
          _dropdown(CallInputDevice.audioInput, 'Microphone', 'device_mic'),
          _dropdown(CallInputDevice.videoInput, 'Camera', 'device_camera'),
          _dropdown(CallInputDevice.audioOutput, 'Speaker', 'device_speaker'),
          SwitchListTile(
            key: const Key('speakerphone'),
            title: const Text('Speaker'),
            value: false,
            onChanged: (value) {
              widget.call.setSpeakerphone(value);
              widget.onChanged();
            },
          ),
          if (_note != null) Text(_note!),
        ],
      ),
    );
  }
}

/// The sw04 friends list: everyone you have played an online match with.
/// Lists, renames and removes them; inside a hosted room `canInvite` also
/// offers "Invite", which sends an encrypted invite to that friend's key.
/// The start screen opens it without a room (list, rename, remove only).
Future<void> showFriendsSheet(
  BuildContext context, {
  required bool canInvite,
  SignalingClient? signaling,
}) async {
  final store = await FriendsStore.open();
  if (!context.mounted) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (sheetContext) => StatefulBuilder(
      builder: (context, refreshSheet) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Friends',
                key: Key('friends_sheet_title'),
                style: TextStyle(fontWeight: FontWeight.w700),
              ),
              const SizedBox(height: 4),
              const Text(
                'Everyone you have played a match with. Invites and '
                'everything else travel encrypted to their key.',
              ),
              const SizedBox(height: 8),
              Flexible(
                child: ListView(
                  shrinkWrap: true,
                  children: [
                    for (final friend in store.friends)
                      ListTile(
                        leading: const Icon(Icons.person_outline),
                        title: Text(friend.name),
                        subtitle: Text(
                          'Last played ${friend.lastPlayedAt.toString().split(' ').first}',
                        ),
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (canInvite && signaling != null)
                              IconButton(
                                key: Key('invite_${friend.pubkey}'),
                                tooltip: 'Invite',
                                icon: const Icon(Icons.send),
                                onPressed: () async {
                                  await signaling.sendInvite(friend.pubkey);
                                  if (!context.mounted) return;
                                  ScaffoldMessenger.of(
                                    context,
                                  ).showSnackBar(
                                    const SnackBar(
                                      content: Text(
                                        'Invite sent. Your friend sees it in '
                                        'their app.',
                                      ),
                                    ),
                                  );
                                },
                              ),
                            IconButton(
                              key: Key('rename_${friend.pubkey}'),
                              tooltip: 'Rename',
                              icon: const Icon(Icons.edit),
                              onPressed: () async {
                                final name = await _askFriendName(
                                  context,
                                  friend.name,
                                );
                                if (name == null || name.trim().isEmpty) {
                                  return;
                                }
                                await store.rename(
                                  friend.pubkey,
                                  name.trim(),
                                );
                                refreshSheet(() {});
                              },
                            ),
                            IconButton(
                              key: Key('remove_${friend.pubkey}'),
                              tooltip: 'Remove',
                              icon: const Icon(Icons.delete_outline),
                              onPressed: () async {
                                await store.remove(friend.pubkey);
                                refreshSheet(() {});
                              },
                            ),
                          ],
                        ),
                      ),
                    if (store.friends.isEmpty)
                      const Padding(
                        padding: EdgeInsets.all(12),
                        child: Text(
                          "No friends yet. Play an online match and "
                          "everyone you played with ends up here.",
                        ),
                      ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

Future<String?> _askFriendName(BuildContext context, String initial) =>
    showDialog<String>(
      context: context,
      builder: (dialogContext) {
        final controller = TextEditingController(text: initial);
        return AlertDialog(
          title: const Text('Rename friend'),
          content: TextField(
            controller: controller,
            maxLength: 24,
            autofocus: true,
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () =>
                  Navigator.of(dialogContext).pop(controller.text),
              child: const Text('Save'),
            ),
          ],
        );
      },
    );
