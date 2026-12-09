"""Click every native Linux menu action and send every menu accelerator."""

import json
import os
from pathlib import Path
import subprocess
import time

import pyatspi

LOG = Path("/test/shell.log")


def command(*args, capture=False):
    result = subprocess.run(args, text=True, capture_output=capture, check=True)
    return result.stdout if capture else None


def wait(check, label):
    for _ in range(100):
        value = check()
        if value:
            return value
        time.sleep(0.09)
    raise AssertionError(f"{label}. Recent reader state:\n{LOG.read_text(errors='replace')[-1600:]}")


def windows(name="^Monterrey$"):
    result = subprocess.run(
        ["xdotool", "search", "--onlyvisible", "--name", name],
        text=True, capture_output=True, check=False,
    )
    return set(result.stdout.split())


def one_window():
    ids = windows()
    assert len(ids) == 1, ids
    return next(iter(ids))


def visible(node):
    return node is not None and node.getState().contains(pyatspi.STATE_SHOWING)


def descendants(node, depth=0):
    if depth < 5:
        for child in node:
            if child is not None:
                yield child
                yield from descendants(child, depth + 1)


def app_menu():
    for app in pyatspi.Registry.getDesktop(0):
        if app is None or "monterrey" not in app.name.casefold():
            continue
        frames = [child for child in app if visible(child)]
        frames.sort(key=lambda item: not item.getState().contains(pyatspi.STATE_ACTIVE))
        for frame in frames:
            for child in descendants(frame):
                if visible(child) and child.getRole() == pyatspi.ROLE_MENU_BAR:
                    return child
    return None


