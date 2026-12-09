#!/usr/bin/env python3
"""Regenerate or check the desktop installer notices using locked dependencies."""

import argparse
from collections import defaultdict
import json
import os
from pathlib import Path
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[2]
DESKTOP = ROOT / 'desktop'
WEB = ROOT / 'web'
PACKAGING = DESKTOP / 'packaging'
DEPENDENCIES = WEB / 'node_modules'
UPSTREAM = PACKAGING / 'license-sources'
SOURCES = json.loads((UPSTREAM / 'sources.json').read_text())
OUTPUT = PACKAGING / 'THIRD_PARTY_NOTICES.txt'


def read(path):
    return path.read_text(encoding='utf-8-sig').strip('\n')


def collect_rust(notices):
    raw = subprocess.check_output(
        ['cargo', 'about', 'generate', '--frozen', '--fail', '--all-features', '--format', 'json'], cwd=DESKTOP)
    graph = json.loads(raw)
    mpl = set()
    for licence in graph['licenses']:
        kind = licence['id']
        for use in licence['used_by']:
            crate = use['crate']
            key = f"{crate['name']} {crate['version']}"
            notices.add(f'{key} (Rust)', kind, licence['text'])
            if kind == 'MPL-2.0':
                name, version = crate['name'], crate['version']
                if not (crate.get('source') or '').startswith('registry+'):
                    raise ValueError(f'Check the source offer for {key}')
                mpl.add((key, f'https://static.crates.io/crates/{name}/{name}-{version}.crate'))
    for item in graph['crates']:
        crate = item['package']
        crate_dir = Path(crate['manifest_path']).parent
        for extra in sorted(crate_dir.glob('NOTICE*')):
            if extra.is_file():
                notices.add(f"{crate['name']} {crate['version']} (Rust)", extra.name, read(extra))
        if crate['name'] == 'unrar_sys':
            original = crate_dir / 'vendor/unrar/license.txt'
            copy = PACKAGING / 'UnRAR-license.txt'
            if original.read_bytes() != copy.read_bytes():
                raise ValueError('The shipped UnRAR terms do not match the locked native library')
            notices.add(f"UnRAR (native decoder in unrar_sys {crate['version']})", 'LicenseRef-UnRAR', read(copy))
    return mpl


def package(name, version):
    root = DEPENDENCIES / name
    installed = json.loads((root / 'package.json').read_text())['version']
    if installed != version:
        raise ValueError(f'Review embedded notices for {name} {installed} (expected {version})')
    return root


def audit_web(notices):
    replacements = {('@readium/helpers', '1.3.0'), ('@readium/navigator-html-injectables', '2.11.0')}
    allow = {'Apache-2.0', 'BSD-3-Clause', 'MIT'}
    with tempfile.TemporaryDirectory(prefix='monterrey-notices-') as scratch:
        for mode in ('production', 'macos'):
            path = Path(scratch) / mode
            subprocess.run(['node', 'node_modules/vite/bin/vite.js', 'build', '--mode', mode, '--outDir', str(path), '--emptyOutDir'],
                           env={**os.environ, 'MONTERREY_LICENSE_AUDIT': '1'}, cwd=WEB, check=True, stdout=subprocess.DEVNULL)
            rows = json.loads((path / '.vite/third-party.json').read_text())
            if not rows:
                raise ValueError(f'The {mode} build did not report embedded dependencies')
            for item in rows:
                identity = (item['name'], item['version'])
                key = ' '.join(identity)
                kind = item.get('identifier')
                if kind not in allow:
                    raise ValueError(f'{key}: review new web licence {kind!r}')
                if not item.get('text') and identity in replacements:
                    notices.copy(key, kind, 'readium-toolkit.txt')
                elif not item.get('text'):
                    raise ValueError(f'{key} is missing its licence text')
                else:
                    notices.add(key, kind, item['text'])


