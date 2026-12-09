"""Offer real file-manager-style URI drops to the Linux smoke tests."""

import sys
from pathlib import Path

import gi

gi.require_version("Gtk", "3.0")
gi.require_version("Gdk", "3.0")
from gi.repository import Gdk, Gtk


window = Gtk.Window(title="Monterrey file drop source")
window.move(1030, 720)
window.set_default_size(200, 120)
source = Gtk.EventBox()
source.add(Gtk.Label(label="Drag these files"))
source.drag_source_set(
    Gdk.ModifierType.BUTTON1_MASK,
    [Gtk.TargetEntry.new("text/uri-list", 0, 0)],
    Gdk.DragAction.COPY,
)
paths = [Path(arg).absolute().as_uri() for arg in sys.argv[1:]]
source.connect("drag-data-get", lambda _source, _ctx, data, _info, _time: data.set_uris(paths))
window.add(source)
window.show_all()
Gtk.main()
