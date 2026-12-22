import 'dart:async';
import 'dart:convert';
import 'dart:math';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'bot_level.dart';
import 'common_ui.dart';
import 'diagnostics/crash_report.dart';
import 'online/discover.dart';
import 'online/friends.dart';
import 'online/identity.dart';
import 'online/online_lobby.dart';
import 'online/signaling_client.dart';
import 'scum/scum.dart';
import 'scum_ui.dart';
import 'soundeffects.dart';

const appTitle = 'Scum With Friends';
const appVersion = '0.1.0';
const gameBackgroundColor = Color(0xFFC8D8CE);
const gameTableColor = Color(0xFF155F43);

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  // Privacy-first crash reporting: route uncaught errors through the scrubber
  // and persist to the app's support dir, never to the console or a network
  // sink. A report must never carry room/game/audio content and must never
  // itself throw (CrashReporter swallows its own failures).
  final reporter = CrashReporter(
    reportPath: () async {
      final dir = await getApplicationSupportDirectory();
      return '${dir.path}/crash_report.txt';
    },
  );
  CrashReporter.instance = reporter;

  // f288: this install's own identity display name is the user's own data,
  // not a room's: register it once for the whole process lifetime, never
  // cleared, so a crash at app start, in a console/solo card game or on the
  // Friends screen can never echo the user's own name back. The lobby's
  // f279/f283 registrations stay per-session; this one outlives them all.
  try {
    final identity = await ScumIdentity.loadOrCreate();
    if (identity.displayName.trim().isNotEmpty) {
      CrashReporter.registerSensitive([identity.displayName], permanent: true);
    }
  } catch (_) {
    // a failed identity load must never block the app from starting: the
    // online paths load the identity again when they actually need it
  }

  // f291: the saved friend nicknames are the user's own persisted data too,
  // like the identity: register every saved friend name once, for the whole
  // process lifetime, never cleared, so a crash on the Friends screen (or
  // anywhere the store is loaded) can never echo a friend's saved nickname
  // back. The lobby's f279/f283 own-privacy registrations stay per-session;
  // this one outlives them all.
  try {
    final store = await FriendsStore.open();
    final names = store.friends
        .map((friend) => friend.name)
        .where((name) => name.trim().isNotEmpty)
        .toList();
    if (names.isNotEmpty) {
      CrashReporter.registerSensitive(names, permanent: true);
    }
  } catch (_) {
    // a failed friends load must never block the app from starting: the
    // online paths re-open the store when they actually need it
  }

  FlutterError.onError = (FlutterErrorDetails details) {
    unawaited(reporter.report(
      details.exception,
      details.stack ?? StackTrace.current,
    ));
  };
  ui.PlatformDispatcher.instance.onError = (Object error, StackTrace stack) {
    unawaited(reporter.report(error, stack));
    return true;
  };

  runApp(const ScumWithFriendsApp());
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
}

class ScumWithFriendsApp extends StatelessWidget {
  const ScumWithFriendsApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: appTitle,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF245E4E),
          surface: const Color(0xFFF4F1E9),
        ),
        useMaterial3: true,
        elevatedButtonTheme: ElevatedButtonThemeData(
          style: ElevatedButton.styleFrom(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 14),
            textStyle: const TextStyle(fontWeight: FontWeight.w700),
          ),
        ),
      ),
      home: const HomePage(),
    );
  }
}

