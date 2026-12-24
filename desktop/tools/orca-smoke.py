"""Drive the installed app with keys and require Orca's generated utterances."""

import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import time

APP = Path('/test/app.log')
SPEECH = Path('/test/orca.log')


def read_since(file, offset=0):
    if not file.exists():
        return ''
    with file.open('rb') as stream:
        stream.seek(offset)
        return stream.read().decode(errors='replace')


def state():
    for line in reversed(read_since(APP).splitlines()):
        if line.startswith('[page] A11Y_STATE '):
            return json.loads(line.removeprefix('[page] A11Y_STATE '))
    return {}


def utterances(offset=0):
    # Orca can log one utterance across several lines, for example a text
    # area with more than one line. Preserve the full speech message.
    output = read_since(SPEECH, offset)
    return '\n'.join(re.findall(r"SPEECH OUTPUT: '(.*?)'[ \t]*(?:\{[^\n]*\})?[ \t]*$", output, re.M | re.S))


def wait(check, failure, seconds=10):
    stop = time.monotonic() + seconds
    while time.monotonic() < stop:
        value = check()
        if value:
            return value
        time.sleep(.09)
    raise AssertionError(f'{failure}. Current state: {state()}\nRecent speech:\n{utterances()[-2800:]}')


def spoken(pattern, offset):
    match = wait(lambda: re.search(pattern, utterances(offset), re.I | re.M), f'Orca did not announce {pattern!r}')
    print(f'ORCA_SPOKE {match.group()}', flush=True)


def at(**expected):
    def matches():
        current = state()
        return current if all(current.get(key) == value for key, value in expected.items()) else None

    return wait(matches, f'expected {expected}')


def key(*names):
    subprocess.run(['xdotool', 'key', '--clearmodifiers', '--delay', '135', *names], check=True)


def type_text(message):
    subprocess.run(['xdotool', 'type', '--clearmodifiers', '--delay', '42', message], check=True)


def tab_to(test, label, cap=90):
    for _ in range(cap + 1):
        if test(state()):
            return
        key('Tab')
        time.sleep(.17)
    raise AssertionError(f'Tab did not reach {label!r}: {state()}')


def focus(label):
    tab_to(lambda s: s.get('focus') == label, label)


def speech_mark():
    return SPEECH.stat().st_size


def open_file(path):
    subprocess.run(['/usr/bin/monterrey', str(path)], check=True, timeout=9, stdout=subprocess.DEVNULL)


def resize(width):
    window = subprocess.check_output(['xdotool', 'search', '--onlyvisible', '--name', '^Monterrey$'], text=True).split()[0]
    subprocess.run(['xdotool', 'windowsize', '--sync', window, str(width), '794'], check=True, timeout=5)


