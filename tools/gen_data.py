#!/usr/bin/env python3
"""
Generate QuestHelper's bundled quest and mission data from a LandSandBoat
server checkout (https://github.com/LandSandBoat/server, GPLv3).

Usage:
    python3 tools/gen_data.py /path/to/LandSandBoat/server

What it reads:
    scripts/globals/quests.lua    -> quest log areas and quest IDs (authoritative IDs)
    scripts/globals/missions.lua  -> mission logs and mission IDs (authoritative IDs)
    scripts/quests/**/*.lua       -> real display names and NPC locations (header comments)
    scripts/missions/**/*.lua     -> real display names, mission numbers, NPC locations

Quests/missions without a script file get a name derived from the ID constant
(e.g. A_SENTRYS_PERIL -> "A Sentrys Peril"). Those are flagged with approx=true so
they can be corrected by hand in questhelper/data/overrides.lua later.

Writes questhelper/data/quests.lua and questhelper/data/missions.lua.
"""
import os
import re
import sys

QUEST_AREAS = [  # order == quest log id used by the server and the 0x056 packet ports
    'sandoria', 'bastok', 'windurst', 'jeuno', 'otherAreas', 'outlands',
    'ahtUrhgan', 'crystalWar', 'abyssea', 'adoulin', 'coalition',
]
QUEST_LOG_CONST = {
    'SANDORIA': 0, 'BASTOK': 1, 'WINDURST': 2, 'JEUNO': 3, 'OTHER_AREAS': 4, 'OUTLANDS': 5,
    'AHT_URHGAN': 6, 'CRYSTAL_WAR': 7, 'ABYSSEA': 8, 'ADOULIN': 9, 'COALITION': 10,
}
MISSION_LOG_CONST = {
    'SANDORIA': 0, 'BASTOK': 1, 'WINDURST': 2, 'ZILART': 3, 'TOAU': 4, 'WOTG': 5, 'COP': 6,
    'ASSAULT': 7, 'CAMPAIGN': 8, 'ACP': 9, 'AMK': 10, 'ASA': 11, 'SOA': 12, 'ROV': 13, 'TVR': 14,
}
MISSION_AREA_TO_LOG = {
    'sandoria': 0, 'bastok': 1, 'windurst': 2, 'zilart': 3, 'toau': 4, 'wotg': 5, 'cop': 6,
    'assault': 7, 'campaign': 8, 'acp': 9, 'amk': 10, 'asa': 11, 'soa': 12, 'rov': 13, 'tvr': 14,
}
# Expansion keys, oldest first. Must match questhelper/lib/logs.lua (logs.expansions).
EXPANSIONS = ['base', 'rotz', 'cop', 'toau', 'wotg', 'acp', 'amk', 'asa', 'abyssea', 'soa', 'rov', 'tvr']
EXP_ORDER = {k: i for i, k in enumerate(EXPANSIONS)}

QUEST_LOG_EXP = {0: 'base', 1: 'base', 2: 'base', 3: 'base', 4: 'base', 5: 'base',
                 6: 'toau', 7: 'wotg', 8: 'abyssea', 9: 'soa', 10: 'soa'}
MISSION_LOG_EXP = {0: 'base', 1: 'base', 2: 'base', 3: 'rotz', 4: 'toau', 5: 'wotg', 6: 'cop',
                   7: 'toau', 8: 'wotg', 9: 'acp', 10: 'amk', 11: 'asa', 12: 'soa', 13: 'rov', 14: 'tvr'}


def _zones(*parts):
    out = set()
    for p in parts:
        if isinstance(p, tuple):
            out.update(range(p[0], p[1] + 1))
        else:
            out.add(p)
    return out


# Zone id -> expansion that added the zone. Used to tag quests in the mixed city/area logs:
# a quest whose NPCs stand in an expansion's zones belongs to that expansion.
# Hand-made from zone names; a few late zones (43, 44, 182, 183, 222, 229) are best guesses.
ZONE_EXP = {}
for exp, zones in [
    ('rotz',    _zones(113, (121, 125), 128, 130, 153, 154, 159, 160, 163, 168, 170, (177, 181), (201, 211), 212, 213, 226, 250, 251, 252)),
    ('cop',     _zones((1, 14), (16, 42))),
    ('toau',    _zones((46, 79))),
    ('wotg',    _zones((80, 99), 136, 137, 138, 155, 156, 164, 171, 175)),
    ('abyssea', _zones(15, 45, 132, (215, 218), (253, 255))),
    ('soa',     _zones(129, 133, 182, 183, 189, (256, 287))),
    ('rov',     _zones(43, 44, 222, 229, (288, 293))),
    ('tvr',     _zones((294, 299))),
]:
    for z in zones:
        ZONE_EXP[z] = exp


# Outlands quest id ranges, from section comments in LandSandBoat's quests.lua.
OUTLANDS_RANGES = [((1, 15), 'rotz'), ((100, 105), 'abyssea'), ((128, 149), 'rotz'), ((192, 201), 'rotz')]


