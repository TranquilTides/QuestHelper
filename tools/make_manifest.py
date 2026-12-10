#!/usr/bin/env python3
"""
Writes questhelper/manifest.txt, which the in-game updater reads from GitHub:

    version 1.1.0
    file questhelper.lua 12153
    file lib/ui.lua 71842
    ...

Run it after changing any file under questhelper/ (tests/test_offline.lua checks that it is
up to date):

    python3 tools/make_manifest.py
"""
import os
import re

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), '..', 'questhelper')
SKIP = {'manifest.txt'}


def main():
    with open(os.path.join(ROOT, 'questhelper.lua'), encoding='utf-8') as f:
        version = re.search(r"addon\.version\s*=\s*'([^']+)'", f.read()).group(1)
    files = []
    for dirpath, _, names in os.walk(ROOT):
        for n in names:
            full = os.path.join(dirpath, n)
            rel = os.path.relpath(full, ROOT).replace(os.sep, '/')
            if rel in SKIP or n.startswith('.'):
                continue
            files.append((rel, os.path.getsize(full)))
    # questhelper.lua last: it is the file Ashita loads, so it is replaced after everything else.
    files.sort(key=lambda x: (x[0] == 'questhelper.lua', x[0]))
    with open(os.path.join(ROOT, 'manifest.txt'), 'w', encoding='utf-8', newline='\n') as f:
        f.write('version %s\n' % version)
        for rel, size in files:
            f.write('file %s %d\n' % (rel, size))
    print('manifest: version %s, %d files' % (version, len(files)))


if __name__ == '__main__':
    main()