def check_epub():
    wait(lambda: state().get('chapter') == 'Chapter 1', 'EPUB did not render')
    key('alt+Home')
    at(heading='Library', path='/')
    offset = speech_mark()
    focus('Details for An EPUB 3 Fixture')
    spoken(r'Details for An EPUB 3 Fixture', offset)
    key('Return')
    at(heading='An EPUB 3 Fixture', focus='An EPUB 3 Fixture', tag='H1')
    wait(lambda: state().get('path', '').startswith('/books/'), 'book details did not open')
    offset = speech_mark()
    tab_to(lambda s: s.get('tag') == 'A' and (s.get('focus') or '').startswith(('Continue', 'Start reading')), 'Read link')
    spoken(r'(Continue|Start reading).*An EPUB 3 Fixture', offset)
    key('Return')
    wait(lambda: state().get('ready') and state().get('chapter') == 'Chapter 1', 'reader did not reopen')

    focus('Contents')
    offset = speech_mark()
    key('Return')
    at(dialogue='Contents', inside=True)
    spoken(r'Contents dialog', offset)
    focus('Chapter 2')
    key('Return')
    at(chapter='Chapter 2')
    # Reverse Tab from the first modal control must not focus the background.
    # Orca uses unmodified letters for structural navigation in browse mode.
    focus('Contents')
    key('Return')
    at(dialogue='Contents', focus='Close dialog')
    key('shift+Tab')
    at(dialogue='Contents', inside=True)
    key('Escape')
    at(focus='Contents')

    offset = speech_mark()
    key('ctrl+f')
    at(dialogue='Search in book', focus='Search in book', tag='INPUT')
    spoken(r'Search in book (dialog|entry|text)', offset)
    key('Escape')
    at(focus='Contents')

    focus('Reading settings')
    key('Return')
    at(sidebar=True)
    original_size = state()['textSize']
    assert original_size > 0, 'Reflowable EPUB did not expose a text size'
    offset = speech_mark()
    focus('Larger text')
    spoken(r'Larger text.*push button', offset)
    key('Return')
    wait(lambda: state()['textSize'] > original_size, 'Keyboard did not increase text size')
    focus('Smaller text')
    key('Return')
    at(textSize=original_size)
    tab_to(lambda s: s.get('group') == 'Page colour', 'Page colour choice')
    key('Home')
    at(focus='Follow app', theme='Follow app')
    for theme, background in (
        ('Paper', 'rgb(245, 238, 225)'), ('Sepia', 'rgb(230, 210, 174)'),
        ('Dusk', 'rgb(74, 58, 48)'), ('Night', 'rgb(17, 12, 9)'),
    ):
        offset = speech_mark()
        key('Right')
        at(focus=theme, theme=theme, outline=True, ring=True, background=background)
        spoken(rf'{theme}\.?(?:\n| )selected radio button', offset)
    # Escape works when a slider or select has focus, not just on buttons.
    tab_to(lambda s: s.get('tag') == 'INPUT' and (s.get('focus') or '').startswith('Warmth'), 'Warmth slider')
    key('Right')
    at(warmth=.05, background='rgb(19, 14, 10)')
    key('Home')
    at(warmth=0, background='rgb(17, 12, 9)')
    key('ctrl+slash')
    at(dialogue='Keyboard shortcuts', sidebar=True)
    key('Escape')
    wait(lambda: state().get('sidebar') and not state().get('dialogue'), 'closing Help also closed Reading settings')
    key('Escape')
    at(sidebar=False, focus='Reading settings')

    offset = speech_mark()
    focus('Select passage')
    key('Return')
    at(dialogue='Select passage', focus='Book passage', tag='TEXTAREA')
    spoken(r'(Select passage dialog|Book passage)', offset)
    offset = speech_mark()
    focus('Paragraph')
    spoken(r'Paragraph.*combo box', offset)
    key('Down')
    selected = wait(lambda: state().get('textSelection', '').strip(), 'the keyboard paragraph picker did not select a passage')
    assert selected == 'Chapter 2', selected
    focus('Note')
    offset = speech_mark()
    key('Return')
    at(noteEditor=True, focus='Note', tag='TEXTAREA', quote=selected)
    spoken(r'Note.*(entry|text)|New note', offset)
    # Orca 43 to 46 take letters for their own commands in every WebKitGTK field, until their reader turns that off.
    version = subprocess.run(['dpkg-query', '-W', '-f', '${Version}', 'orca'], capture_output=True, text=True).stdout
    letters = 43 <= int((re.findall(r'\d+', version) or ['0'])[0]) <= 46
    if letters:
        offset = speech_mark()
        key('Insert+z')
        spoken(r'Structural navigation keys off', offset)
    type_text('Orca note fixture')
    focus('Save note')
    key('Return')
    at(noteEditor=False, noteSaved=True, focus='Note on this page')
    if letters:
        key('Insert+z')
    focus('Hide book sidebar')
    key('Return')
    at(focus='Sidebar')
    resize(850)
    focus('Reading settings')
    offset = speech_mark()
    key('Return')
    at(dialogue='Reading settings', sidebar=False, inside=True)
    spoken(r'Reading settings dialog', offset)
    key('Escape')
    at(focus='Reading settings')
    resize(1200)
    print('ORCA_EPUB_OK detail, dialog focus, four focus rings and keyboard annotation', flush=True)


def check_pdf():
    bad = Path('/test/Retry fixture.pdf')
    bad.write_bytes(b'%PDF-1.4\n' + b'Invalid PDF test data\n' * 40)
    offset = speech_mark()
    open_file(bad)
    wait(lambda: state().get('alert') and 'PDF' in state()['alert'], 'the damaged PDF did not surface an error')
    spoken(r'(invalid|damaged|could not|couldn.t|unreadable).*PDF|PDF.*(error|could not|invalid|unreadable|damaged)', offset)
    focus('Review and retry Retry fixture.pdf')
    key('Return')
    wait(lambda: state().get('path', '').startswith('/books/'), 'the failure did not open its recovery screen')
    offset = speech_mark()
    focus('Retry PDF')
    spoken(r'Retry PDF.*push button', offset)
    shutil.copyfile('/fixtures/field-guide.pdf', bad)
    key('Return')
    tab_to(lambda s: s.get('tag') == 'A' and (s.get('focus') or '').startswith(('Continue', 'Start reading')), 'read repaired PDF')
    key('Return')
    wait(lambda: state().get('pdf') and state().get('ready'), 'PDF Retry did not recover after replacement')

    # Orca must announce body text, and the same text must copy through the OS clipboard.
    focus('Page text')
    offset = speech_mark()
    key('Return')
    at(dialogue='Page text')
    focus('Text of page 1')
    key('ctrl+a')
    spoken(r'Ada Fixture|document selected', offset)
    key('ctrl+c')
    original_size = state()['transcriptSize']
    offset = speech_mark()
    focus('Smaller text')
    spoken(r'Smaller text.*push button', offset)
    key('Return')
    wait(lambda: state().get('transcriptSize', 0) > 0 and state()['transcriptSize'] < original_size,
         'Keyboard did not decrease Page text size')
    at(dialogue='Page text', focus='Smaller text', page=1)
    key('Escape')
    at(focus='Page text')
    key('ctrl+f')
    at(dialogue='Search in book', focus='Search in book', tag='INPUT')
    key('ctrl+v')
    wait(lambda: 'Ada Fixture' in state().get('searchInput', ''), 'PDF copy did not reach the native clipboard')
    key('Escape')

    focus('Reading settings')
    key('Return')
    at(sidebar=True)
    offset = speech_mark()
    focus('Zoom in')
    spoken(r'Zoom in.*push button', offset)
    key('Return')
    at(zoom=1.25)
    key('Escape')
    at(sidebar=False, focus='Reading settings')
    focus('PDF pages')
    key('Down')
    wait(lambda: state().get('scroll', 0) > 0, 'Down arrow did not pan zoomed PDF')
    focus('Go to page')
    offset = speech_mark()
    key('End')
    at(notice='You reached the last page.')
    focus('Later')
    spoken(r'You reached the last page', offset)
    key('Return')
    at(notice='')
    print('ORCA_PDF_OK spoke and copied page text, announced failure, keyboard retry, zoom, pan and finish notice', flush=True)


