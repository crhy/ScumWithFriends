import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:scum_with_friends/online/friends.dart';
import 'package:scum_with_friends/online/identity.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('identity', () {
    test('one keypair per install, saved with the app private data', () async {
      SharedPreferences.setMockInitialValues({});
      final first = await ScumIdentity.loadOrCreate();
      final again = await ScumIdentity.loadOrCreate();
      expect(again.pubkey, first.pubkey);
      expect(again.keys.private, first.keys.private);
      final prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(ScumIdentity.prefPrivateKey), isNotNull);
      expect(first.pubkey, hasLength(64));
    });

    test('a corrupt stored key is replaced, not crashed on', () async {
      SharedPreferences.setMockInitialValues({
        ScumIdentity.prefPrivateKey: 'not-a-key',
      });
      final identity = await ScumIdentity.loadOrCreate();
      final repaired = await ScumIdentity.loadOrCreate();
      expect(identity.pubkey, repaired.pubkey);
    });

    test('room codes are 6 unambiguous characters, upper case', () {
      final codes = {for (var i = 0; i < 200; i++) ScumIdentity.randomRoomCode()};
      expect(codes.length, 200);
      for (final code in codes) {
        expect(code, hasLength(6));
        expect(RegExp(r'^[A-HJ-NP-Z2-9]{6}$').hasMatch(code), isTrue);
      }
    });
  });

  group('friends store', () {
    test('a match saves every human opponent', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await FriendsStore.open();
      expect(store.friends, isEmpty);
      await store.recordMatch(pubkey: 'aa' * 32, name: 'Sam');
      await store.recordMatch(pubkey: 'bb' * 32, name: 'Ana');
      expect(store.friends.map((f) => f.name), containsAll(['Sam', 'Ana']));
      // Playing again refreshes the existing entry, not a duplicate.
      await store.recordMatch(pubkey: 'aa' * 32, name: 'Sam Jr');
      final sam = store.friends.where((f) => f.pubkey == 'aa' * 32).toList();
      expect(sam, hasLength(1));
      expect(sam.single.name, 'Sam Jr');
    });

    test('rename sticks', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await FriendsStore.open();
      await store.recordMatch(pubkey: 'cc' * 32, name: 'Cass');
      expect(await store.rename('cc' * 32, 'Cassie'), isTrue);
      expect(store.byPubkey('cc' * 32)?.name, 'Cassie');
      expect(await store.rename('cc' * 32, '   '), isFalse);
      expect(await store.rename('dd' * 32, 'never'), isFalse);
    });

    test('remove deletes for good', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await FriendsStore.open();
      await store.recordMatch(pubkey: 'ee' * 32, name: 'Ell');
      expect(await store.remove('ee' * 32), isTrue);
      expect(store.friends, isEmpty);
      expect(await store.remove('ee' * 32), isFalse);
    });

    test('friends sort by last played', () async {
      SharedPreferences.setMockInitialValues({});
      final store = await FriendsStore.open();
      await store.recordMatch(
        pubkey: '11' * 32,
        name: 'Old',
        playedAt: DateTime(2026, 1, 1),
      );
      await store.recordMatch(
        pubkey: '22' * 32,
        name: 'New',
        playedAt: DateTime(2026, 11, 27),
      );
      expect(store.friends.first.name, 'New');
    });
  });
}
