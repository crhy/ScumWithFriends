# Scum With Friends Privacy Policy (Draft)

_Last updated: November 27, 2026_

Scum With Friends is designed for private card games with friends and does not require an account in its initial release.

## Information the app uses

Scum With Friends runs no server of its own. To play online, your device connects directly to a configurable list of public Nostr relays and publishes the events described in docs/PROTOCOL.md: your display name plus your (public by design) identity key when joining a room, and NIP-44 encrypted events addressed to specific peers for everything else.

The app may request microphone access so you can use real-time voice chat. Voice and video are carried between players by encrypted peer-to-peer WebRTC connections that never transit any relay. Scum With Friends does not intentionally record or store voice conversations anywhere.

## Game information

The host player's device maintains the authoritative card-game state for the current room. Other players receive only the game information required for their own seat and public table state. Card hands, moves and match history never reach a relay: relay-level signaling is encrypted to the recipient's key, and gameplay rides the peers' own WebRTC data channels.

## Retention

There is no Scum With Friends database. Public Nostr relays store and forward the events your app publishes for as long as their operators keep them; those events are either public identity data (join hellos) or NIP-44 ciphertext readable only by the addressed peer. No infrastructure of ours retains logs.

## Third-party network services

Internet play uses public Nostr relays (which see your IP address and encrypted events) and public STUN servers (which see your IP address and help peers discover how to reach each other). There is no TURN service: if your network blocks direct peer-to-peer, the app tells you and a cat plays that seat. Voice media remains encrypted by WebRTC while in transit between players.

## Local data

Each install keeps one identity keypair and a display name, plus the friends list (each friend's pubkey, name, and when you last played) - all only on your device. Losing this data means losing your in-game identity: nobody can recover or reset your key. The app may also store preferences, local match progress, and local statistics on your device. Removing the app or clearing its application data removes that local information, subject to operating-system backup behavior.

## Children

Scum With Friends is not designed to collect personal information from children. If the app is distributed in stores with age-specific requirements, this policy and the store disclosures should be updated to match the final release configuration.

## Changes

This policy will be updated if Scum With Friends adds accounts, cloud-synced statistics, public matchmaking, analytics, crash reporting, advertising, or other data-processing features.

## Contact

Project and issue tracker: https://github.com/crhy/ScumWithFriends

---

This is a project draft intended to match the v0.1 architecture. Review it before publishing and update the hosting provider/contact details used by the final release.
