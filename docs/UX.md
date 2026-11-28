# UX / Product Design

## Brand direction

Scum With Friends should feel like the friendly physical card table from Cards With Cats, not a generic chat app.

- Felt green table and warm paper/ivory dialogs remain the visual foundation.
- Cats are supporting characters, not the headline: they visibly occupy only AI seats.
- Human seats use names, a simple person/avatar treatment, connection status, and speaking state.
- Network/voice controls stay small and peripheral so the cards remain the center of attention.
- Use the existing card art and animations wherever possible.

## Home

Primary choices, in order:

1. **Play with Cats** - instant local game.
2. **Discover** - start a game with 1-3 random strangers.
3. **Host Game** - create private room.
4. **Join Friends** - enter invite code.

Do not require login before any of these.

## Host flow

1. Enter/display saved name.
2. Create room.
3. Show large copyable room code and later a Share button/deep link.
4. Show four seats live:
   - human name + connected indicator
   - cat in every open seat
5. Microphone status/mute control.
6. Start immediately with any number of humans from 1-4.
7. Lock the room at start.

## Discover flow

1. Tap Discover (name is the saved display name, no login).
2. Searching screen: how many players were found and a Cancel button.
3. Among seekers seen in the last ~30 s the lowest pubkey hosts and
   invites the next 1-3 (oldest first); everyone else waits or joins.
   No coordinator, no server of ours.
4. A lone seeker starts with cats after a short wait (or is offered
   "Play with cats" right away).
5. Camera starts off, mic on; each player turns their camera on themselves.
6. After a match every stranger is asked about, one at a time: "Add <name>
   as a friend?" Strangers are never added automatically.

## Join flow

1. Enter/display saved name.
2. Enter room code or open invite link.
3. Join lobby.
4. Voice connects automatically after microphone permission.
5. Wait for host to start.

Errors should be specific: room not found, room full, game already started, network unavailable, microphone denied.

## Game table

The production online screen should converge back onto the existing table presentation:

- local hand across the bottom
- three opponents around the other table edges
- human name or cat identity at each seat
- each human opponent's seat shows their live camera video, rounded like the
  seat art, with their name, a muted-mic badge, and their initial/avatar
  while their camera is off; cat seats keep the cat art
- a small self-view in a corner with your own mic and camera toggles and a
  speaking indicator
- card count next to each opponent
- President/Vice President/Vice Scum/Scum role badge after round one
- speaking halo/meter for humans (the seat lights up while they speak)
- muted microphone icon if a player announces mute state over the `call_state` protocol
- current trick in the table center
- score/round available without leaving the table

The bootstrap uses legal-play buttons for the online vertical slice. This is intentional: it validates the network/rules split before the visual table is refactored to accept a remote seat model.

## Voice and video

Calls behave like any other video chat:

- Open mic and camera after permission, with echo cancellation/noise
  suppression/auto gain requested; the camera asks for a small picture
  (320x240 at up to 15 fps, ~300 kbps).
- One-tap mic mute, camera on/off, and a "camera and mic off" quick toggle.
- Leave call (and return to it) without leaving the table; leave table ends
  the online session.
- Tap an opponent's seat to mute them for you only, hide their video for you
  only, or adjust their volume. Nobody else is affected.
- Their seat shows their announced mic/camera state and lights up while they
  speak (voice activity from inbound audio stats).
- Each opponent's link is worded in the scoreboard and the seat's call sheet:
  "network: good / fair / poor", read from that peer's live WebRTC stats
  (round-trip time, packet loss and available bitrate). The word has
  hysteresis, so one blip does not flip it and a flapping or still-measuring
  link never reads "good" - it is fair/poor, or silent until first measured.
  Always in words, never colour alone.
- Switch camera (front/back on phones) and pick mic/camera/speaker where the
  platform allows; the app remembers your devices and mic/camera defaults.
- If camera permission is denied or the device has no camera, the call is
  voice-only - the seat shows an avatar and the game never crashes. If mic
  permission is denied, game continues and the UI says voice is off.
- Never automatically record.
- Push-to-talk: a words-labelled toggle ("Push-to-talk: on/off") next to the
  mic controls turns it on, remembered with your call defaults like your
  devices. With the option on the microphone is muted by default and live
  ONLY while you press and hold the Talk button; the button states the mode
  in words - "mic off (push-to-talk)" when idle, "holding to talk" while
  held - never colour alone. The hold wins over your own mute only during
  the hold, and releasing the button re-mutes. Opponents' seats follow your
  announced `call_state` micOn, so they see when you are live. With the
  option off the microphone behaves exactly as before.
- Later: speaking-indicator refinement, FrameCryptor E2EE
  verification phrase.

## Disconnect behavior

Guest disconnect:

- the seat is held for a 45 second reconnect grace (`seatGrace`): the name and
  avatar stay on the table, greyed with a badge and the word "away", their
  cards and their place in the round are untouched, and the turn waits
- the same friend reconnecting inside the window takes the seat straight back
- when the grace expires the seat changes to cat and the cat takes over
- remaining humans keep playing either way
- show a transient message in the polished table UI

Host disconnect in v0.1:

- session ends because host owns canonical state
- guests get a clear message and return to lobby/home

v0.2 host migration should snapshot canonical state to an elected guest before changing this behavior.

Shipped (f261): the elected successor - the lowest hex peerId among the human guests - keeps the host's latest validated canonical snapshot (`host_snapshot` messages, strictly increasing seqs), so a future host-migration task can take the room over. The takeover itself is still pending.

Shipped (f264): when the host drops, that successor adopts the snapshot and finishes the match on its own device; the departed host and any unreachable humans get cats in their seats. Re-hosting the surviving humans is still pending.

## Accessibility

- Never communicate suit/role/status by color alone.
- Keep card rank/suit text available to screen readers.
- Buttons have text labels, not icon-only action semantics.
- Respect large text where the physical table layout allows it.
- Voice is optional; all game information remains visual.
