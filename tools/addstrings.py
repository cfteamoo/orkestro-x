#!/usr/bin/env python3
"""Add or replace UI strings in both tables: addstrings.py key 'English' 'Русский' [key en ru ...]"""
import json, sys, os
here = os.path.join(os.path.dirname(__file__), '..', 'Sources', 'OrkestroCore', 'L10n')
def add(p, pairs):
    lines = open(p).read().split('\n')
    start = [i for i, l in enumerate(lines) if l.strip().startswith('static let')][0]
    end = [i for i, l in enumerate(lines) if l.strip() == ']'][-1]
    entries = lines[start + 1:end]
    for k, v in pairs.items():
        entries = [e for e in entries if not e.strip().startswith(json.dumps(k) + ':')]
        entries.append('        %s: %s,' % (json.dumps(k), json.dumps(v, ensure_ascii=False)))
    entries.sort()
    open(p, 'w').write('\n'.join(lines[:start + 1] + entries + lines[end:]))
a = sys.argv[1:]
assert len(a) % 3 == 0, 'key en ru triples'
en = {a[i]: a[i + 1] for i in range(0, len(a), 3)}
ru = {a[i]: a[i + 2] for i in range(0, len(a), 3)}
add(os.path.join(here, 'Strings+en.swift'), en)
add(os.path.join(here, 'Strings+ru.swift'), ru)
