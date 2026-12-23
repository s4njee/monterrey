#!/usr/bin/env bash
# Shared installed-package probe. Run as a user within an isolated display and D-Bus session.
# Pass the installed command and any arguments that must precede the fixture path.
set -euo pipefail
export HOME=/test XDG_RUNTIME_DIR=/test/runtime LANG=C.UTF-8 LIBGL_ALWAYS_SOFTWARE=1 GSETTINGS_BACKEND=memory
app=
command=("$@")
(( ${#command[@]} > 0 )) || { echo "Pass an installed app command." >&2; exit 2; }
trap 'if [[ -n $app ]]; then kill "$app" 2>/dev/null || true; fi' EXIT
log=/test/app.log
desktop_notes=${RELEASE_SMOKE_DESKTOP_NOTES:-0}

if [[ $desktop_notes == 1 ]]; then
    # Real desktop URL association, but its handler only records synthetic terms locally.
    mkdir -p /test/epub/{config,data/applications}
    cat > /test/epub/config/mimeapps.list <<'EOF'
[Default Applications]
x-scheme-handler/https=smoke-browser.desktop;
EOF
    cat > /test/epub/data/applications/smoke-browser.desktop <<'EOF'
[Desktop Entry]
Name=Smoke Browser
Type=Application
NoDisplay=true
Exec=/test/smoke-browser %u
MimeType=x-scheme-handler/https;
EOF
    cat > /test/smoke-browser <<'EOF'
#!/bin/sh
printf '%s\n' "$1" >> /test/browser.log
EOF
    chmod +x /test/smoke-browser
fi

run() {
    local format=$1 phase=$2
    shift 2
    local profile=/test/$format
    # Empty the log before the launch: the background process may not have done it yet when the
    # loop below first looks, and the last phase's result would end the wait at once.
    : >"$log"
    RELEASE_SMOKE_FORMAT=${format%%-*} RELEASE_SMOKE_PHASE=$phase \
        XDG_DATA_HOME=$profile/data XDG_CONFIG_HOME=$profile/config XDG_CACHE_HOME=$profile/cache \
        "${command[@]}" "$@" >"$log" 2>&1 &
    app=$!

    local dialogs=0 last_dialog= save_dialog
    for _ in {1..270}; do
        if grep -q '^RELEASE_SMOKE_RESULT ' "$log"; then break; fi
        if grep -q '^RELEASE_SMOKE_FAIL ' "$log" || ! kill -0 "$app" 2>/dev/null; then break; fi
        if [[ $desktop_notes == 1 && $format == epub && $phase == open && $dialogs -lt 2 ]] &&
            save_dialog=$(xdotool search --onlyvisible --name '^Save notes as Markdown$') &&
            [[ $save_dialog != "$last_dialog" ]]; then
            last_dialog=$save_dialog
            xdotool windowfocus --sync "$save_dialog"
            if [[ $dialogs == 0 ]]; then
                xdotool key --clearmodifiers Escape
                test ! -e /test/chosen-notes.md
            else
                xdotool key --clearmodifiers ctrl+l ctrl+a
                xdotool type --clearmodifiers '/test/chosen-notes.md'
                xdotool key --clearmodifiers Return
            fi
            dialogs=$((dialogs + 1))
        fi
        if [[ $phase == catalog ]]; then
            # The isolated fixture directory is writable only by this test.
            if [[ $dialogs == 0 ]] && save_dialog=$(xdotool search --onlyvisible --name '^Save Monterrey library backup$'); then
                xdotool windowfocus --sync "$save_dialog" key --clearmodifiers ctrl+a
                xdotool type --clearmodifiers '/test/library.zip'
                xdotool key --clearmodifiers Return
                dialogs=1
            elif [[ $dialogs == 1 ]] && save_dialog=$(xdotool search --onlyvisible --name '^Import Monterrey library backup$'); then
                xdotool windowfocus --sync "$save_dialog"
                sleep 0.25
                xdotool key --clearmodifiers ctrl+l
                sleep 0.25
                xdotool type --clearmodifiers --delay 25 '/test/library.zip'
                sleep 0.25
                xdotool key --clearmodifiers Return
                dialogs=2
            fi
            if [[ $dialogs == 2 && -s /test/library.zip && ! -e /test/catalog-books/Renamed.epub ]]; then
                mv /test/catalog-books/Original.epub /test/catalog-books/Renamed.epub
                cp /fixtures/nested.cbz /test/catalog-books/Added.cbz
            fi
        fi
        sleep 0.1
    done
    if ! result=$(sed -n 's/^RELEASE_SMOKE_RESULT //p' "$log") || [[ -z $result ]]; then
        echo "Release smoke failed in $format/$phase" >&2
        cat "$log" >&2
        return 1
    fi
    if [[ $phase == guard ]]; then grep '^WebKitGTK ' "$log"; fi
    printf '%s\n' "$result"

    local window
    if [[ ${GDK_BACKEND:-x11} == wayland ]]; then
        # A native Wayland window has no X11 id. Observe the compositor app id.
        grep -m1 'xdg_toplevel.*set_app_id(' "$log"
        # A headless seat has no keyboard until wtype registers one. Let GTK
        # receive the new seat capabilities before sending the shortcut.
        env -u WAYLAND_DEBUG wtype -s 400 -M alt -P F4 -s 100 -p F4 -m alt
    else
        window=$(xdotool search --onlyvisible --name '^Monterrey$' | head -1)
        if command -v xprop >/dev/null; then xprop -id "$window" WM_CLASS; fi
        xdotool windowfocus --sync "$window" key --clearmodifiers ctrl+q
    fi
    for _ in {1..100}; do
        if ! kill -0 "$app" 2>/dev/null; then
            wait "$app"
            app=
            return 0
        fi
        sleep 0.1
    done
    echo "Monterrey did not quit in $format/$phase" >&2
    tail -80 "$log" >&2
    return 1
}

run guard guard
for fixture in epub3.epub nested.cbz solid.cbr field-guide.pdf; do
    format=${fixture##*.}
    run "$format" open "/fixtures/$fixture"
    first=$result
    # No file argument here. The app has to restore its previous reader window.
    run "$format" resume
    [[ $result == "${first/ open / resume }" ]]
done
if [[ ${RELEASE_SMOKE_COMICS:-0} == 1 ]]; then
    run comic-series comic-series '/fixtures/comics/Issue 2.cb7'
    run comic-series comic-resume
    run comic-image comic-image '/fixtures/comics/Issue 20'
    run comic-formats comic-formats '/fixtures/comics/Formats.cbz'
fi
if [[ ${RELEASE_SMOKE_PDF:-0} == 1 ]]; then
    run pdf-plain pdf-plain /fixtures/untitled.pdf
    run pdf-scan pdf-scan /fixtures/rotated-scan.pdf
    run pdf-locked pdf-locked /locked-fixture/locked.pdf
    run pdf-locked pdf-relock
    test -f /test/pdf-locked/data/dev.monterrey.desktop/library.json
    if grep -R -q -E '"(password|fixture|not-the-password)"' /test/pdf-locked/data/dev.monterrey.desktop/*.json; then
        echo 'A PDF password was persisted in the profile' >&2
        exit 1
    fi
    echo 'Installed PDF passed nested Contents, no-outline pages, text, find, scan messaging, password retry and re-prompt, and cached covers.'
fi
if [[ $desktop_notes == 1 ]]; then
    diff -u /test/browser.log - <<'EOF'
https://en.wiktionary.org/w/index.php?search=generated+fixture
https://en.wiktionary.org/w/index.php?search=position
https://en.wiktionary.org/w/index.php?search=pagination
EOF
    grep -Fx '# An EPUB 3 Fixture' /test/chosen-notes.md
    grep -Fx '*Ada Fixture*' /test/chosen-notes.md
    grep -Fx '> generated fixture' /test/chosen-notes.md
    grep -Fx 'Exported café 🧭' /test/chosen-notes.md
    echo 'Installed EPUB lookup passed notice cancellation, browser launch and restart persistence. Native Save passed cancellation and UTF-8 Markdown export.'
fi
if [[ ${RELEASE_SMOKE_CATALOG:-0} == 1 ]]; then
    mkdir -p /test/catalog-books /test/catalog/{config,data/applications}
    cp /fixtures/epub3.epub /test/catalog-books/Original.epub
    cat > /test/catalog/config/mimeapps.list <<'EOF'
[Default Applications]
inode/directory=smoke-files.desktop;
EOF
    cat > /test/catalog/data/applications/smoke-files.desktop <<'EOF'
[Desktop Entry]
Name=Smoke File Manager
Type=Application
Exec=/test/smoke-files %f
MimeType=inode/directory;
EOF
    cat > /test/smoke-files <<'EOF'
#!/bin/sh
printf '%s\n' "$1" > /test/revealed.log
EOF
    chmod +x /test/smoke-files
    run catalog catalog /test/catalog-books
    test -s /test/library.zip
    cmp /test/catalog-books/Renamed.epub /fixtures/epub3.epub
    grep -Fxq /test/catalog-books /test/revealed.log
fi
echo 'Installed reader passed all four open, turn, quit and resume checks.'
