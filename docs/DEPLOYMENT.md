# Deployment

> **Deprecated (sw04).** The app no longer runs or connects to any server of
> ours: signaling now rides public Nostr relays and ICE uses public STUN
> only (see `lib/online/network_config.dart`). The instructions below are
> kept only for operators who want the retired `server/` fallback.

## Recommended first production topology

Use one small public Linux VPS with:

- Dart signaling service on localhost TCP 8080.
- coturn on public UDP/TCP 3478 and TCP/TLS 5349.
- coturn relay UDP range 49160-49200.
- Caddy/nginx or Cloudflare Tunnel for `wss://signal.example.com/ws`.

TURN should have a direct public network path. Do not expect a normal HTTP reverse proxy or Cloudflare Tunnel to proxy generic TURN UDP traffic.

## 1. DNS

Example:

- `signal.example.com` -> reverse proxy / tunnel -> signaling:8080
- `turn.example.com` -> VPS public IP directly

## 2. Secrets

```sh
cp .env.example .env
openssl rand -hex 32
```

Put the generated value in both the signaling container's `TURN_SHARED_SECRET` and coturn's `--static-auth-secret` through Compose. Do not commit `.env`.

## 3. Firewall

Allow:

- 80/443 TCP if terminating HTTPS on the VPS
- 3478 UDP and TCP
- 5349 TCP for TURN/TLS
- 49160-49200 UDP relay range

Keep signaling port 8080 bound to localhost when a reverse proxy fronts it.

## 4. Start

```sh
cd server
cp .env.example .env
# edit .env
docker compose up -d --build
docker compose logs -f
```

Health check:

```sh
curl https://signal.example.com/health
```

## 5. TLS for TURN

For maximum reachability, configure a real certificate in coturn for `turn.example.com` and enable port 5349. Some restrictive networks block UDP 3478 but permit TURN/TLS over TCP.

## 6. Build the client against production

```sh
flutter build appbundle --release \
  --dart-define=SCUM_SIGNAL_URL=wss://signal.example.com/ws
```

## 7. Validation matrix

Test at least:

1. Two devices on same Wi-Fi (direct ICE path).
2. Wi-Fi host + cellular guest (NAT traversal).
3. Two restrictive networks with a forced TURN relay.
4. Four humans simultaneously.
5. Guest disconnect during their turn -> cat takeover.
6. Microphone permission denied -> gameplay still functions.
7. App background/foreground transition.
8. Bluetooth headset and phone speaker paths on Android.

Use WebRTC stats and coturn logs for connectivity debugging, but do not enable payload/content logging.
