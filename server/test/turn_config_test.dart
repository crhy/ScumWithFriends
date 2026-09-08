import 'package:test/test.dart';

import '../bin/server.dart';

void main() {
  test('TURN config emits short-lived REST credentials when configured', () {
    const config = TurnConfig(
      host: 'turn.example.com',
      secret: 'unit-test-secret',
      ttlSeconds: 3600,
    );
    final servers = config.iceServersFor('peer-123');

    expect(servers, hasLength(2));
    expect(servers[1]['username'].toString(), contains(':peer-123'));
    expect(servers[1]['credential'].toString(), isNotEmpty);
    expect((servers[1]['urls'] as List).first, startsWith('turn:'));
  });

  test('TURN config falls back to STUN-only without a secret', () {
    const config = TurnConfig(host: null, secret: null, ttlSeconds: 3600);
    final servers = config.iceServersFor('peer-123');
    expect(servers, hasLength(1));
  });
}
