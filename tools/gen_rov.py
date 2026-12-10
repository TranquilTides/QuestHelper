#!/usr/bin/env python3
"""Builds questhelper/data/rov.lua: the Rhapsodies of Vana'diel mission list in story order.

Input: tools/data/rov_missions.tsv (number, name, BG Wiki page, type, reward, requirement),
typed from BG Wiki's "Rhapsodies of Vana'diel Missions" table, and the RoV mission ids
(log 13) in questhelper/data/missions.lua, which come from LandSandBoat in story order.
Row N of the table is mission id N in that order.

Usage: python3 tools/gen_rov.py
"""
import os, re, sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CHAPTERS = {1: 'Creation and Rebirth', 2: 'Revitalization', 3: 'Reckoning'}

def lua(s):
    return "'" + s.replace('\\', '\\\\').replace("'", "\\'") + "'"

def norm(s):
    return re.sub(r'[^a-z0-9]', '', s.lower())

rows = []
with open(os.path.join(ROOT, 'tools', 'data', 'rov_missions.tsv'), encoding='utf-8') as f:
    for line in f:
        line = line.rstrip('\n')
        if line:
            rows.append(line.split('\t'))

ids, names = [], []
with open(os.path.join(ROOT, 'questhelper', 'data', 'missions.lua'), encoding='utf-8') as f:
    for line in f:
        m = re.search(r"\{ log=13, id=(\d+), name='((?:\\'|[^'])*)'", line)
        if m:
            ids.append(int(m.group(1)))
            names.append(m.group(2).replace("\\'", "'"))

if len(ids) != len(rows):
    sys.exit(f'{len(rows)} table rows but {len(ids)} RoV missions in missions.lua')

same = sum(1 for r, n in zip(rows, names) if norm(r[1]) == norm(n))
print(f'{same} of {len(rows)} names agree with LandSandBoat')

out = [
    '--[[',
    "* QuestHelper bundled data - GENERATED FILE, do not edit by hand.",
    '* Regenerate with: python3 tools/gen_rov.py',
    '*',
    "* Rhapsodies of Vana'diel missions in story order. Mission ids are LandSandBoat's (log 13);",
    "* numbers and names follow BG Wiki's mission table.",
    '*   id, num, chapter, name, wiki (page title), type, reward, needs (requirement before it)',
    '--]]',
    '',
    '-- luacheck: ignore',
    'return {',
    '    chapters = { ' + ', '.join(f'[{k}] = {lua(v)}' for k, v in CHAPTERS.items()) + ' },',
    '    missions = {',
]
for mid, r in zip(ids, rows):
    num, name, wiki, kind, reward, needs = r
    chapter = int(num.split('-')[0])
    parts = [f'id={mid}', f'num={lua(num)}', f'chapter={chapter}', f'name={lua(name)}', f'wiki={lua(wiki.replace("_", " "))}', f'type={lua(kind)}']
    if reward: parts.append(f'reward={lua(reward)}')
    if needs: parts.append(f'needs={lua(needs)}')
    out.append('        { ' + ', '.join(parts) + ' },')
out += ['    },', '};', '']
with open(os.path.join(ROOT, 'questhelper', 'data', 'rov.lua'), 'w', encoding='utf-8', newline='\n') as f:
    f.write('\n'.join(out))
print(f'wrote {len(rows)} missions')
