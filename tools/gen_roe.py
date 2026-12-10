#!/usr/bin/env python3
"""
Generates questhelper/data/roe.lua (Records of Eminence) from a LandSandBoat checkout:

    python3 tools/gen_roe.py <LandSandBoat server checkout>

Reads scripts/globals/roe_records.lua: record id, name (the comment after the id), category
(the section heading above it), goal, flags, rewards and the zones it is limited to.
Item rewards are resolved to item ids with scripts/enum/item.lua so the addon can show the
game's own item names; key items and zones keep a name made from their constant.
LandSandBoat is GPLv3, the same license as this addon.
"""
import os
import re
import sys

SMALL = {'of', 'the', 'a', 'an', 'and', 'to', 'in', 'on', 'at', 'for', 'from'}


def const_to_name(const):
    words = const.lower().split('_')
    out = []
    for i, w in enumerate(words):
        if w == '':
            continue
        if i > 0 and w in SMALL:
            out.append(w)
        elif re.fullmatch(r'[ivx]+', w):
            out.append(w.upper())
        else:
            out.append(w[0].upper() + w[1:])
    return ' '.join(out)


def lua_str(s):
    return "'" + s.replace('\\', '\\\\').replace("'", "\\'") + "'"


def load_item_ids(root):
    ids = {}
    path = os.path.join(root, 'scripts', 'enum', 'item.lua')
    with open(path, encoding='utf-8') as f:
        for m in re.finditer(r'^\s*([A-Z0-9_]+)\s*=\s*(\d+)', f.read(), re.M):
            ids[m.group(1)] = int(m.group(2))
    return ids


RECORD_RE = re.compile(r'^    \[(\d+)\] =\s*\n    \{\s*--\s*(.*?)\s*\n(.*?)^    \},?\s*$', re.M | re.S)
HEADER_RE = re.compile(r'^    -{10,}\s*\n    --\s*(.+?)\s*\n    -{10,}', re.M)


def parse(root):
    path = os.path.join(root, 'scripts', 'globals', 'roe_records.lua')
    with open(path, encoding='utf-8') as f:
        text = f.read()
    items = load_item_ids(root)

    headers = [(m.start(), m.group(1).strip()) for m in HEADER_RE.finditer(text)]

    def category_at(pos):
        cat = 'Other'
        for start, name in headers:
            if start < pos:
                cat = name
            else:
                break
        return cat.replace('->', '/').replace(' - ', ' / ')

    records = []
    for m in RECORD_RE.finditer(text):
        rid, name, body = int(m.group(1)), m.group(2), m.group(3)
        name = re.sub(r'\s*\(.*?gives.*?\)\s*$', '', name).rstrip(' +').strip()
        rec = {'id': rid, 'name': name, 'cat': category_at(m.start())}
        g = re.search(r'\bgoal\s*=\s*(\d+)', body)
        rec['goal'] = int(g.group(1)) if g else 1
        fl = re.search(r'flags\s*=\s*set\s*\{([^}]*)\}', body)
        rec['flags'] = re.findall(r"'(\w+)'", fl.group(1)) if fl else []

        rw = re.search(r'reward\s*=\s*\{(.*)\}', body, re.S)
        reward = {}
        if rw:
            r = rw.group(1)
            for key in ('sparks', 'exp', 'accolades', 'capacity'):
                v = re.search(r'\b' + key + r'\s*=\s*(\d+)', r)
                if v:
                    reward[key] = int(v.group(1))
            reward_items = []
            for im in re.finditer(r'xi\.item\.([A-Z0-9_]+)(?:\s*,\s*(\d+))?', r):
                const, count = im.group(1), int(im.group(2) or 1)
                reward_items.append((items.get(const), const_to_name(const), count))
            if reward_items:
                reward['items'] = reward_items
            kis = re.findall(r'xi\.keyItem\.([A-Z0-9_]+)', r)
            if kis:
                reward['keyitems'] = [const_to_name(k) for k in kis]
        rec['reward'] = reward

        zm = re.search(r'zone\s*=\s*set\s*\{([^}]*)\}', body)
        rec['zones'] = [const_to_name(z) for z in re.findall(r'xi\.zone\.([A-Z0-9_]+)', zm.group(1))] if zm else []
        records.append(rec)
    return records


def write(records, out_path):
    with open(out_path, 'w', encoding='utf-8', newline='\n') as f:
        f.write('''--[[
* QuestHelper bundled data - GENERATED FILE, do not edit by hand.
* Regenerate with: python3 tools/gen_roe.py <LandSandBoat server checkout>
*
* Records of Eminence, derived from LandSandBoat (https://github.com/LandSandBoat/server)
* scripts/globals/roe_records.lua, GNU GPL v3 like this addon.
*
* Fields:
*   id     - record id (as sent in packets 0x111 / 0x112)
*   name   - record name (from the server script's comments)
*   cat    - category heading in the server script
*   goal   - progress needed to complete
*   flags  - repeat, retro, daily, weekly, monthly, timed, unity, hidden
*   reward - { sparks, exp, accolades, capacity, items = { { id, name, count } }, keyitems = { name } }
*   zones  - zones the record is limited to (names made from constants)
--]]

-- luacheck: ignore
return {
''')
        for r in records:
            parts = ['id=%d' % r['id'], 'name=' + lua_str(r['name']), 'cat=' + lua_str(r['cat']), 'goal=%d' % r['goal']]
            if r['flags']:
                parts.append('flags={ ' + ', '.join(lua_str(x) for x in r['flags']) + ' }')
            rw = r['reward']
            rparts = []
            for key in ('sparks', 'exp', 'accolades', 'capacity'):
                if key in rw:
                    rparts.append('%s=%d' % (key, rw[key]))
            if 'items' in rw:
                rparts.append('items={ ' + ', '.join('{ id=%s, name=%s, count=%d }' % (
                    'nil' if i[0] is None else i[0], lua_str(i[1]), i[2]) for i in rw['items']) + ' }')
            if 'keyitems' in rw:
                rparts.append('keyitems={ ' + ', '.join(lua_str(k) for k in rw['keyitems']) + ' }')
            if rparts:
                parts.append('reward={ ' + ', '.join(rparts) + ' }')
            if r['zones']:
                parts.append('zones={ ' + ', '.join(lua_str(z) for z in r['zones']) + ' }')
            f.write('    { ' + ', '.join(parts) + ' },\n')
        f.write('}\n')


def main():
    if len(sys.argv) != 2:
        print(__doc__)
        sys.exit(1)
    records = parse(sys.argv[1])
    out = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'questhelper', 'data', 'roe.lua')
    write(records, out)
    print('wrote %d records to %s' % (len(records), os.path.normpath(out)))


if __name__ == '__main__':
    main()
