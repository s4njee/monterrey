#!/usr/bin/env python3
"""Checks every page of Cafe's OPDS catalog against the published schemas (B13.2).

    python3 -I tools/opds-check.py SCHEMAS ADDRESS USER PASSWORD

Run it on a temporary server with a few books, comics and reading lists. It needs requests,
lxml, jsonschema and referencing. SCHEMAS is the folder verification/opds/schemas in the source
package of h2hdb-opds 0.24.2 (pip download --no-deps --no-binary :all: h2hdb-opds==0.24.2),
which has OPDS 1.2's RELAX NG schema and OPDS 2.0's and Readium's JSON schemas.
"""
import collections
import json
import pathlib
import re
import sys
from urllib.parse import urljoin
import requests
from lxml import etree
from jsonschema import Draft7Validator
from referencing import Registry, Resource
if len(sys.argv) != 5:
    sys.exit(__doc__)
S = pathlib.Path(sys.argv[1])
base, user, pw = sys.argv[2:5]
base = base.rstrip('/')
http = requests.Session(); http.auth = (user, pw); http.trust_env = False  # a server at home, not through a proxy
# The schemas' patterns are JavaScript's.
docs = [json.loads(re.sub(r'\(\?<(?![=!])', '(?P<', p.read_text())) for p in S.rglob('*.schema.json')]
registry = Registry().with_resources([(d['$id'], Resource.from_contents(d)) for d in docs])
feed2 = Draft7Validator(next(d for d in docs if d['$id'].endswith('opds.io/schema/feed.schema.json')), registry=registry)
A = '{http://www.w3.org/2005/Atom}'
rng = etree.RelaxNG(etree.parse(str(S/'opds-1.2/opds.rng')))
problems, pages = collections.Counter(), collections.Counter()
def walk(version, start):
    todo, seen = collections.deque([start]), set()
    while todo and len(seen) < 150:
        url = todo.popleft()
        if url in seen: continue
        seen.add(url); r = http.get(url)
        if r.status_code != 200: problems[f'{version} {r.status_code} {url}'] += 1; continue
        pages[version] += 1
        if version == 'v1':
            doc = etree.fromstring(r.content)
            for l in doc.iter(A+'link'):
                h = l.get('href')
                if 'opds-catalog' in (l.get('type') or '') and '{' not in h: todo.append(urljoin(url, h))
                # A page stream's address is a template (OPDS-PSE), which the schema has no word for.
                if l.get('rel','').endswith('/stream'): l.set('href', h.replace('{','').replace('}',''))
            if not rng.validate(doc):
                for e in rng.error_log: problems[f'v1 {e.message[:200]}'] += 1
        else:
            d = r.json()
            for e in feed2.iter_errors(d):
                problems[f"v2 {'/'.join('*' if isinstance(p,int) else p for p in e.absolute_path)}: {e.message[:160]}"] += 1
            def links(x):
                if isinstance(x, dict):
                    if x.get('type') == 'application/opds+json' and not x.get('templated'): todo.append(urljoin(url, x['href']))
                    for v in x.values(): links(v)
                elif isinstance(x, list):
                    for v in x: links(v)
            links(d)
for v in ('v1','v2'): walk(v, f'{base}/opds/{v}/?marks=1')
print(dict(pages))
for p, n in problems.most_common(25): print(n, p)
sys.exit(bool(problems))