def click(node):
    rect = node.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
    assert rect.width > 0 and rect.height > 0, node.name
    # Aim at the label, then give GTK a real pointer dwell and click cycle.
    command("xdotool", "mousemove", str(rect.x + min(45, rect.width // 2)),
            str(rect.y + rect.height // 2), "sleep", "0.35", "mousedown", "1",
            "sleep", "0.14", "mouseup", "1")


def menu(group, item):
    bar = wait(app_menu, "native menu bar did not appear")
    tab = wait(lambda: next((n for n in bar if visible(n) and n.name == group), None), f"{group} menu missing")
    click(tab)
    row = wait(lambda: next((n for n in descendants(tab) if visible(n) and n.name.strip() == item), None),
               f"no visible {group} > {item} item")
    # AT-SPI reports the row before a GTK popup has finished mapping on X11.
    time.sleep(0.16)
    click(row)
    print(f"SHELL_CLICK {group} > {item}", flush=True)


def key(accelerator):
    command("xdotool", "key", "--clearmodifiers", accelerator)
    print(f"SHELL_KEY {accelerator}", flush=True)


def states(offset):
    with LOG.open() as log:
        log.seek(offset)
        for line in log:
            if line.startswith("[page] VER_SHELL "):
                try:
                    yield json.loads(line.removeprefix("[page] VER_SHELL "))
                except ValueError:
                    pass


def page_after(trigger, path, **expected):
    at = LOG.stat().st_size
    trigger()
    wait(lambda: any(s["path"] == path and s["ready"] and all(s[k] == v for k, v in expected.items()) for s in states(at)),
         f"no page event for {path}, {expected}")


def dialog_after(trigger, name):
    trigger()
    try:
        dialog = wait(lambda: windows(name), f"no dialog matching {name}")
    except AssertionError as error:
        titles = [command('xdotool', 'getwindowname', window, capture=True).strip() for window in sorted(windows('.*'))]
        raise AssertionError(f"{error}\nX11 windows: {titles}") from error
    assert len(dialog) == 1, dialog
    command("xdotool", "windowactivate", "--sync", next(iter(dialog)), "key", "Escape")
    wait(lambda: not windows(name), f"dialog {name} failed to close")


def new_then_close(open_action, close_action, path):
    before = one_window()
    at = LOG.stat().st_size
    open_action()
    new = wait(lambda: (windows() - {before}), "a second window was not opened")
    assert len(new) == 1, new
    wait(lambda: any(s["path"] == path and s["ready"] for s in states(at)), "the new window opened the wrong route")
    new_id = next(iter(new))
    command("xdotool", "windowactivate", "--sync", new_id)
    wait(lambda: command("xdotool", "getwindowfocus", capture=True).strip() == new_id, "the new window didn't get keyboard focus")
    time.sleep(0.15)
    close_action()
    try:
        wait(lambda: windows() == {before}, "the second window did not close")
    except AssertionError as error:
        raise AssertionError(f"Expected {before} after closing {new_id}, found {windows()}: {error}") from error
    command("xdotool", "windowactivate", "--sync", before)


def zoom_after(trigger, expected):
    trigger()

    def zoom():
        path = next(Path(os.environ["XDG_DATA_HOME"]).rglob("windows.json"), None)
        return path and abs(json.loads(path.read_text())["zoom"] - expected) < 0.001

    wait(zoom, f"window zoom did not change to {expected}")


def fullscreen_after(trigger, expected):
    window = one_window()
    trigger()
    wait(lambda: ("_NET_WM_STATE_FULLSCREEN" in command("xprop", "-id", window, "_NET_WM_STATE", capture=True)) == expected,
         f"fullscreen did not change to {expected}")


def launch():
    at = LOG.stat().st_size if LOG.exists() else 0
    with LOG.open("a") as log:
        app = subprocess.Popen(["/usr/bin/monterrey"], stdout=log, stderr=subprocess.STDOUT)
    wait(lambda: app_menu() and any(s["ready"] for s in states(at)), "installed app did not open")
    return app


app = launch()
try:
    dialog_after(lambda: menu("File", "Open…"), "^Open books$")
    dialog_after(lambda: key("ctrl+o"), "^Open books$")
    dialog_after(lambda: menu("File", "Add Folder…"), "^Add a folder to your library$")
    dialog_after(lambda: key("ctrl+shift+o"), "^Add a folder to your library$")

    new_then_close(lambda: menu("File", "New Window"), lambda: menu("File", "Close Window"), "/gutenberg")
    new_then_close(lambda: key("ctrl+n"), lambda: key("ctrl+w"), "/gutenberg")
    page_after(lambda: menu("Go", "Server"), "/server")
    new_then_close(lambda: menu("File", "Open in New Window"), lambda: menu("File", "Close Window"), "/server")
    new_then_close(lambda: key("ctrl+shift+n"), lambda: key("ctrl+w"), "/server")
    page_after(lambda: menu("Go", "Library"), "/")
    page_after(lambda: menu("Go", "Back"), "/server")
    page_after(lambda: menu("Go", "Forward"), "/")
    page_after(lambda: key("alt+Left"), "/server")
    page_after(lambda: key("alt+Right"), "/")
    page_after(lambda: menu("Go", "Server"), "/server")
    page_after(lambda: key("alt+Home"), "/")

    page_after(lambda: menu("Edit", "Find…"), "/", find=True)
    page_after(lambda: menu("Go", "Server"), "/server")
    page_after(lambda: menu("Go", "Library"), "/")
    page_after(lambda: key("ctrl+f"), "/", find=True)

    zoom_after(lambda: menu("View", "Zoom In"), 1.1)
    zoom_after(lambda: menu("View", "Zoom Out"), 1.0)
    zoom_after(lambda: key("ctrl+equal"), 1.1)
    zoom_after(lambda: menu("View", "Actual Size"), 1.0)
    zoom_after(lambda: key("ctrl+minus"), 0.9)
    zoom_after(lambda: key("ctrl+0"), 1.0)
    fullscreen_after(lambda: menu("View", "Full Screen"), True)
    fullscreen_after(lambda: key("F11"), False)

    page_after(lambda: menu("Help", "Keyboard Shortcuts"), "/", help=True)
    page_after(lambda: key("Escape"), "/", help=False)
    page_after(lambda: key("ctrl+slash"), "/", help=True)
    page_after(lambda: key("Escape"), "/", help=False)
    dialog_after(lambda: menu("Help", "About Monterrey"), "^About.*$")
    menu("File", "Quit")
    assert app.wait(timeout=8) == 0
finally:
    if app.poll() is None:
        app.terminate()

app = launch()
try:
    key("ctrl+q")
    assert app.wait(timeout=8) == 0
finally:
    if app.poll() is None:
        app.terminate()
print("INSTALLED_SHELL_OK", flush=True)
