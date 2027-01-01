# Clean PvP Queue handoff

Clean PvP Queue is a WoW Forever 1.60.1 addon (verified on UI build 71619, resources build 71139, Interface 16001) for building 2x5 and 3x5 battleground premades with LFG, LFM needs, dedicated per-session chat channels and synchronized battlemaster queueing.

## Where things are

- Repo: https://github.com/miyankooo/CleanPvPQueue (public, MIT License)
- CurseForge: https://www.curseforge.com/wow/addons/clean-pvp-queue (Project ID `1898016`, approved and live)
- Local clone: `~/Developer/CleanPvPQueue`, symlinked as `/Applications/World of Warcraft/_forever_/Interface/AddOns/CleanPvPQueue`
- Release automation: `.github/workflows/release.yml` (release-please + `BigWigsMods/packager@v2` using `CF_API_TOKEN`) and `.github/workflows/interface.yml` (daily live WoW Forever interface check)
- Saved data: `WTF/Account/<ACCOUNT>/SavedVariables/CleanPvPQueue.lua`
- Upscaled icon: Figma file `5UFvP53Fw8cpHNuTzvHuQE`, page `124:2`, grid `135:476`, node `314:3` (`IconTexture: 2022762`, `achievement_rankedpvp_07.blp`), exported to `~/Desktop/Addon Icons CurseForge/CleanPvPQueue.jpg`

## Files

| File | What it holds |
|---|---|
| `CleanPvPQueue.toc` | Interface 16001, `@project-version@`, `X-Curse-Project-ID: 1898016`, icon `2022762`, load order |
| `Core.lua` | names, secret-value guards, untainted `RaidWarningFrameTemplate` alerts, 4 roles (`TANK`, `HEALER`, `DAMAGER`, `FC` with native faction flag atlas), Forever spec/role/iLvl/rank/zone detection, inspect queue, `CPQ` lobby + `CPQ<slug>` session channels, `OpenOrJoinSessionChannel` (`ChatFrameUtil.OpenChat`), lockdown-safe channel leaves, priority whispers, messages over 255 bytes split into `#` parts and joined on receipt, `217005992` community gate (`CLUB_ADDED` + `CLUB_REMOVED`), Community Finder listing (`ns.GetCommunityListing`), slash commands, minimap launcher |
| `Session.lua` | Session IDs, public/private visibility, host LFM flag + structured role/class needs (`SL`/`SS`), solo LFG board (`LG`/`LGX` with live zone updates and quiet 5-min match notices), 2x5/3x5 party slots (`LE_PARTY_CATEGORY_HOME` / `INSTANCE`), automatic session + channel leave when leaving a party or on `PL`/`TAKE`, member ping relay, applicants & FIFO bench list, cross-party invites + member invite suggestions (`SUG`) + `InviteUnit` overflow hook, right-click unit menus, kick requests, leader handover, `/reload` recovery |
| `Sync.lua` | direct-whisper NTP clock sync (`GetTimePreciseSec`), latency-compensated frame-accurate `OnUpdate` auto-queue, battlemaster matching across active leaders only (allows swapping BGs between games and auto-updates host `S.bg` on queue), multi-leader YES/NO vote consensus (`V`), post 12-16 leader ping advisor, eager out-of-combat `PVPReadyDialog` NO/Checking overlay, `ns.NextStep` (the one line that says what to do) and `ns.QueueBlocker` |
| `Window.lua` | Blizzard-native `ButtonFrameTemplate` window on the 4 px / 8 px grid (no custom themes), 3 top tabs in flow order (`Sessions`, `LFG`, `Active Session`, as `ns.TAB_*`), one join button that fits the player, native `New Session` dialog, `Join Chat`/`Chat /N` shortcuts, LFM needs editor, `WowStyle1FilterDropdownTemplate` + taint-free `InlineHyperlinkFrameTemplate` Whisper buttons in LFG, host Edit menu, dedicated ready-check slot, copy dialogs |
| `Tutorial.lua` | golden tips on an own `HelpTipTemplate` frame, one at a time per tab, seen tips in `db.tipsSeen`, `Show Tips` replays them |
| `tests/` | several simulated clients on stubbed WoW APIs, not packaged |
| `Test.lua` | opt-in solo test mode (`/cpq test [2|3|solo|yes|no|suggest|kick|ready|off]`, gated to community members) with zero real network traffic |
| `Libs/` | LibStub, CallbackHandler, LibDataBroker, LibDBIcon for the minimap button only |

## How it works

- Only members of community club ID `217005992` (Clean PvP) can use the addon or `/cpq test`. `CLUB_ADDED` unlocks access without a `/reload` and `CLUB_REMOVED` immediately clears sessions, LFG, channels and UI. Non-members only see the Discord link and either `Apply` (a `clubFinder` link that opens Blizzard's own application dialog, shown when the community has a public listing) or `Ask to Join` (`Y` on `CPQ`).
- Partner messages only count from the session's known leaders, its host or its members. The gate itself runs on each client, so it stops normal use, not a modified copy.
- Every session has a shareable ID (`CPQ-wild-rabbit-howling`) and temporary chat channel (`CPQwildrabbithowling`, max 31 chars) placed after existing channels (never `/1`). Leaving a session or leaving a party in a session leaves the channel automatically, and stale `CPQ*` session channels clean up on login or after lockdown.
- Lobby channel `CPQ` carries public sessions (`SL` with LFM flag and needed roles/classes) and solo LFG listings (`LG` with role, spec, level, iLvl, rank, zone, BGs and note).
- Readiness and queueing require all active party leaders to have the same battleground's battlemaster open, regardless of the session's starting battleground, so groups can swap between Warsong Gulch, Arathi Basin and Darkspear Islands smoothly.
- Leaders run a 5-packet direct whisper `PING`/`PONG` NTP sync, confirm armed via `GOA`, subtract `1.5 * RTT` and fire `C_GossipInfo.SelectOption` from `OnUpdate`. On match pop, leaders exchange `V` votes for YES/NO consensus while covering Enter Battle during checking/NO verdicts.

## Opening and checking

- Open in game: `/cpq`, minimap button or Addon Compartment.
- Syntax check: `find . -name '*.lua' -not -path './Libs/*' -exec luajit -b {} /dev/null \;`
- Simulated clients: `luajit tests/session.lua && luajit tests/window.lua`
- Store check: `GH_TOKEN="$(gh auth token -u miyankooo)" python3 -I ~/.claude/skills/wow-forever-dev/scripts/curseforge.py status ~/Developer/CleanPvPQueue`
- Release flow: push Conventional Commits to `main` as `miyanko <349053633+miyankooo@users.noreply.github.com>`, merge the `release-please` PR and let `release.yml` package and upload to GitHub Releases and CurseForge.
