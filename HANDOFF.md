# Clean PvP Queue handoff

Clean PvP Queue is a WoW Forever 1.60.1 addon (verified on UI build 71346, resources build 71139, Interface 16001) for running 2x5 and 3x5 battleground premade sessions with synchronized queueing, dedicated per-session chat channels, role and spec highlights, and a FIFO waiting list.

## Where things are

- Repo: github.com/miyankooo/CleanPvPQueue
- Local clone: ~/Developer/CleanPvPQueue, symlinked as `/Applications/World of Warcraft/_forever_/Interface/AddOns/CleanPvPQueue`.
- Saved data: `WTF/Account/<ACCOUNT>/SavedVariables/CleanPvPQueue.lua`.

## Files

| File | What it holds |
|---|---|
| `CleanPvPQueue.toc` | Interface 16001, version 1.1.0, icon 2565243, load order |
| `Core.lua` | names, secret-value guards, Forever spec/role/iLvl/rank detection, inspect queue, lobby & session channels, priority whisper transport, community gate, slash commands, minimap launcher |
| `Session.lua` | Session IDs, running sessions directory (no LFG board), 2x5/3x5 party slots, applicants & FIFO waiting list, cross-party invites + `InviteUnit` overflow hook, kick requests, leader handover, `/reload` recovery |
| `Sync.lua` | direct-whisper NTP clock sync (`GetTimePreciseSec`), latency-compensated frame-accurate `OnUpdate` auto-queue, calibrated queue/pop spread verdicts, combat-safe `PVPReadyDialog` NO/WAIT overlay |
| `Window.lua` | Blizzard-native `ButtonFrameTemplate` window on the 4 px / 8 px grid (no custom themes), two-column Ongoing Session Browser, Active Session 2x5/3x5 tab, copy dialogs |
| `Libs/` | LibStub, CallbackHandler, LibDataBroker, LibDBIcon for the minimap button only |

## How it works

- Only members of community club ID 217005992 get the addon. Until `C_Club` reports that club, no channel is joined, no session restores and every addon message but `Y` is dropped. Anyone else sees a join view with Ask to Join, which sends `Y` on `CPQ`. Members with the community's `canGetTicket` privilege get a chat line with a Send Invite link that whispers the community invite link (addon code cannot send `C_Club.SendCharacterInvitation` on 1.60.1).
- Every session has a shareable ID such as `CPQ-wild-rabbit-howling` and a dedicated temporary WoW chat channel `CPQwildrabbithowling` (alphanumeric, max 31 characters).
- Everyone in the session with the addon auto-joins that session chat channel in `DEFAULT_CHAT_FRAME` so all 2 or 3 groups talk in one channel; leaving the session leaves the channel.
- Addon channels always join after existing channels (never `/1`).
- Lobby channel `CPQ` lists ongoing sessions with live member previews. Players join a session by ID, join an open party slot, apply to an open player slot, or join the FIFO waiting list.
- Before and during countdown, leaders run a 5-packet direct whisper `PING`/`PONG` NTP sync (`GetTimePreciseSec`), confirm armed via `GOA`, subtract `1.5 * RTT` for Blizzard's two-round-trip battlemaster flow, and fire `C_GossipInfo.SelectOption` from `OnUpdate` at the same server instant.

## Opening the window

- Click the minimap button, click Clean PvP Queue in the Addon Compartment, or type `/cpq`.

## Checking code

```sh
find . -name '*.lua' -not -path './Libs/*' -exec luajit -b {} /dev/null \;
```
