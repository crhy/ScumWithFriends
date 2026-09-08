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
2. **Host Game** - create private room.
3. **Join Friends** - enter invite code.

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
- card count next to each opponent
- President/Vice President/Vice Scum/Scum role badge after round one
- speaking halo/meter for humans
- muted microphone icon if a player announces mute state in the later presence protocol
- current trick in the table center
- score/round available without leaving the table

The bootstrap uses legal-play buttons for the online vertical slice. This is intentional: it validates the network/rules split before the visual table is refactored to accept a remote seat model.

## Voice

- Open mic after permission, with echo cancellation/noise suppression/auto gain requested.
- One-tap mute in the app bar/table chrome.
- If mic permission is denied, game continues and the UI says voice is off.
- Never automatically record.
- Later: push-to-talk, output selector, speaking indicators, FrameCryptor E2EE verification phrase.

## Disconnect behavior

Guest disconnect:

- seat changes to cat
- cat immediately takes over if it is that seat's turn
- remaining humans keep playing
- show a transient message in the polished table UI

Host disconnect in v0.1:

- session ends because host owns canonical state
- guests get a clear message and return to lobby/home

v0.2 host migration should snapshot canonical state to an elected guest before changing this behavior.

## Accessibility

- Never communicate suit/role/status by color alone.
- Keep card rank/suit text available to screen readers.
- Buttons have text labels, not icon-only action semantics.
- Respect large text where the physical table layout allows it.
- Voice is optional; all game information remains visual.