def check_comic():
    open_file('/fixtures/solid.cbr')
    wait(lambda: 'Fixture Series #2' in state().get('heading', '') and state().get('ready'), 'solid CBR did not open')
    offset = speech_mark()
    focus('Next page')
    spoken(r'Next page.*push button', offset)
    key('Return')
    at(page=2)
    focus('Go to page')
    key('Home')
    at(page=1)
    print('ORCA_COMIC_OK spoken page controls and keyboard navigation', flush=True)


def check_settings():
    """Settings, themes and type (B15.4): every control is announced by its name."""
    time.sleep(2)  # when this is the first check, Orca is still finding the window
    offset = speech_mark()
    key('ctrl+comma')
    wait(lambda: state().get('dialogue') == 'Settings' and state().get('inside'), 'Settings did not open')
    spoken(r'Settings dialog', offset)
    heard = 0
    for category in ('Appearance', 'Reading', 'Library & Startup', 'Accessibility', 'Storage & Sync'):
        focus(category)
        offset = speech_mark()
        key('Return')
        # Round the whole panel, back to the categories.
        seen = set()
        for _ in range(60):
            offset = speech_mark()
            before = state()
            key('Tab')
            wait(lambda: state() != before, f'Tab did not move on from {before.get("focus")!r}', 4)
            now = state()
            name = (now.get('focus') or '').strip()
            # Past the last control a modal's Tab rests on the page itself, and then starts again.
            if now['tag'] == 'BODY' or name in ('Close Settings', 'Search settings', category):
                break
            assert now['inside'], f'Tab left Settings: {now}'
            if (now['tag'], name) in seen:
                continue
            assert name, f'A control in {category} has no name: {now}'
            seen.add((now['tag'], name))
            word = re.escape(re.findall(r'\w+', name)[0])
            wait(lambda: re.search(word, utterances(offset), re.I), f'Orca did not say {name!r} in {category}', 5)
            heard += 1
    print(f'ORCA_SETTINGS_HEARD {heard} controls', flush=True)

    focus('Appearance')
    key('Return')
    focus('App theme')
    key('Down')  # opens the list in WebKitGTK, or takes the next theme
    time.sleep(1.5)
    key('Down')
    time.sleep(1.5)
    key('Return')
    wait(lambda: state().get('appTheme') != 'system', 'the keyboard did not change the app theme')
    # Orca reads nothing in WebKitGTK's own list, so the choice is heard on coming back to the select.
    key('Escape')
    time.sleep(.5)
    chosen = state()
    assert chosen.get('dialogue') == 'Settings' and chosen['appTheme'] != 'system', chosen
    key('Tab')
    offset = speech_mark()
    key('shift+Tab')
    spoken(re.escape(chosen['value']), offset)
    key('Escape')
    wait(lambda: not state().get('dialogue'), 'Escape did not close Settings')
    print('ORCA_SETTINGS_OK every control in Settings, and a theme chosen by keyboard', flush=True)


spoken(r'Screen reader on', 0)
with APP.open('wb') as output:
    app = subprocess.Popen(['/usr/bin/monterrey', '/fixtures/epub3.epub'], stdout=output, stderr=subprocess.STDOUT)
try:
    wait(lambda: state().get('chapter') == 'Chapter 1', 'initial EPUB did not load')
    scope = os.environ.get('MONTERREY_ORCA_SCOPE', 'all')
    if scope in ('all', 'epub'):
        check_epub()
    if scope in ('all', 'pdf'):
        check_pdf()
    if scope in ('all', 'comic'):
        check_comic()
    if scope in ('all', 'settings'):
        check_settings()
finally:
    if app.poll() is None:
        app.terminate()
        app.wait(timeout=8)
print('ORCA_SMOKE_OK', flush=True)
