#!/usr/bin/env python3
"""
Generate questhelper/data/order.lua: the order quests are normally done in.

Usage:
    python3 tools/gen_order.py /path/to/LandSandBoat/server

Each quest gets an approximate level from what it takes to start it:
  - the level, fame, earlier quests and expansion missions its LandSandBoat script checks,
  - or tools/data/quest_order.tsv, for quests without a (complete) script,
  - or, when neither says anything, the levels of the quests with the nearest ids.
A quest never sits before a quest it requires. Within a level, follow-ups come right after
the quest they follow, and everything else keeps the game's own id order.

Only quests that are in questhelper/data/quests.lua are listed.
"""
import os
import re
import statistics
import sys

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
from gen_data import QUEST_LOG_CONST, parse_id_blocks  # noqa: E402

SETTINGS = {'ADVANCED_JOB_LEVEL': 30, 'AF1_QUEST_LEVEL': 40, 'AF2_QUEST_LEVEL': 50, 'AF3_QUEST_LEVEL': 50}
FAME_LEVEL = {0: 1, 1: 1, 2: 8, 3: 16, 4: 25, 5: 35, 6: 45, 7: 55, 8: 60, 9: 65}
WEAPON_SKILL_LEVEL = 71      # weapon skill quests ask for 230-250 combat skill
KEY_ITEM_LEVEL = {'AIRSHIP_PASS': 30, 'SILVER_BELL': 25}
COP_CHAPTER_LEVEL = {1: 30, 2: 35, 3: 40, 4: 50, 5: 55, 6: 60, 7: 70, 8: 75}
MISSION_SPAN = {'TOAU': (60, 75), 'WOTG': (50, 75), 'ZILART': (55, 75)}
TAVNAZIA, TAVNAZIA_LEVEL = 26, 40    # the Safehold opens after Promathia chapter 2
# Abyssea's story quests; the repeatable area quests come after them.
ABYSSEA_STORY = range(160, 187)

QUEST_REF = re.compile(
    r'(?:hasCompletedQuest\(\s*xi\.questLog\.([A-Z_]+),\s*xi\.quest\.id\.\w+\.([A-Z0-9_]+)\s*\))|'
    r'(?:getQuestStatus\(\s*xi\.questLog\.([A-Z_]+),\s*xi\.quest\.id\.\w+\.([A-Z0-9_]+)\s*\)\s*(?:==|>=)\s*xi\.questStatus\.QUEST_(?:COMPLETED|ACCEPTED))')
MISSION_REF = re.compile(
    r'hasCompletedMission\(\s*xi\.mission\.log_id\.([A-Z_]+),\s*xi\.mission\.id\.\w+\.([A-Z0-9_]+)\s*\)|'
    r'getCurrentMission\(\s*xi\.mission\.log_id\.([A-Z_]+)\s*\)\s*[=>]+\s*xi\.mission\.id\.\w+\.([A-Z0-9_]+)')


def read(path):
    with open(path, encoding='utf-8') as f:
        return f.read()


def mission_levels(root):
    """(log const, mission const) -> approximate level, for the expansions quests refer to."""
    text = read(os.path.join(root, 'scripts/globals/missions.lua'))
    blocks = parse_id_blocks(text, 'xi.mission.id =', re.compile(
        r'^\s{4}\[xi\.mission\.area\[xi\.mission\.log_id\.([A-Z_]+)\]\]\s*='))
    out = {}
    for log, entries in blocks.items():
        if log == 'COP':
            for const, mid in entries:
                out[(log, const)] = COP_CHAPTER_LEVEL.get(cop_chapter(mid), 30)
        elif log in MISSION_SPAN:
            lo, hi = MISSION_SPAN[log]
            top = max(mid for _, mid in entries if mid < 1000)
            for const, mid in entries:
                out[(log, const)] = round(lo + (hi - lo) * min(mid, top) / top)
    return out


