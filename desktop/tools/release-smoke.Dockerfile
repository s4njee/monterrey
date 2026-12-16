# apt retries: the Ubuntu archive sometimes drops a download on CI runners.
FROM public.ecr.aws/docker/library/ubuntu:24.04 AS driver
RUN apt-get -o Acquire::Retries=5 update -qq && DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=5 install -y -qq --no-install-recommends \
    gcc libc6-dev pkg-config libwebkit2gtk-4.1-dev && rm -rf /var/lib/apt/lists/*
COPY release-smoke-webkit.c /tmp/driver.c
RUN cc -shared -fPIC -Wall -Wextra -Werror -Wl,-z,defs /tmp/driver.c \
    -o /driver.so $(pkg-config --cflags --libs webkit2gtk-4.1) -ldl

FROM public.ecr.aws/docker/library/ubuntu:24.04
RUN apt-get -o Acquire::Retries=5 update -qq && DEBIAN_FRONTEND=noninteractive apt-get -o Acquire::Retries=5 install -y -qq --no-install-recommends \
    libwebkit2gtk-4.1-0 libdbus-1-3 xvfb xauth dbus-x11 xdotool fonts-dejavu-core && rm -rf /var/lib/apt/lists/*
COPY --from=driver /driver.so /probe/driver.so
COPY release-smoke.js /probe/release-smoke.js
COPY release-smoke-session.sh /probe/release-smoke-session.sh
