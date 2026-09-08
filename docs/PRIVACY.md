# Scum With Friends Privacy Policy (Draft)

_Last updated: September 7, 2026_

Scum With Friends is designed for private card games with friends and does not require an account in its initial release.

## Information the app uses

When you host or join an online game, the service temporarily processes the display name you enter, an ephemeral room identifier, network connection information needed to connect players, and WebRTC signaling information. These are used to establish and maintain the game session.

The app may request microphone access so you can use real-time voice chat. Voice is carried between players using encrypted WebRTC media connections. Scum With Friends does not intentionally record or store voice conversations on its signaling service.

## Game information

The host player's device maintains the authoritative card-game state for the current room. Other players receive only the game information required for their own seat and public table state. The rendezvous/signaling service is not designed to store card hands or match histories.

## Retention

Online room membership is kept in memory only while the room is active and expires automatically. Production infrastructure may retain limited security and operational logs for a short period. Those logs should not contain voice content, card hands, or WebRTC media payloads.

## Third-party network services

Internet play can use STUN and TURN services to establish connections across routers and firewalls. Those network providers may process IP addresses and connection metadata as necessary to provide connectivity. Voice media remains encrypted by WebRTC while in transit.

## Local data

The app may store preferences, local match progress, and local statistics on your device. Removing the app or clearing its application data removes that local information, subject to operating-system backup behavior.

## Children

Scum With Friends is not designed to collect personal information from children. If the app is distributed in stores with age-specific requirements, this policy and the store disclosures should be updated to match the final release configuration.

## Changes

This policy will be updated if Scum With Friends adds accounts, cloud-synced statistics, public matchmaking, analytics, crash reporting, advertising, or other data-processing features.

## Contact

Project and issue tracker: https://github.com/crhy/ScumWithFriends

---

This is a project draft intended to match the v0.1 architecture. Review it before publishing and update the hosting provider/contact details used by the final release.