def cop_chapter(mid):
    # CoP ids: 101-128 chapter 1, 138-248 chapter 2, 257-3xx chapter 3, then 4xx-8xx.
    if mid < 138:
        return 1
    if mid < 257:
        return 2
    return min(8, max(3, mid // 100))


def start_checks(text):
    """The conditions under which a quest script offers the quest."""
    text = re.sub(r'--.*', '', text)
    checks = re.findall(r'check = function\(.*?\n\s+end,?\n', text, re.S)
    offered = [c for c in checks if 'QUEST_AVAILABLE' in c]
    return offered[0] if offered else None


def read_script(text):
    """(level, fame, quest prerequisites, mission prerequisites) or None without a start check."""
    check = start_checks(text)
    if check is None:
        return None
    level = 0
    for v in re.findall(r'getMainLvl\(\)\s*[>=]=\s*(\d+|xi\.settings\.main\.\w+)', check):
        level = max(level, int(v) if v.isdigit() else SETTINGS.get(v.split('.')[-1], 0))
    for v in re.findall(r'getLevelCap\(\)\s*==\s*(\d+)', check):
        level = max(level, int(v))
    if 'WEAPON_TRAINING_GUIDE' in check:
        level = max(level, WEAPON_SKILL_LEVEL)
    for k, v in KEY_ITEM_LEVEL.items():
        if 'hasKeyItem(xi.keyItem.%s)' % k in check:
            level = max(level, v)
    fame = max([int(v) for v in re.findall(r'getFameLevel\(.*?\)+\s*>=\s*(\d+)', check)] or [0])
    quests = [(a or c, b or d) for a, b, c, d in QUEST_REF.findall(check)]
    missions = [(a or c, b or d) for a, b, c, d in MISSION_REF.findall(check)]
    if 'hasCompletedFirstQuest' in check:
        quests.append(('CRYSTAL_WAR', 'STEAMED_RAMS'))
    return level, fame, quests, missions


def read_overrides(path):
    out = {}
    for line in read(path).splitlines():
        if not line.strip() or line.startswith('#'):
            continue
        cols = line.split('\t')
        log, const, level, fame = cols[0], cols[1], int(cols[2]), int(cols[3])
        quests, missions = [], []
        for ref in filter(None, (cols[4] if len(cols) > 4 else '').split(',')):
            if ':' in ref:
                mlog, mconst = ref.split(':')
                missions.append((mlog.upper(), mconst))
            elif '.' in ref:
                quests.append(tuple(ref.split('.')))
            else:
                quests.append((log, ref))
        out[(log, const)] = (level, fame, quests, missions)
    return out


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(1)
    root = sys.argv[1]
    repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

    listed, in_tavnazia = set(), set()
    for line in read(os.path.join(repo, 'questhelper/data/quests.lua')).splitlines():
        m = re.match(r'\s*\{ log=(\d+), id=(\d+),', line)
        if m:
            listed.add((int(m[1]), int(m[2])))
            zone = re.search(r'zone=(\d+)', line)  # the first NPC is normally the one who starts it
            if zone and int(zone[1]) == TAVNAZIA:
                in_tavnazia.add((int(m[1]), int(m[2])))
    blocks = parse_id_blocks(read(os.path.join(root, 'scripts/globals/quests.lua')), 'xi.quest.id =', re.compile(
        r'^\s{4}\[xi\.quest\.area\[xi\.questLog\.([A-Z_]+)\]\]\s*='))
    ids = {(log, const): (QUEST_LOG_CONST[log], qid) for log, entries in blocks.items()
           for const, qid in entries if (QUEST_LOG_CONST[log], qid) in listed}
    missing = listed - set(ids.values())
    if missing:
        sys.exit(f'not in the LandSandBoat checkout: {sorted(missing)}')

    facts = {}
    for dirpath, _, files in os.walk(os.path.join(root, 'scripts/quests')):
        for fn in sorted(files):
            if not fn.endswith('.lua') or fn == 'helpers.lua':
                continue
            text = read(os.path.join(dirpath, fn))
            m = re.search(r'Quest:new\(\s*xi\.questLog\.([A-Z_]+)\s*,\s*xi\.quest\.id\.\w+\.([A-Z0-9_]+)', text)
            info = read_script(text) if m else None
            if info and m.groups() in ids:
                facts.setdefault(m.groups(), info)
    scripted = len(facts)
    overrides = read_overrides(os.path.join(repo, 'tools/data/quest_order.tsv'))
    for key, (level, fame, quests, missions) in overrides.items():
        if key not in ids:
            sys.exit(f'quest_order.tsv: unknown quest {key}')
        old = facts.get(key, (0, 0, [], []))
        facts[key] = (level or old[0], fame or old[1], quests or old[2], missions or old[3])

    mlevels = mission_levels(root)
    for key, (_, _, quests, missions) in facts.items():
        for ref in quests:
            if ref not in ids:
                print(f'warning: {key} requires unknown quest {ref}')
        for ref in missions:
            if ref[0] in ('COP', 'TOAU', 'WOTG', 'ZILART') and ref not in mlevels:
                print(f'warning: {key} requires unknown mission {ref}')

    levels = {}

    def level_of(key, seen=()):
        if key in levels:
            return levels[key]
        if key not in facts or key in seen:
            return 1
        level, fame, quests, missions = facts[key]
        best = max([level or 1, FAME_LEVEL[min(fame, 9)]] + [mlevels.get(m, 1) for m in missions]
                   + [level_of(q, seen + (key,)) for q in quests if q in ids])
        if ids[key] in in_tavnazia:
            best = max(best, TAVNAZIA_LEVEL)
        levels[key] = best
        return best

    for key in facts:
        level_of(key)

    # Abyssea and Adoulin are end-level content throughout, so only what follows what matters
    # there (story first in Abyssea).
    for key, (log, qid) in ids.items():
        if log == 8:
            levels[key] = 75 if qid in ABYSSEA_STORY else 80
        elif log in (9, 10):
            levels[key] = 99

    guessed = 0
    order = {}
    for log in sorted({v[0] for v in ids.values()}):
        keys = sorted((k for k, v in ids.items() if v[0] == log), key=lambda k: ids[k][1])
        known = [k for k in keys if k in levels]
        final = dict((k, levels[k]) for k in known)
        for k in keys:
            if k not in final:
                guessed += 1
                near = sorted(known, key=lambda n: abs(ids[n][1] - ids[k][1]))[:7]
                final[k] = statistics.median_high([levels[n] for n in near]) if near else 1

        needs = {k: [q for q in facts.get(k, (0, 0, [], []))[2] if q in final and q != k] for k in keys}
        rank = sorted(keys, key=lambda k: (final[k], ids[k][1]))
        done, out = set(), []

        def emit(k):
            done.add(k)
            out.append(ids[k][1])
            for f in rank:
                if f not in done and k in needs[f] and final[f] == final[k] and all(q in done for q in needs[f]):
                    emit(f)

        while len(out) < len(keys):
            ready = next((k for k in rank if k not in done and all(q in done for q in needs[k])), None)
            if ready is None:  # quests that require each other
                ready = next(k for k in rank if k not in done)
                print(f'warning: circular requirement at {ready}')
            emit(ready)
        order[log] = out
        if os.environ.get('SHOW'):
            const = {ids[k][1]: k for k in keys}
            print(f'== {log}: ' + ', '.join(f'{final[const[i]]}{"" if const[i] in levels else "?"} {const[i][1]}' for i in out))

    path = os.path.join(repo, 'questhelper', 'data', 'order.lua')
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('--[[\n* QuestHelper bundled data - GENERATED FILE, do not edit by hand.\n'
                '* Regenerate with: python3 tools/gen_order.py <LandSandBoat server checkout>\n*\n'
                '* The order quests are normally done in, from the level, fame and earlier quests they need.\n'
                '* Derived from LandSandBoat (https://github.com/LandSandBoat/server), GNU GPL v3.\n*\n'
                '* [quest log id] = { quest ids, first to last }\n--]]\n\n-- luacheck: ignore\nreturn {\n')
        for log, out in order.items():
            f.write(f'    [{log}] = {{ ' + ', '.join(map(str, out)) + ' },\n')
        f.write('};\n')
    print(f'{sum(map(len, order.values()))} quests: {scripted} read from scripts, '
          f'{len(overrides)} lines from quest_order.tsv, {guessed} placed by their neighbours')


if __name__ == '__main__':
    main()