def quest_expansion(log, npcs, qid=None):
    exp = QUEST_LOG_EXP.get(log, 'base')
    if log == 5 and qid is not None:
        for (lo, hi), e in OUTLANDS_RANGES:
            if lo <= qid <= hi:
                exp = e
    for _, zone in npcs:
        z = ZONE_EXP.get(zone)
        if z is not None and EXP_ORDER[z] > EXP_ORDER[exp]:
            exp = z
    return exp


SMALL_WORDS = {'a', 'an', 'the', 'of', 'to', 'in', 'on', 'and', 'or', 'for', 'at', 'by',
               'from', 'with', 'into', 'as', 'but', 'nor', 'upon'}
ROMAN = re.compile(r'^(i|ii|iii|iv|v|vi|vii|viii|ix|x)$', re.I)


def const_to_name(const):
    words = const.lower().split('_')
    out = []
    for i, w in enumerate(words):
        if not w:
            continue
        if ROMAN.match(w):
            out.append(w.upper())
        elif i > 0 and w in SMALL_WORDS:
            out.append(w)
        else:
            out.append(w[:1].upper() + w[1:])
    return ' '.join(out)


def parse_id_blocks(text, start_marker, key_re):
    """Parse `[<area key>] = { CONST = number, ... }` blocks after start_marker."""
    idx = text.index(start_marker)
    body = text[idx:]
    blocks = {}
    current = None
    for line in body.splitlines()[1:]:
        m = key_re.match(line)
        if m:
            current = m.group(1)
            blocks[current] = []
            continue
        if line.startswith('}'):
            break
        if current is None:
            continue
        stripped = line.strip()
        if stripped.startswith('--'):
            continue
        m = re.match(r'([A-Z0-9_]+)\s*=\s*(\d+)\s*,', stripped)
        if m:
            blocks[current].append((m.group(1), int(m.group(2))))
    return blocks


POS_RE = re.compile(r'^--\s*(?:NPC:\s*)?(.+?)\s*:?\s*:\s*!pos\s+([-\d.,\s]+?)\s+(\d+)\s*$')
POS_RE2 = re.compile(r'^--\s*(?:NPC:\s*)?(.+?)\s*:?\s*!pos\s+[-\d.]+[,\s]+[-\d.]+[,\s]+[-\d.]+[,\s]+(\d+)')


def clean_npc(raw):
    """Tidy an NPC label from a script comment; return None for internal-only entries."""
    npc = raw.strip().rstrip(':,').strip()
    npc = npc.split(' - ')[0].strip().rstrip(':,').strip()
    npc = npc.replace('_', ' ').strip()
    if not npc or npc.startswith(('!', '(', "'!'", 'NPC')) or re.match(r'^\d+\.', npc):
        return None
    if re.match(r'^qm[\w]*\b', npc, re.I):
        return '???'
    if re.match(r'^ ?\w{3}\b', raw.strip()) and raw.strip().startswith('_'):
        return None  # door/object ids such as _6h4
    return npc


def parse_header(path):
    """Return (name, label, npcs, refs) from a script's leading comment block."""
    with open(path, encoding='utf-8', errors='replace') as f:
        text = f.read()
    lines = text.splitlines()
    header = []
    seen_rule = 0
    for line in lines:
        if not line.startswith('--'):
            break
        if line.startswith('-----'):
            seen_rule += 1
            continue
        header.append(line)
    name = None
    label = None
    npcs = []
    for i, line in enumerate(header):
        content = line[2:].strip()
        if not content:
            continue
        m = POS_RE2.match(line)
        if m:
            npc = clean_npc(m.group(1))
            if npc and (npc, int(m.group(2))) not in npcs:
                npcs.append((npc, int(m.group(2))))
            continue
        if name is None and not content.startswith('!') and 'Log ID' not in content and not content.lower().startswith('note'):
            name = content.replace('_', ' ')
            continue
        if label is None and name is not None and re.search(r'\d+-\d+', content) and 'Log ID' not in content and '!' not in content:
            label = content
    return name, label, npcs, text


def lua_str(s):
    return "'" + s.replace('\\', '\\\\').replace("'", "\\'") + "'"