def embedded_web(notices):
    audit_web(notices)
    # Readium preserves some third-party modules inside its own dist folder,
    # without the package manifests from which Vite reads licence information.
    bundled = {p.name for p in (DEPENDENCIES / '@readium').glob('*/dist/node_modules/.pnpm/*') if p.is_dir()}
    preserved = {
        '@readium_css@2.0.5': ('Readium CSS 2.0.5', 'BSD-3-Clause', 'readium-css.txt'),
        'path-browserify@1.0.1': ('path-browserify 1.0.1', 'MIT', 'path-browserify.txt'),
        'css-selector-generator@3.9.4': ('css-selector-generator 3.9.4', 'MIT', 'css-selector-generator.txt'),
    }
    if bundled != preserved.keys():
        raise ValueError(f'Review changed Readium dist dependencies: {sorted(bundled)}')
    for title, licence, source in preserved.values():
        notices.copy(title, licence, source)

    injectables = package('@readium/navigator-html-injectables', '2.11.0') / 'src/vendor'
    helpers = package('@readium/helpers', '1.3.0') / 'src/vendor'
    if {p.name for p in injectables.iterdir()} != {'approx-string-match', 'hypothesis'} or \
       {p.name for p in helpers.iterdir()} != {'text-fragments-polyfill'}:
        raise ValueError('Review changed Readium vendored sources')
    notices.add('approx-string-match (in Readium injectables)', 'MIT', read(injectables / 'approx-string-match/LICENSE'))
    notices.copy('Hypothesis anchoring (in Readium injectables)', 'BSD-2-Clause', 'hypothesis-client.txt')
    notices.add('Text Fragments polyfill (Copyright 2020 Google LLC, in Readium helpers)', 'Apache-2.0',
                read(helpers / 'text-fragments-polyfill/LICENSE'))
    notices.copy('sML 1.0.36 (in Readium helpers)', 'MIT', 'sml.txt')

    pdfjs = package('pdfjs-dist', '6.5.438')
    # The display module is in Vite's inventory. The worker and the assets it
    # opens directly are not. Include the same assets as the Vite copy step.
    for directory in ('cmaps', 'iccs', 'standard_fonts', 'wasm'):
        files = sorted((pdfjs / directory).glob('LICENSE*'))
        if not files:
            raise ValueError(f'PDF.js {directory} did not carry asset licences')
        for path in files:
            if 'quickjs' not in path.name.lower():
                notices.add(f'PDF.js {directory}/{path.name}', 'Asset licence', read(path))
    if 'core-js/blob/v3.51.0/LICENSE' not in read(pdfjs / 'legacy/build/pdf.mjs'):
        raise ValueError('Review the PDF.js legacy polyfill licence')
    notices.copy('core-js 3.51.0 (in legacy PDF.js on macOS)', 'MIT', 'core-js.txt')

    # Vite's main chunk report does not walk the separate AVIF worker bundle.
    avif = package('@jsquash/avif', '2.1.1')
    notices.add('@jsquash/avif 2.1.1 (decoder worker)', 'Apache-2.0', read(avif / 'LICENSE'))
    for name, title in {
        'libavif.txt': 'libavif 1.0.1',
        'libaom-LICENSE.txt': 'libaom 3.7.0 licence',
        'libaom-PATENTS.txt': 'libaom 3.7.0 patent licence',
    }.items():
        notices.add(title, 'AVIF decoder', read(WEB / 'public/assets/licenses/avif' / name))
    fonts = WEB / 'public/fonts'
    for font in fonts.glob('*.ttf'):
        if not (fonts / f"{font.stem.removesuffix('-Italic')}-OFL.txt").is_file():
            raise ValueError(f'{font.name} does not have a matching font licence')
    for path in sorted(fonts.glob('*-OFL.txt')):
        notices.add(path.name.removesuffix('-OFL.txt'), 'OFL-1.1', read(path))


class Notices:
    def __init__(self):
        self.entries = defaultdict(set)

    def add(self, title, kind, text):
        if not text.strip():
            raise ValueError(f'{title} has no licence text')
        # Registry metadata and npm tarballs can preserve different line endings.
        body = text.replace('\r\n', '\n').replace('\r', '\n').strip('\n')
        self.entries[body].add(f'{title} — {kind}')

    def copy(self, title, kind, name):
        self.add(f'{title}\n  Source: {SOURCES[name]}', kind, read(UPSTREAM / name))

    def render(self, mpl):
        header = ['MONTERREY DESKTOP — THIRD-PARTY NOTICES',
                  'Generated by desktop/tools/third-party-notices.py from locked dependencies.',
                  'Monterrey’s own code is MIT-licensed. The components below retain their own terms.',
                  'The RAR unpacking code is distributed under the UnRAR licence reproduced below.',
                  'System libraries such as WebKitGTK and WebView2 are supplied by the platform.',
                  '', 'SOURCE AVAILABILITY — MPL-2.0',
                  'The source for the MPL-licensed portions is available under the MPL at these URLs.']
        header.extend(f'{name}: {url}' for name, url in sorted(mpl))
        chunks = ['\n'.join(header)]
        for text, names in sorted(self.entries.items(), key=lambda item: sorted(item[1])):
            chunks.append('-' * 72 + '\n' + '\n'.join(sorted(names)) + '\n\n' + text)
        return '\n\n'.join(chunks) + '\n'


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--check', action='store_true', help='fail if the packaged file is stale')
    args = parser.parse_args()
    notices = Notices()
    mpl = collect_rust(notices)
    embedded_web(notices)
    expected = notices.render(mpl).encode('utf-8')
    if args.check:
        if not OUTPUT.is_file() or OUTPUT.read_bytes() != expected:
            raise SystemExit('Third-party notices are stale. Run desktop/tools/third-party-notices.py and review the diff.')
        print('Third-party notices are current.')
    else:
        OUTPUT.write_bytes(expected)
        print(f'Wrote {OUTPUT.relative_to(ROOT)}.')


if __name__ == '__main__':
    main()
