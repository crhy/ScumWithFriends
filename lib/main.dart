import 'dart:async';
import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'common_ui.dart';
import 'online/online_lobby.dart';
import 'scum/scum.dart';
import 'scum_ui.dart';
import 'soundeffects.dart';

const appTitle = 'Scum With Friends';
const appVersion = '0.1.0';
const gameBackgroundColor = Color(0xFFC8D8CE);
const gameTableColor = Color(0xFF155F43);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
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
                        const SizedBox(height: 18),
                        const Text(
                          'Online voice uses encrypted WebRTC audio. No account required.',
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
  late List<int> catIndices;

  @override
  void initState() {
    super.initState();
    catIndices = [0, 1, 2, 3]..shuffle(rng);
    soundPlayer.init();
    SharedPreferences.getInstance().then((prefs) {
      if (mounted) setState(() => preferences = prefs);
    });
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
                    child: FloatingActionButton.small(
                      heroTag: 'local-back',
                      onPressed: () => Navigator.of(context).pop(),
                      child: const Icon(Icons.arrow_back),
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