def write_lua(path, header_comment, rows):
    with open(path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('--[[\n' + header_comment + '\n--]]\n\n')
        f.write('-- luacheck: ignore\n')
        f.write('return {\n')
        for r in rows:
            parts = []
            for k, v in r.items():
                if v is None or v == [] or v is False:
                    continue
                if isinstance(v, bool):
                    parts.append(f'{k}=true')
                elif isinstance(v, int):
                    parts.append(f'{k}={v}')
                elif isinstance(v, str):
                    parts.append(f'{k}={lua_str(v)}')
                elif isinstance(v, list):
                    npc_parts = ', '.join('{ name=%s, zone=%d }' % (lua_str(n), z) for n, z in v)
                    parts.append(f'npcs={{ {npc_parts} }}')
            f.write('    { ' + ', '.join(parts) + ' },\n')
        f.write('};\n')


HEADER = '''* QuestHelper bundled data - GENERATED FILE, do not edit by hand.
* Regenerate with: python3 tools/gen_data.py <LandSandBoat server checkout>
*
* IDs and names are derived from LandSandBoat (https://github.com/LandSandBoat/server),
* which is licensed under the GNU GPL v3, the same license as this addon.
*
* Fields:
*   log    - log id (see questhelper/lib/logs.lua)
*   id     - id within that log (bit index in the 0x056 packet for quests)
*   name   - display name
*   exp    - expansion key (base, rotz, cop, toau, wotg, acp, amk, asa, abyssea, soa, rov, tvr);
*            for city/area quests it is inferred from the zones of the quest's NPCs
*   approx - true when the name was derived from an ID constant and may lack punctuation
*   label  - mission number label, e.g. "Promathia 3-2" (missions only)
*   npcs   - known NPCs { name, zone } (zone is a zone id; names resolved in game)'''


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(1)
    root = sys.argv[1]
    repo = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
    out_dir = os.path.join(repo, 'questhelper', 'data')

    # ---- quests ----
    qtext = open(os.path.join(root, 'scripts/globals/quests.lua'), encoding='utf-8').read()
    qblocks = parse_id_blocks(qtext, 'xi.quest.id =', re.compile(r'^\s{4}\[xi\.quest\.area\[xi\.questLog\.([A-Z_]+)\]\]\s*='))
    quests = {}
    for log_const, entries in qblocks.items():
        log = QUEST_LOG_CONST[log_const]
        for const, qid in entries:
            quests[(log, const)] = {'log': log, 'id': qid, 'const': const, 'name': None, 'npcs': []}

    for dirpath, _, files in os.walk(os.path.join(root, 'scripts/quests')):
        for fn in sorted(files):
            if not fn.endswith('.lua') or fn == 'helpers.lua':
                continue
            name, _, npcs, text = parse_header(os.path.join(dirpath, fn))
            m = re.search(r'xi\.questLog\.([A-Z_]+)\s*,\s*xi\.quest\.id\.\w+\.([A-Z0-9_]+)', text)
            key = None
            if m:
                key = (QUEST_LOG_CONST.get(m.group(1)), m.group(2))
            else:
                m = re.search(r'Log ID:\s*([A-Z_]+),\s*Quest ID:\s*([A-Z0-9_]+)', text)
                if m:
                    key = (QUEST_LOG_CONST.get(m.group(1)), m.group(2))
            if key in quests and name:
                q = quests[key]
                if q['name'] is None:
                    q['name'] = name
                    q['npcs'] = npcs

    qrows = []
    for q in sorted(quests.values(), key=lambda q: (q['log'], q['id'])):
        approx = q['name'] is None
        qrows.append({'log': q['log'], 'id': q['id'],
                      'name': q['name'] or const_to_name(q['const']),
                      'exp': quest_expansion(q['log'], q['npcs'], q['id']),
                      'approx': approx, 'npcs': q['npcs']})
    write_lua(os.path.join(out_dir, 'quests.lua'), HEADER, qrows)

    # ---- missions ----
    mtext = open(os.path.join(root, 'scripts/globals/missions.lua'), encoding='utf-8').read()
    mblocks = parse_id_blocks(mtext, 'xi.mission.id =', re.compile(r'^\s{4}\[xi\.mission\.area\[xi\.mission\.log_id\.([A-Z_]+)\]\]\s*='))
    missions = {}
    for log_const, entries in mblocks.items():
        log = MISSION_LOG_CONST[log_const]
        for const, mid in entries:
            if const == 'NONE':
                continue
            missions[(log, const)] = {'log': log, 'id': mid, 'const': const, 'name': None, 'label': None, 'npcs': []}

    for dirpath, _, files in os.walk(os.path.join(root, 'scripts/missions')):
        for fn in sorted(files):
            if not fn.endswith('.lua') or fn == 'helpers.lua':
                continue
            name, label, npcs, text = parse_header(os.path.join(dirpath, fn))
            m = re.search(r'xi\.mission\.log_id\.([A-Z_]+)\s*,\s*xi\.mission\.id\.\w+\.([A-Z0-9_]+)', text)
            if not m:
                continue
            key = (MISSION_LOG_CONST.get(m.group(1)), m.group(2))
            if key in missions and name:
                ms = missions[key]
                if ms['name'] is None:
                    ms['name'] = name
                    ms['label'] = label
                    ms['npcs'] = npcs

    mrows = []
    for ms in sorted(missions.values(), key=lambda m: (m['log'], m['id'])):
        mrows.append({'log': ms['log'], 'id': ms['id'],
                      'name': ms['name'] or const_to_name(ms['const']),
                      'exp': MISSION_LOG_EXP.get(ms['log'], 'base'),
                      'approx': ms['name'] is None, 'label': ms['label'], 'npcs': ms['npcs']})
    write_lua(os.path.join(out_dir, 'missions.lua'), HEADER, mrows)

    qa = sum(1 for r in qrows if r['approx'])
    ma = sum(1 for r in mrows if r['approx'])
    print(f'quests:   {len(qrows)} ({len(qrows) - qa} named from scripts, {qa} approximate)')
    print(f'missions: {len(mrows)} ({len(mrows) - ma} named from scripts, {ma} approximate)')


if __name__ == '__main__':
    main()