class HomePage extends StatelessWidget {
  const HomePage({super.key});

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFFDCE8E1), Color(0xFF9BB9AA)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 460),
                child: Card(
                  elevation: 8,
                  child: Padding(
                    padding: const EdgeInsets.all(28),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(Icons.pets, size: 72),
                        const SizedBox(height: 12),
                        const Text(
                          appTitle,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            fontSize: 32,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          'Play Scum with up to three friends. Cats take every empty seat.',
                          textAlign: TextAlign.center,
                          style: Theme.of(context).textTheme.bodyLarge,
                        ),
                        const SizedBox(height: 28),
                        _MenuButton(
                          icon: Icons.pets,
                          label: 'Play with Cats',
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const LocalScumPage(),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        _MenuButton(
                          icon: Icons.explore,
                          label: 'Discover',
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => DiscoverPage(),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        _MenuButton(
                          icon: Icons.group_add,
                          label: 'Host Game',
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const OnlineLobbyPage.host(),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        _MenuButton(
                          icon: Icons.login,
                          label: 'Join Friends',
                          onPressed: () => Navigator.of(context).push(
                            MaterialPageRoute(
                              builder: (_) => const OnlineLobbyPage.join(),
                            ),
                          ),
                        ),
                        const SizedBox(height: 12),
                        _MenuButton(
                          icon: Icons.people,
                          label: 'Friends',
                          onPressed: () =>
                              showFriendsSheet(context, canInvite: false),
                        ),
                        const SizedBox(height: 18),
                        const Text(
                          'Voice and video use encrypted WebRTC, peer to '
                          'peer, no account.',
                          textAlign: TextAlign.center,
                          style: TextStyle(fontSize: 12),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _MenuButton extends StatelessWidget {
  final IconData icon;
  final String label;
  final VoidCallback onPressed;

  const _MenuButton({
    required this.icon,
    required this.label,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) => SizedBox(
        width: double.infinity,
        child: ElevatedButton.icon(
          icon: Icon(icon),
          label: Text(label),
          onPressed: onPressed,
        ),
      );
}

/// The original Scum table, preserved as an offline one-human/three-cat mode.
class LocalScumPage extends StatefulWidget {
  const LocalScumPage({super.key});

  @override
  State<LocalScumPage> createState() => _LocalScumPageState();
}

class _LocalScumPageState extends State<LocalScumPage> {
  final Random rng = Random();
  final SoundEffectPlayer soundPlayer = SoundEffectPlayer();
  final StreamController<ScumMatch> updates = StreamController.broadcast();
  SharedPreferences? preferences;
  BotLevel botLevel = BotLevel.defaultLevel;
  late List<int> catIndices;

  @override
  void initState() {
    super.initState();
    catIndices = [0, 1, 2, 3]..shuffle(rng);
    soundPlayer.init();
    SharedPreferences.getInstance().then((prefs) {
      if (!mounted) return;
      setState(() {
        preferences = prefs;
        botLevel = BotLevel.fromName(prefs.getString('botLevel'));
      });
    });
  }

  void _setBotLevel(BotLevel level) {
    setState(() => botLevel = level);
    preferences?.setString('botLevel', level.name);
  }

  ScumMatch _createMatch() {
    catIndices = [0, 1, 2, 3]..shuffle(rng);
    return ScumMatch(ScumRuleSet(), Random());
  }

  ScumMatch _initialMatch() {
    final prefs = preferences!;
    final saved = prefs.getString('localScumMatch');
    if (saved != null) {
      try {
        return ScumMatch.fromJson(jsonDecode(saved), rng);
      } catch (_) {
        prefs.remove('localScumMatch');
      }
    }
    return _createMatch();
  }

  void _saveMatch(ScumMatch? match) {
    final prefs = preferences;
    if (prefs == null) return;
    if (match == null) {
      prefs.remove('localScumMatch');
    } else {
      prefs.setString('localScumMatch', jsonEncode(match.toJson()));
    }
  }

  Widget _table(Layout layout) => Positioned.fromRect(
        rect: layout.cardArea(),
        child: Container(
          decoration: BoxDecoration(
            gradient: const LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [Color(0xFF237957), gameTableColor, Color(0xFF0E4935)],
            ),
            border: Border.all(color: const Color(0x668DB9A5), width: 2),
            borderRadius: BorderRadius.circular(24),
          ),
        ),
      );

  @override
  void dispose() {
    updates.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (preferences == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    final layout = computeLayout(context);
    return Scaffold(
      body: Stack(
        children: [
          Container(color: gameBackgroundColor),
          Padding(
            padding: layout.padding,
            child: Stack(
              children: [
                _table(layout),
                for (final i in [1, 2, 3])
                  AiPlayerImage(
                    layout: layout,
                    playerIndex: i,
                    catImageIndex: catIndices[i],
                  ),
                ScumMatchDisplay(
                  botLevel: botLevel,
                  initialMatchFn: _initialMatch,
                  createMatchFn: _createMatch,
                  saveMatchFn: _saveMatch,
                  mainMenuFn: () => Navigator.of(context).pop(),
                  dialogVisible: false,
                  catImageIndices: catIndices,
                  matchUpdateStream: updates.stream,
                  soundPlayer: soundPlayer,
                ),
                Positioned(
                  top: 8,
                  left: 8,
                  child: SafeArea(
                    child: Row(
                      children: [
                        FloatingActionButton.small(
                          heroTag: 'local-back',
                          onPressed: () => Navigator.of(context).pop(),
                          child: const Icon(Icons.arrow_back),
                        ),
                        const SizedBox(width: 8),
                        Tooltip(
                          message: 'How well the cats play',
                          child: Material(
                            color: const Color(0xD9F4F1E9),
                            borderRadius: BorderRadius.circular(12),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(horizontal: 10),
                              child: BotLevelDropdown(
                                level: botLevel,
                                onChanged: _setBotLevel,
                                textStyle: const TextStyle(fontSize: 14, color: Color(0xFF17382C)),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

/// Discover: a searching screen for starting a game with 1-3 random
/// strangers. On a match the lobby takes over the signaling client and room.
class DiscoverPage extends StatefulWidget {
  final Future<DiscoverSession> Function() sessionFactory;

  DiscoverPage({
    super.key,
    Future<DiscoverSession> Function()? sessionFactory,
  }) : sessionFactory = sessionFactory ?? _defaultSession;

  static Future<DiscoverSession> _defaultSession() async {
    final identity = await ScumIdentity.loadOrCreate();
    return DiscoverSession(
      signaling: SignalingClient(identity: identity),
      displayName: identity.displayName,
    );
  }

  @override
  State<DiscoverPage> createState() => _DiscoverPageState();
}

class _DiscoverPageState extends State<DiscoverPage> {
  DiscoverSession? session;
  int playersFound = 0;
  String? errorText;
  bool handedOff = false;

  @override
  void initState() {
    super.initState();
    unawaited(_start());
  }

  Future<void> _start() async {
    try {
      final next = await widget.sessionFactory();
      if (!mounted) {
        await next.cancel();
        await next.close();
        return;
      }
      session = next;
      next.status.listen((status) {
        if (mounted) setState(() => playersFound = status.playersFound);
      });
      next.outcome.then(_onOutcome, onError: (Object error) {
        if (error is DiscoverCancelledException) return;
        if (mounted) {
          setState(() => errorText = 'Could not find a game: $error');
        }
      });
      await next.start();
    } catch (error) {
      if (mounted) setState(() => errorText = 'Could not search: $error');
    }
  }

  void _onOutcome(DiscoverOutcome outcome) {
    if (!mounted) return;
    handedOff = true;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(
        builder: (_) => OnlineLobbyPage.discover(discover: outcome),
      ),
    );
  }

  void _cancel() {
    unawaited(session?.cancel());
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  void dispose() {
    final ending = session;
    if (ending != null) {
      unawaited(ending.cancel());
      unawaited(ending.close());
      // The lobby owns the client once a match is handed off.
      if (!handedOff) unawaited(ending.signaling.close());
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Discover')),
      body: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: Card(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.explore, size: 54),
                  const SizedBox(height: 16),
                  const Text(
                    'Searching for a game...',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    playersFound == 0
                        ? 'No players found yet.'
                        : '$playersFound player${playersFound == 1 ? '' : 's'} found',
                    key: const Key('discover_found'),
                  ),
                  const SizedBox(height: 4),
                  const Text(
                    'The lowest-numbered player who finds a game hosts it.',
                    textAlign: TextAlign.center,
                    style: TextStyle(fontSize: 12),
                  ),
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
                  OutlinedButton(
                    key: const Key('discover_cancel'),
                    onPressed: _cancel,
                    child: const Text('Cancel'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
