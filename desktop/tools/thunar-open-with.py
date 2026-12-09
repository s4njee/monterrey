"""Select Monterrey from Thunar's real context menu under X11."""

import subprocess
import sys
import time

import pyatspi


def descendants(node, depth=0):
    if depth < 15:
        for child in node:
            if child is not None:
                yield child
                yield from descendants(child, depth + 1)


def visible_nodes():
    for app in pyatspi.Registry.getDesktop(0):
        if app is not None and "thunar" in app.name.lower():
            for node in descendants(app):
                if node.getState().contains(pyatspi.STATE_SHOWING):
                    yield node


def matching(test):
    return next((node for node in visible_nodes() if test(node)), None)


def wait(test, problem):
    for _ in range(70):
        result = test()
        if result is not None:
            return result
        time.sleep(0.1)
    visible = [(node.getRoleName(), node.name) for node in visible_nodes() if node.name]
    raise RuntimeError(f"{problem}. Visible Thunar controls: {visible[-65:]!r}")


def move_to(node):
    area = node.queryComponent().getExtents(pyatspi.DESKTOP_COORDS)
    if area.width <= 0 or area.height <= 0:
        raise RuntimeError(f"Thunar has no visible bounds for {node.name!r}")
    subprocess.run(
        ["xdotool", "mousemove", str(area.x + area.width // 2), str(area.y + area.height // 2)],
        check=True,
    )


def context_action(node):
    return node.getRole() in (pyatspi.ROLE_MENU, pyatspi.ROLE_MENU_ITEM)


filename = sys.argv[1]
file = wait(lambda: matching(lambda node: node.name == filename), f"Thunar did not show {filename!r}")
move_to(file)
subprocess.run(["xdotool", "click", "3"], check=True)


def monterrey():
    return matching(lambda node: context_action(node) and "Monterrey" in node.name)


choice = wait(
    lambda: monterrey()
    or matching(lambda node: context_action(node) and node.name.strip().casefold() == "open with"),
    "Thunar did not show Open With",
)
if "Monterrey" not in choice.name:
    move_to(choice)
    choice = wait(monterrey, "Monterrey was not offered in the Open With submenu")

print(f"THUNAR_OPEN_WITH {filename} -> {choice.name}", flush=True)
move_to(choice)
subprocess.run(["xdotool", "click", "1"], check=True)
