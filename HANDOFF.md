# Clean PvP Queue handoff

Clean PvP Queue is a WoW Forever 1.60.1 addon (verified on UI build 71542, resources build 71139, Interface 16001) for running 2x5 and 3x5 battleground premade sessions with synchronized queueing, dedicated per-session chat channels, role and spec highlights, and a FIFO waiting list.

## Where things are

- Repo: github.com/miyankooo/CleanPvPQueue
- Local clone: ~/Developer/CleanPvPQueue, symlinked as `/Applications/World of Warcraft/_forever_/Interface/AddOns/CleanPvPQueue`.
- Saved data: `WTF/Account/<ACCOUNT>/SavedVariables/CleanPvPQueue.lua`.

## Files

| File | What it holds |
|---|---|
| `CleanPvPQueue.toc` | Interface 16001, version 1.1.0, icon 2022762, load order |
| `Core.lua` | names, secret-value guards, untainted `RaidWarningFrameTemplate` alerts, Forever spec/role/iLvl/rank detection, inspect queue, lobby & session channels, lockdown-safe priority whisper transport, community gate, slash commands, minimap launcher |
| `Session.lua` | Session IDs, public/private visibility, running sessions directory (no LFG board), 2x5/3x5 party slots (`LE_PARTY_CATEGORY_HOME` / `INSTANCE`), member ping relay, applicants & FIFO bench list, cross-party invites + member invite suggestions (`SUG`) + `InviteUnit` overflow hook, right-click unit menus, kick requests, leader handover, `/reload` recovery |
| `Sync.lua` | direct-whisper NTP clock sync (`GetTimePreciseSec`), latency-compensated frame-accurate `OnUpdate` auto-queue, multi-leader YES/NO vote consensus (`V`), post 12-16 leader ping advisor, eager out-of-combat `PVPReadyDialog` NO/Checking overlay |
| `Window.lua` | Blizzard-native `ButtonFrameTemplate` window on the 4 px / 8 px grid (no custom themes), two-column Ongoing Session Browser, native New Session dialog, Active Session 2x5/3x5 tab with host Edit menu and dedicated ready-check slot, copy dialogs |
| `Test.lua` | opt-in solo test mode (`/cpq test`) with zero real network traffic for testing the full session and battlemaster sync flow alone |
| `Libs/` | LibStub, CallbackHandler, LibDataBroker, LibDBIcon for the minimap button only |

## How it works

- Only members of community club ID 217005992 get the addon. Until `C_Club` reports that club, no channel is joined, no session restores and every addon message but `Y` is dropped. Anyone else sees a join view with Ask to Join, which sends `Y` on `CPQ`. Members with the community's `canGetTicket` privilege get a chat line with a Send Invite link that whispers the community invite link (addon code cannot send `C_Club.SendCharacterInvitation` on 1.60.1).
- Every session has a shareable ID such as `CPQ-wild-rabbit-howling` and a dedicated temporary WoW chat channel `CPQwildrabbithowling` (alphanumeric, max 31 characters).
- Everyone in the session with the addon auto-joins that session chat channel in `DEFAULT_CHAT_FRAME` so all 2 or 3 groups talk in one channel; leaving the session leaves the channel.
- Addon channels always join after existing channels (never `/1`).
- Lobby channel `CPQ` lists public ongoing sessions with live member previews. Private sessions stay unlisted and join only by ID. Players join a session by ID, join an open party slot, apply to an open spot or join the FIFO bench.
- Party leaders invite directly across parties (and overflow `/invite` automatically). Non-leader session members can suggest invites to any party in the session (`SUG`), giving that party's leader a one-click Invite or Ignore banner.
- Before and during countdown, leaders run a 5-packet direct whisper `PING`/`PONG` NTP sync (`GetTimePreciseSec`), confirm armed via `GOA`, subtract `1.5 * RTT` for Blizzard's two-round-trip battlemaster flow, and fire `C_GossipInfo.SelectOption` from `OnUpdate` at the same server instant.
- On match pop, leaders exchange `V` votes so YES requires consensus from every active leader and any single NO (or 4-second vote timeout) forces NO for all parties while keeping Enter Battle covered.
- Addon-equipped teammates silently share world ping over `PARTY` so the readiness strip suggests a lower-ping leader when any leader is 40 ms or higher or more than 10 ms off partners.

## Opening the window

- Click the minimap button, click Clean PvP Queue in the Addon Compartment, or type `/cpq`.

## Checking code

```sh
find . -name '*.lua' -not -path './Libs/*' -exec luajit -b {} /dev/null \;
```
