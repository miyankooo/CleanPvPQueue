# Clean PvP Queue handoff

Clean PvP Queue is a WoW Forever addon for the Clean PvP community. Members list premade battleground groups, fill a raid, split it into parties of 5 and queue all parties together so they land in the same battleground. Version 0.10.0 runs on Forever 1.60.1 (build 71139, Interface 16001). Nothing past the test mode has run with real parties yet.

## Where things are

- Repo: github.com/miyankooo/CleanPvPQueue, private.
- Local clone: ~/Developer/CleanPvPQueue, symlinked as `/Applications/World of Warcraft/_forever_/Interface/AddOns/CleanPvPQueue`. Edits show in game after a `/reload`. A new file or a toc change needs a full game restart.
- Saved data: `WTF/Account/MARCOV/SavedVariables/CleanPvPQueue.lua`.
- Discord: discord.gg/4y4HVYP2dB.

## Files

| File | What it holds |
|---|---|
| `CleanPvPQueue.toc` | Interface, version, icon 2565243 and load order |
| `Core.lua` | names, the hidden channel, listings, the community gate, Ask to Join, slash commands and the minimap button |
| `Premade.lua` | the four step flow, party sync, the synced queue, verdicts, ready check, Deserter, AFK and the head count |
| `Test.lua` | test mode with made-up players |
| `Window.lua` | the window, its list rows, the bottom bar and the Check PvP copy dialog |
| `Libs/` | LibStub, CallbackHandler, LibDataBroker and LibDBIcon for the minimap button only |

## How it works

- Every member joins the hidden channel `CPQ` and talks over hidden addon messages with prefix `CleanPvPQueue`, tab separated. The message kinds are listed in the header comments of `Core.lua` and `Premade.lua`.
- Only members of community club ID 217005992 get the addon. Anyone else gets Ask to Join, and members with the community's invite link privilege whisper them the link.
- A listed group fills a raid, picks party leaders with I'll Lead, splits with Split Raid and then queues.
- Party sync skips the raid. A party leader adds other leaders by name, each accepts and the parties stay as they are. Only the leaders need the addon.
- The queue counts down 10 seconds on every screen. At zero each leader's addon picks the battlemaster's queue option, found by its gossip icon 132051. Pops within 1.5 seconds mean YES, otherwise NO.
- Players are keyed as `First-Surname` and shown as `First Surname`.

## Commands

- `/cpq` opens the window. `/cpq minimap` shows or hides the minimap button.
- `/cpq all <message>` posts a message in every party's chat through its leader.
- `/cpq test` runs a 15 player premade, `/cpq test no` the same ending in NO and `/cpq test sync` a party sync that starts alone.

## Checking code

Every Lua file must compile under LuaJIT, which has the client's Lua 5.1 limits. No output means it passed.

```sh
find . -name '*.lua' -not -path './Libs/*' -exec luajit -b {} /dev/null \;
```

Verify every API against the Forever source with the `wow-forever-dev` skill before using it.

## Open

- The whole flow still needs a test with two or three real parties: auto queue at zero, the wrong battleground check, party sync whispers and the head count inside.
- Unconfirmed: that members' clients report club ID 217005992 (`/dump C_Club.GetSubscribedClubs()`), that the battlemaster's queue option carries icon 132051 and that whispers to `First-Surname` reach the right player.
- The Invite button for join requests needs an invite link created once in the community's Invite Members window.
- Players without the addon still leave the raid themselves after Split Raid. Their new leader then invites them on their own.

## Rules for this addon

- The sync ideas come from Sakarnet Sync by Erk. Its code is private and is never copied, and Clean PvP Queue never speaks its protocol without his agreement.
- UI uses Blizzard templates, atlases, fonts and colours only, on the 8 px grid, as the `wow-forever-dev` skill's design reference sets out.
