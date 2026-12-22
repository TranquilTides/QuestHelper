# QuestHelper

An [Ashita v4](https://www.ashitaxi.com/) addon for Final Fantasy XI that shows your active
quests and missions in its own window and lets you search every quest and mission.

## Features

- **Look**: styled after the CatsEyeXI VanaCore Auction House: dark glass window, aurora
  header, uppercase tabs, sidebar, card list and a detail card. Seven colour themes under the
  gear button. The minimize button in the header shrinks the window to a small "QH" pill:
  click it to restore, drag it to move it (position saved per character). Fonts are Inter and Rajdhani (SIL Open Font License, see `questhelper/fonts/`).
- **Active tab**: your current nation and expansion missions, and your active quests grouped
  by quest log (San d'Oria, Bastok, Jeuno, Aht Urhgan, Adoulin, and so on). Pick one expansion
  in the sidebar to see only that one; the Search tab has the same choice.
- **Search tab**: search all quests and missions by name, area, mission number
  (for example `promathia 3-2`) or NPC name. Filter by quests/missions, by log, and by
  status (active, completed, not started).
  Quests are listed in progression order (by the level, fame and earlier quests they need,
  `tools/gen_order.py`), missions in story order. Hand corrections: `tools/data/quest_order.tsv`.
- **Wiki details in the window**: picking a quest or mission loads its BG Wiki page in the
  background (or its FFXIclopedia page when BG Wiki has nothing for it) (start NPC, description, requirements, reward, walkthrough, notes) and shows it
  in the details pane. Pages are cached on disk under `config/addons/questhelper/wiki/`.
  Downloads run through the `curl.exe` that ships with Windows 10/11, started hidden, because
  some launchers (Vanacore) block TLS connections from addons.
- **Step locations**: hover a walkthrough step for a card with its zone, map number and grid
  square (lit on a mini A-P by 1-15 map grid). It comes from the wiki: the BG Wiki pages of
  the NPCs and monsters the step links to (their Location/Zone and Position), the zones and
  squares the step names, and the page header's start NPC. Looked-up pages are cached.
- **Chain**: Previous and Next buttons (from the wiki page header) open the quest or mission
  before and after the selected one; ones missing from the bundled data still show their wiki page.
- **RoV tab (Rhapsodies of Vana'diel)**: the whole RoV story in order (1-1 to 3-35) with your
  current mission highlighted, done / still to do filters, per-chapter progress, each mission's
  type and reward, and the requirement from another storyline you need before it (numbers and
  names from BG Wiki's mission table, `tools/gen_rov.py`). Progress comes from packet 0x056.
- **RoE tab (Records of Eminence)**: your records in progress with progress bars
  (from packet 0x111), completed records (0x112), and every record with its goal, rewards and
  zones. Take a record or drop one (with a confirm click) from its card, up to the game's 30
  slots; the addon sends the same packets as the in-game menu (0x10C / 0x10D). The sidebar shows
  Sparks, Unity Accolades, Deeds and Number Completed (packets 0x110 / 0x113; the addon asks
  for currencies with 0x10F at most once a minute while the tab is open). Record data comes from LandSandBoat (`tools/gen_roe.py`). Servers that turn
  RoE off send nothing, and the tab says so.
- **Updates from tranquilxi.com**: the addon checks `https://tranquilxi.com/dl/questhelper/manifest.txt` when it
  loads and every 6 hours (switch under the gear), says in chat when a new version is out, and
  `/qh update` or the header's Update button downloads it, checks every file's size, installs it
  and reloads the addon. No GitHub account or token is needed: the TranquilXI server publishes
  `main` from GitHub every 15 minutes (each version in its own folder, `/dl/questhelper/<version>/`).
  After changing files, run `python3 tools/make_manifest.py`.
- **Current step**: active quests and missions show which walkthrough step you are on, both
  in the details pane and under each entry on the Active tab. See below for how it is worked out.
- **Expansions tab**: turn off expansions your server does not have (for example a level 75
  server). Their quests and missions disappear from the Active and Search tabs. One click sets
  "Level 75 era" (Original through WotG plus the three add-on scenarios). Saved per character.
- Your log is cached per character, so it is there right after the addon loads.

## Install

1. Copy the `questhelper` folder into your Ashita `addons` folder, so you have
   `Ashita/addons/questhelper/questhelper.lua`.
2. In game: `/addon load questhelper`
3. Zone once (or log in with the addon loaded) so the game sends your quest log.

## Commands

| Command | What it does |
| --- | --- |
| `/qh` | Toggle the window (`/questhelper` also works) |
| `/qh show`, `/qh hide` | Show or hide the window |
| `/qh search <words>` | Open the Search tab with those words |
| `/qh status` | Print how many quests are tracked |
| `/qh debug` | Print the raw mission values from the log packets |
| `/qh clear` | Forget the cached log for this character |
| `/qh wikiclear` | Reload wiki pages (from the disk cache, or the wiki) |
| `/qh update` | Check tranquilxi.com for a new version and install it |
| `/qh version` | Show the installed and latest versions |

## How it reads your log

The server sends packet `0x056` (quest/mission log) on login, on every zone change, and when a
quest or mission changes. Each packet carries a "port" value that says which log it is:

| Port | Contents |
| --- | --- |
| `0x0050`-`0x0088`, `0x00E0`, `0x00F0`, `0x0100` | In-progress quest bitfields, one per quest log |
| `0x0090`-`0x00C8`, `0x00E8`, `0x00F8`, `0x0108` | Completed quest bitfields |
| `0x0080` (upper 16 bytes) | Current Assault, ToAU, WotG and Campaign missions |
| `0xFFFF` | Nation, current nation mission, RoZ, CoP, ACP/AMK/ASA, SoA, RoV |
| `0xFFFE` | The Voracious Resurgence |
| `0x00D0` | Completed nation and Zilart missions |
| `0x00D8` | Completed ToAU and WotG missions |

Layout references: [atom0s/XiPackets 0x0056](https://github.com/atom0s/XiPackets/tree/main/world/server/0x0056)
and LandSandBoat `src/map/packets/s2c/0x056_mission*.cpp`.

## How the current step is worked out

The game does not tell the client which step of a quest you are on, so QuestHelper infers it:

1. Each walkthrough step from the wiki keeps the pages it links to (NPCs, items, key items).
2. If you own a linked key item, or an item in any of your bags, that step places you:
   "...receive an Ointment" means you are past that step, "trade her the Ointment Case" means
   you are on it. The furthest match wins.
3. If nothing matches, it assumes step 1.
4. Click any step to set it yourself (saved per character). "Auto-detect" goes back to the guess.

## Data

`questhelper/data/quests.lua` and `questhelper/data/missions.lua` are generated from a
[LandSandBoat](https://github.com/LandSandBoat/server) checkout (GPLv3):

```sh
git clone --depth 1 https://github.com/LandSandBoat/server /tmp/lsb
python3 tools/gen_data.py /tmp/lsb
python3 tools/gen_order.py /tmp/lsb   # after gen_data.py: progression order
```

Each entry has `log`, `id`, `name`, `exp` (expansion; for city and area quests it is inferred
from the zones the quest's NPCs are in, and the wiki's Expansion field wins once a page is opened), optional `label` (mission number), `npcs` (`name` and `zone`
id), and `approx = true` when the name came from an internal ID constant rather than a real
title. Fix names or add notes in `questhelper/data/overrides.lua`; that file is not overwritten.

## Tests

The packet decoding and search can be tested without the game:

```sh
luajit tests/test_offline.lua
luajit tests/test_wiki.lua
luajit tests/test_ui.lua
```

## License

GPLv3. See [LICENSE](LICENSE).
