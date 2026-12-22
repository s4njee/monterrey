# syntax=docker/dockerfile:1
# Monterrey server image: Go binary + built web reader, on distroless.
# Base images come from Docker's public ECR mirror: Docker Hub limits anonymous pulls, which
# shared CI runners hit.
# Build from the repo root: docker build -f docker/Dockerfile -t monterrey .
# Multi-arch (SRV-1): the web app and the Go binary are built on the build machine's own
# platform, and Go cross-compiles for each target, so no stage runs under emulation:
#   docker buildx build --platform linux/amd64,linux/arm64 -f docker/Dockerfile .

FROM --platform=$BUILDPLATFORM public.ecr.aws/docker/library/node:26-alpine AS web
WORKDIR /web
COPY web/package.json web/package-lock.json ./
RUN npm ci
COPY web/ ./
# The type check covers tests, which read the cases shared with the app from design/.
COPY design/*.json /design/
RUN npm run build

FROM --platform=$BUILDPLATFORM public.ecr.aws/docker/library/golang:1.27-alpine AS server
WORKDIR /src
# readium_nocloud drops go-toolkit's S3/GCS support and its cloud SDKs. nodynamic: AVIF
# pages are decoded by libavif built to WASM (the image has no libavif to load).
ENV GOFLAGS=-tags=readium_nocloud,nodynamic
COPY server/go.mod ./
COPY server/go.su[m] ./
# Modules are kept between builds. The download is retried, keeping what it already has,
# since some networks reset its many parallel requests to the module proxy.
RUN --mount=type=cache,target=/go/pkg/mod \
    for try in 1 2 3 4 5; do go mod download && exit 0; sleep 5; done; exit 1
COPY server/ ./
ARG VERSION=dev
ARG COMMIT=
ARG TARGETOS=linux
ARG TARGETARCH
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build \
    CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -trimpath \
    -ldflags "-s -w -X monterrey/server/internal/httpapi.Version=${VERSION} -X monterrey/server/internal/httpapi.Commit=${COMMIT}" \
    -o /out/monterrey ./cmd/monterrey \
 && mkdir -p /out/data /out/books

# Tesseract, which reads the text of scanned PDFs (B6.8): the program, the libraries it loads and
# its languages, from Alpine's packages for the target. Nothing of the target's runs here.
FROM --platform=$BUILDPLATFORM public.ecr.aws/docker/library/alpine:3.23 AS tesseract
ARG TARGETARCH
# Tesseract's names, separated by spaces: "eng deu fra". Each adds 2 to 40 MB.
ARG OCR_LANGUAGES=eng
RUN set -eu; \
    case "$TARGETARCH" in amd64) arch=x86_64;; arm64) arch=aarch64;; *) arch=$TARGETARCH;; esac; \
    apk add --no-cache lddtree; \
    apk add --no-cache --initdb --root /root-$arch --arch $arch --no-scripts \
        --keys-dir /usr/share/apk/keys --repositories-file /etc/apk/repositories \
        tesseract-ocr $(printf 'tesseract-ocr-data-%s ' $OCR_LANGUAGES); \
    cd /root-$arch; mkdir /out; \
    lddtree -l -R "$PWD/" /usr/bin/tesseract > /tmp/raw; \
    sed "s|^$PWD||; s|^/*||" /tmp/raw | sort -u > /tmp/files; \
    grep -q ld-musl /tmp/files; \
    tar -c -T /tmp/files usr/share/tessdata | tar -x -C /out

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=tesseract /out/ /
COPY --from=server /out/monterrey /app/monterrey
COPY --from=web /web/dist /app/web
# Empty mount points, writable by the default user so `docker run` works without volumes.
# With Compose, ./data and your books folder are mounted over them.
COPY --from=server --chown=65532:65532 /out/data /data
COPY --from=server /out/books /books
ENV MONTERREY_LISTEN=:8080 \
    MONTERREY_WEB_DIR=/app/web \
    MONTERREY_DATA_DIR=/data \
    MONTERREY_LIBRARY_ROOT=/books
EXPOSE 8080
VOLUME ["/data"]
# Override with `user:` in compose to match the owner of your data directory (e.g. 1000:1000).
USER nonroot:nonroot
HEALTHCHECK --interval=30s --timeout=3s --start-period=5s CMD ["/app/monterrey", "healthcheck"]
ENTRYPOINT ["/app/monterrey"]
