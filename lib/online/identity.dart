import 'dart:math';

import 'package:dart_nostr/dart_nostr.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// One identity per install: a Nostr (secp256k1) keypair plus a display
/// name, stored with the app's other private data. A peer IS its pubkey;
/// there is no account, no login, and no server that can reset this key.
class ScumIdentity {
  static const prefPrivateKey = 'identityPrivateKeyV1';
  static const prefDisplayName = 'onlineDisplayName';

  final NostrKeyPairs keys;
  final String displayName;

  ScumIdentity({required this.keys, required this.displayName});

  /// Hex pubkey (64 chars). This is the peer id used everywhere: rooms,
  /// invites, the friends list and the WebRTC mesh.
  String get pubkey => keys.public;

  NostrLocalKeySigner get signer => NostrLocalKeySigner(keys);

  /// Loads this install's keypair, creating and saving one on first use.
  static Future<ScumIdentity> loadOrCreate() async {
    final prefs = await SharedPreferences.getInstance();
    final saved = prefs.getString(prefPrivateKey);
    final keys = saved == null || !_looksLikeKey(saved)
        ? NostrKeyPairs.generate()
        : NostrKeyPairs(private: saved);
    if (saved == null || !_looksLikeKey(saved)) {
      await prefs.setString(prefPrivateKey, keys.private);
    }
    final name = prefs.getString(prefDisplayName) ?? 'Friend';
    return ScumIdentity(keys: keys, displayName: cleanName(name));
  }

  static bool _looksLikeKey(String value) =>
      RegExp(r'^[0-9a-f]{64}$').hasMatch(value.trim().toLowerCase());

  Future<void> setDisplayName(String name) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(prefDisplayName, cleanName(name));
  }

  static String cleanName(String value) {
    final cleaned = value.trim().replaceAll(RegExp(r'\s+'), ' ');
    if (cleaned.isEmpty) return 'Friend';
    return cleaned.length <= 24 ? cleaned : cleaned.substring(0, 24);
  }

  static String randomRoomCode() {
    final rng = Random.secure();
    const alphabet = 'ABCDEFGHJKLMNPQRSTUVWXYZ23456789';
    return List.generate(
      6,
      (_) => alphabet[rng.nextInt(alphabet.length)],
    ).join();
  }
}
