import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:scum_with_friends/cards/card.dart';

import 'peer_mesh.dart';
import 'scum_network.dart';
import 'signaling_client.dart';

enum OnlineLobbyMode { host, join }

class OnlineLobbyPage extends StatefulWidget {
  final OnlineLobbyMode mode;

  const OnlineLobbyPage.host({super.key}) : mode = OnlineLobbyMode.host;
  const OnlineLobbyPage.join({super.key}) : mode = OnlineLobbyMode.join;

  @override
  State<OnlineLobbyPage> createState() => _OnlineLobbyPageState();
}

class _OnlineLobbyPageState extends State<OnlineLobbyPage> {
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
  ScumNetworkHost? hostGame;
  OnlineScumView? view;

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
  }

  Future<void> _loadName() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString('onlineDisplayName');
    if (saved != null && mounted) nameController.text = saved;
  }

  Future<void> _connect() async {
    if (connecting || room != null) return;
    final name = nameController.text.trim();
    if (name.isEmpty) {
      setState(() => errorText = 'Enter your name first.');
      return;
    }
    if (!isHost && normalizeRoomCode(codeController.text).length < 6) {
      setState(() => errorText = 'Enter the room code from your friend.');
      return;
    }

    setState(() {
      connecting = true;
      errorText = null;
    });

    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('onlineDisplayName', name);

      final client = SignalingClient();
      signaling = client;
      final ready = isHost
          ? await client.createRoom(displayName: name)
          : await client.joinRoom(
              roomCode: codeController.text,
              displayName: name,
            );

      final peerMesh = PeerMesh(signaling: client, room: ready);
      mesh = peerMesh;

      // Attach mesh/game listeners before start so microphone errors or a fast
      // host game-state message cannot be lost while WebRTC initializes.
      meshSubscription = peerMesh.events.listen(_onMeshEvent);
      gameSubscription = peerMesh.gameMessages.listen(_onGameMessage);
      await peerMesh.start();

      if (!mounted) return;
      setState(() {
        room = ready;
        peers = List.of(ready.peers);
        connecting = false;
      });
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
        break;
      case 'peer_left':
        final peerId = event['peerId'] as String;
        setState(() {
          peers.removeWhere((p) => p.id == peerId);
          gameChannelReadyPeers.remove(peerId);
        });
        if (isHost && gameStarted) {
          unawaited(hostGame?.replaceDisconnectedPeerWithCat(peerId));
        }
        break;
      case 'room_closed':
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
        // fresh view as soon as it opens.
        if (isHost && gameStarted && state.contains('Open')) {
          unawaited(hostGame?.broadcast());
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
    }
  }

  bool get _allGuestGameChannelsReady {
    if (!isHost || room == null) return false;
    final guestIds = peers
        .where((peer) => peer.id != room!.selfId)
        .map((peer) => peer.id);
    return guestIds.every(gameChannelReadyPeers.contains);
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
    final humans = [
      for (final peer in orderedPeers) HumanPlayer(peer.id, peer.name),
    ];
    final game = ScumNetworkHost(
      humans: humans,
      sendToPeer: (peerId, message) => mesh!.sendGame(peerId, message),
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

  Future<void> _sendCommand(Map<String, dynamic> command) async {
    final payload = <String, dynamic>{'type': 'game_command', ...command};
    if (isHost) {
      await hostGame?.submitCommand(0, payload);
    } else {
      final sent = await mesh?.sendGameToHost(payload) ?? false;
      if (!sent && mounted) {
        setState(
          () => gameErrorText = 'The game connection to the host is not ready.',
        );
      }
    }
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
          gameStarted ? 'Online Scum' : (isHost ? 'Host Game' : 'Join Friends'),
        ),
        actions: [
          if (currentRoom != null)
            IconButton(
              tooltip: mesh?.muted == true
                  ? 'Unmute microphone'
                  : 'Mute microphone',
              onPressed: () {
                mesh?.toggleMuted();
                setState(() {});
              },
              icon: Icon(mesh?.muted == true ? Icons.mic_off : Icons.mic),
            ),
        ],
      ),
      body: SafeArea(
        child: gameStarted && view != null
            ? _OnlineGameBody(
                view: view!,
                roomCode: currentRoom?.roomCode ?? '',
                gameError: gameErrorText,
                onCommand: _sendCommand,
              )
            : currentRoom == null
            ? _connectionForm()
            : _lobby(currentRoom),
      ),
    );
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

class _OnlineGameBody extends StatefulWidget {
  final OnlineScumView view;
  final String roomCode;
  final String? gameError;
  final Future<void> Function(Map<String, dynamic> command) onCommand;

  const _OnlineGameBody({
    required this.view,
    required this.roomCode,
    required this.gameError,
    required this.onCommand,
  });

  @override
  State<_OnlineGameBody> createState() => _OnlineGameBodyState();
}

class _OnlineGameBodyState extends State<_OnlineGameBody> {
  final Set<String> tradeSelection = {};

  @override
  void didUpdateWidget(covariant _OnlineGameBody oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.view.roundsCompleted != widget.view.roundsCompleted ||
        oldWidget.view.roundStatus != widget.view.roundStatus ||
        oldWidget.view.tradeCardsRequired != widget.view.tradeCardsRequired) {
      tradeSelection.clear();
    }
  }

  List<String> _handTokens() => widget.view.hand.isEmpty
      ? const []
      : widget.view.hand.split(' ').where((s) => s.isNotEmpty).toList();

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
    final v = widget.view;
    return LayoutBuilder(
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
                leading: Icon(v.seats[i].isCat ? Icons.pets : Icons.person),
                title: Text(
                  '${v.seats[i].name}${i == v.localSeat ? ' (you)' : ''}',
                  style: TextStyle(
                    fontWeight: v.currentPlayer == i
                        ? FontWeight.w900
                        : FontWeight.w500,
                  ),
                ),
                subtitle: Text(
                  '${v.roleNames.length == v.seats.length ? v.roleNames[i] : _roleForSeat(v, i)}  |  ${v.handCounts[i]} cards',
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

  String _roleForSeat(OnlineScumView v, int seat) {
    // The local role is explicit. Other roles can be inferred from finish
    // positions only after a round, so use neutral labels unless local.
    if (seat == v.localSeat) return v.role;
    final finish = v.finishPositions[seat];
    return finish == null ? 'Player' : 'Finished #${finish + 1}';
  }

  Widget _trick(OnlineScumView v) {
    final actions = v.trickActions;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text(
              'Current trick',
              style: TextStyle(fontWeight: FontWeight.w800),
            ),
            const SizedBox(height: 8),
            if (actions.isEmpty)
              const Text('No cards played yet.')
            else
              Wrap(
                spacing: 10,
                runSpacing: 8,
                children: [
                  for (final action in actions)
                    Chip(
                      avatar: action.isPass
                          ? const Icon(Icons.block, size: 16)
                          : null,
                      label: Text(
                        '${v.seats[action.player].name}: ${_prettyCards(action.cards)}',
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
          child: v.localSeat == 0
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
                    FilterChip(
                      label: Text(_prettyCards(token)),
                      selected: tradeSelection.contains(token),
                      onSelected: (selected) {
                        setState(() {
                          if (selected) {
                            if (tradeSelection.length < v.tradeCardsRequired) {
                              tradeSelection.add(token);
                            }
                          } else {
                            tradeSelection.remove(token);
                          }
                        });
                      },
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
                    onPressed: () =>
                        widget.onCommand({'command': 'play', 'cards': play}),
                    child: Text(_prettyCards(play)),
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
                  Chip(
                    label: Text(
                      _prettyCards(token),
                      style: const TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}
