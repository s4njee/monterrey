# Shared package handling for installed smoke scripts. Sourced on the host and
# inside each test container. Packages are installed with their own manager.
smoke_package() {
    case $1 in
        *.deb) format=deb ;;
        *.rpm) format=rpm ;;
        *) echo "Expected a .deb or .rpm package: $1" >&2; return 2 ;;
    esac
}

smoke_fedora_image() {
    image=monterrey-verify-fedora:42
    if ! docker image inspect "$image" >/dev/null 2>&1; then
        docker build -q -t "$image" - <<'IMAGE'
FROM public.ecr.aws/docker/library/fedora:42
RUN dnf install -y --setopt=install_weak_deps=False \
    webkit2gtk4.1 gtk3 dbus-x11 dbus-daemon xorg-x11-server-Xvfb xorg-x11-xauth \
    dejavu-sans-fonts xdotool python3-pyatspi python3-gobject at-spi2-core openbox xprop \
    Thunar desktop-file-utils shared-mime-info shadow-utils findutils && dnf clean all
IMAGE
    fi
}

smoke_install_package() {
    if [ -f /app.rpm ]; then
        rpm -i /app.rpm
        rpm -q webkit2gtk4.1
    else
        dpkg -i /app.deb >/dev/null
        dpkg-query -W libwebkit2gtk-4.1-0
    fi
}
