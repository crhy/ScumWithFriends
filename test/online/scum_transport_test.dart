// Guards the ScumTransport contract that the whole host-authoritative online
// protocol rides on: PeerSenderTransport adapts the legacy sendToPeer
// callback, and InMemoryScumTransport is the in-process transport every
// online test builds rooms with. The module ships without a test of its own,
// so its own branches (false for unknown peers, `sent` recording, the
// handler-invoked-once and handler-replacement rules) are pinned here.
// Ends with tamper self-tests proving the guards are not vacuous.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scum_with_friends/online/scum_transport.dart';

void main() {
  group("PeerSenderTransport adapts the sendToPeer callback", () {
    test("send returns the callback's result unchanged (true and false)",
        () async {
      final received = <(String, Map<String, dynamic>)>[];
      final trueTransport = PeerSenderTransport(
        (peerId, message) {
          received.add((peerId, message));
          return Future.value(true);
        },
      );
      final message = {"type": "start", "seat": 2};
      expect(await trueTransport.send("peerA", message), isTrue);
      expect(received.length, 1);
      expect(received.single.$1, "peerA");
      expect(identical(received.single.$2, message), isTrue,
          reason: "the exact message map must reach the callback unchanged");

      final falseTransport = PeerSenderTransport(
        (peerId, message) => Future.value(false),
      );
      expect(await falseTransport.send("peerB", {"type": "x"}), isFalse);
    });

    test("multiple calls forward to the callback in order", () async {
      final order = <String>[];
      final transport = PeerSenderTransport((peerId, message) {
        order.add(peerId);
        return Future.value(true);
      });
      expect(await transport.send("one", {"n": 1}), isTrue);
      expect(await transport.send("two", {"n": 2}), isTrue);
      expect(await transport.send("one", {"n": 3}), isTrue);
      expect(order, ["one", "two", "one"]);
    });
  });

  group("InMemoryScumTransport contract", () {
    test("send to an unregistered peer returns false and changes nothing",
        () async {
      final transport = InMemoryScumTransport();
      final seen = <Map<String, dynamic>>[];
      transport.registerPeer("known", seen.add);
      final unknown = await transport.send("unknown", {"type": "ping"});
      expect(unknown, isFalse);
      expect(transport.sent, isEmpty,
          reason: "an unknown peer must append nothing to sent");
      expect(seen, isEmpty, reason: "an unknown peer must invoke no handler");
    });

    test("send records the pair and invokes the handler exactly once", () async {
      final transport = InMemoryScumTransport();
      final received = <Map<String, dynamic>>[];
      var calls = 0;
      transport.registerPeer("guest", (message) {
        calls++;
        received.add(message);
      });
      final message = {"type": "state", "turn": 3};
      expect(await transport.send("guest", message), isTrue);
      expect(calls, 1, reason: "the handler must be invoked exactly once");
      expect(received.single, same(message));
      expect(transport.sent.length, 1);
      expect(transport.sent.single.$1, "guest");
      expect(transport.sent.single.$2, same(message));
    });

    test("re-registering a peer replaces its handler", () async {
      final transport = InMemoryScumTransport();
      final oldCalls = <Map<String, dynamic>>[];
      final newCalls = <Map<String, dynamic>>[];
      transport.registerPeer("p", oldCalls.add);
      transport.registerPeer("p", newCalls.add);
      final message = {"type": "x"};
      expect(await transport.send("p", message), isTrue);
      expect(oldCalls, isEmpty, reason: "the replaced handler must not fire");
      expect(newCalls, [message]);
      expect(transport.sent.map((pair) => pair.$1), ["p"]);
    });

    test("each peer keeps its own handler; other peers stay untouched",
        () async {
      final transport = InMemoryScumTransport();
      final aSeen = <Map<String, dynamic>>[];
      final bSeen = <Map<String, dynamic>>[];
      transport.registerPeer("a", aSeen.add);
      transport.registerPeer("b", bSeen.add);
      final toA = {"type": "forA"};
      expect(await transport.send("a", toA), isTrue);
      expect(aSeen, [toA]);
      expect(bSeen, isEmpty, reason: "sending to a must not touch b's handler");
      expect(transport.sent.length, 1);
      expect(transport.sent.single.$1, "a");
      expect(await transport.send("b", {"type": "forB"}), isTrue);
      expect(bSeen.length, 1);
      expect(transport.sent.length, 2);
    });
  });

  group("tamper self-tests (scratch copies under build/scum-transport-tamper)",
      () {
    final tamperDir = Directory("build/scum-transport-tamper");

    setUpAll(() {
      if (tamperDir.existsSync()) tamperDir.deleteSync(recursive: true);
      tamperDir.createSync(recursive: true);
      final cleanSrc =
          File("lib/online/scum_transport.dart").readAsStringSync();

      void write(String name, String content) =>
          File("${tamperDir.path}/$name").writeAsStringSync(content);

      // Tamper 1: unknown peers return true instead of false.
      final unregistered = cleanSrc.replaceFirst(
          "if (handler == null) return false;",
          "if (handler == null) return true;");
      expect(unregistered, isNot(cleanSrc),
          reason: "unknown-peer tamper did not actually modify the source");
      write("scum_transport_unregistered_true.dart", unregistered);

      // Tamper 2: drop the sent.add recording.
      final dropped =
          cleanSrc.replaceFirst("    sent.add((peerId, message));\n", "");
      expect(dropped, isNot(cleanSrc),
          reason: "sent-recording tamper did not actually modify the source");
      write("scum_transport_sent_dropped.dart", dropped);

      // Tamper 3: invoke the handler twice.
      final twice = cleanSrc.replaceFirst(
          "    handler(message);\n",
          "    handler(message);\n    handler(message);\n");
      expect(twice, isNot(cleanSrc),
          reason: "handler-once tamper did not actually modify the source");
      write("scum_transport_handler_twice.dart", twice);

      // A single verify_test.dart that imports every tampered copy and runs
      // the original test's pinned expects against each. Every expect below
      // is what the clean test asserts; running it against a tampered copy
      // must make the matching expect fail.
      write("verify_test.dart", r'''
import 'package:flutter_test/flutter_test.dart';

import 'scum_transport_handler_twice.dart' as twice;
import 'scum_transport_sent_dropped.dart' as dropped;
import 'scum_transport_unregistered_true.dart' as unregistered;

void main() {
  test("unknown peer returning true breaks the unknown-peer pin", () async {
    final transport = unregistered.InMemoryScumTransport();
    // Original pin: an unregistered peerId gets false.
    expect(await transport.send("nobody", {"type": "ping"}), isFalse);
  });

  test("dropping sent.add breaks the sent-recording pin", () async {
    final transport = dropped.InMemoryScumTransport();
    transport.registerPeer("guest", (_) {});
    await transport.send("guest", {"type": "state"});
    // Original pin: exactly one (peerId, message) pair is recorded.
    expect(transport.sent.length, 1);
    expect(transport.sent.single.$1, "guest");
  });

  test("calling the handler twice breaks the handler-once pin", () async {
    final transport = twice.InMemoryScumTransport();
    var calls = 0;
    transport.registerPeer("guest", (_) => calls++);
    await transport.send("guest", {"type": "state"});
    // Original pin: the handler fired exactly once.
    expect(calls, 1);
  });
}
''');
    });

    tearDownAll(() {
      if (tamperDir.existsSync()) tamperDir.deleteSync(recursive: true);
    });

    test("every tamper makes the matching original expect fail", () {
      final flutter = File(
          "${Platform.environment['FLUTTER_ROOT'] ?? '/home/rhy/flutter'}/bin/flutter");
      expect(flutter.existsSync(), isTrue, reason: "flutter binary not found");
      final result = Process.runSync(
        flutter.path,
        ["test", "--reporter=expanded", "build/scum-transport-tamper/verify_test.dart"],
        stdoutEncoding: utf8,
        stderrEncoding: utf8,
      );
      final out = (result.stdout as String) + (result.stderr as String);
      expect(result.exitCode, isNot(0),
          reason: "tampered copies must break the original pins; output:\n$out");
      // Each of the three tampered pins must fail (flutter test prints "<name> [E]").
      for (final label in [
        "unknown peer returning true breaks the unknown-peer pin",
        "dropping sent.add breaks the sent-recording pin",
        "calling the handler twice breaks the handler-once pin",
      ]) {
        expect(out, contains("$label [E]"),
            reason: "verify test did not fail '$label'; output:\n$out");
      }
    });
  });
}
