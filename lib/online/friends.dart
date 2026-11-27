import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// One human opponent seen in a match. A friend is (pubkey, name,
/// lastPlayedAt) and lives only on this device: there is no global social
/// graph, nobody can add you, and removing a friend removes them for good.
class Friend {
  final String pubkey;
  final String name;
  final DateTime lastPlayedAt;

  const Friend({
    required this.pubkey,
    required this.name,
    required this.lastPlayedAt,
  });

  Map<String, dynamic> toJson() => {
    'pubkey': pubkey,
    'name': name,
    'lastPlayedAt': lastPlayedAt.toIso8601String(),
  };

  factory Friend.fromJson(Map<String, dynamic> json) => Friend(
    pubkey: json['pubkey'] as String,
    name: json['name'] as String? ?? 'Friend',
    lastPlayedAt:
        DateTime.tryParse(json['lastPlayedAt'] as String? ?? '') ??
        DateTime.now(),
  );

  Friend renamed(String newName) =>
      Friend(pubkey: pubkey, name: newName, lastPlayedAt: lastPlayedAt);
}

/// Local friends store. After every online match every human opponent is
/// saved here (pubkey, name, last played). The Friends screen lists,
/// renames and removes them; "Invite" sends an encrypted invite event to
/// the friend's pubkey (see SignalingClient.sendInvite).
class FriendsStore {
  static const friendsKey = 'friendsListV1';

  final SharedPreferences prefs;

  FriendsStore(this.prefs);

  static Future<FriendsStore> open() async =>
      FriendsStore(await SharedPreferences.getInstance());

  List<Friend> get friends {
    final raw = prefs.getString(friendsKey);
    if (raw == null) return const [];
    try {
      final decoded = jsonDecode(raw) as List;
      final list = decoded
          .map((v) => Friend.fromJson(Map<String, dynamic>.from(v as Map)))
          .toList();
      list.sort((a, b) => b.lastPlayedAt.compareTo(a.lastPlayedAt));
      return list;
    } catch (_) {
      return const [];
    }
  }

  Friend? byPubkey(String pubkey) {
    for (final friend in friends) {
      if (friend.pubkey == pubkey) return friend;
    }
    return null;
  }

  /// Saves (or refreshes) a human opponent after a match.
  Future<void> recordMatch({
    required String pubkey,
    required String name,
    DateTime? playedAt,
  }) async {
    final at = playedAt ?? DateTime.now();
    final updated = <Friend>[
      for (final friend in friends)
        if (friend.pubkey != pubkey) friend,
      Friend(pubkey: pubkey, name: name, lastPlayedAt: at),
    ];
    await prefs.setString(friendsKey, jsonEncode(updated));
  }

  Future<bool> rename(String pubkey, String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) return false;
    final existing = byPubkey(pubkey);
    if (existing == null) return false;
    final updated = [
      for (final friend in friends)
        if (friend.pubkey == pubkey)
          friend.renamed(trimmed)
        else
          friend,
    ];
    await prefs.setString(friendsKey, jsonEncode(updated));
    return true;
  }

  Future<bool> remove(String pubkey) async {
    if (byPubkey(pubkey) == null) return false;
    final updated = [
      for (final friend in friends)
        if (friend.pubkey != pubkey) friend,
    ];
    await prefs.setString(friendsKey, jsonEncode(updated));
    return true;
  }
}
