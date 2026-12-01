# syntax=docker/dockerfile:1
#
# Two stages: compile, then a single binary with the interface and the Claude
# Desktop extension embedded (rust-embed bundles web/ in --release builds).
#
# The compiler runs on the build machine's own architecture and cross-compiles
# for the image's ($TARGETARCH): the ARM runner builds the x86_64 image
# natively, without emulation, and the final stage only copies files. Cargo's
# registry and target folder are cache mounts: after the first build on a
# machine, only this crate recompiles.

FROM --platform=$BUILDPLATFORM rust:1-bookworm AS builder
ARG TARGETARCH
WORKDIR /build

# The target's triple; its C cross-compiler (ring has C) when the build machine
# is another architecture; the time zones and certificates of the final image.
RUN set -eux; \
    case "$TARGETARCH" in \
      amd64) triple=x86_64-unknown-linux-gnu; package=gcc-x86-64-linux-gnu; prefix=x86_64-linux-gnu ;; \
      arm64) triple=aarch64-unknown-linux-gnu; package=gcc-aarch64-linux-gnu; prefix=aarch64-linux-gnu ;; \
      *) echo "unsupported architecture: $TARGETARCH" >&2; exit 1 ;; \
    esac; \
    packages="tzdata ca-certificates"; \
    : > /cross-env; \
    if [ "$(dpkg --print-architecture)" != "$TARGETARCH" ]; then \
      packages="$packages $package libc6-dev-$TARGETARCH-cross"; \
      upper=$(echo "$triple" | tr 'a-z-' 'A-Z_'); lower=$(echo "$triple" | tr '-' '_'); \
      printf 'export CARGO_TARGET_%s_LINKER=%s-gcc\nexport CC_%s=%s-gcc\nexport AR_%s=%s-ar\n' \
        "$upper" "$prefix" "$lower" "$prefix" "$lower" "$prefix" > /cross-env; \
    fi; \
    apt-get update; \
    apt-get install -y --no-install-recommends $packages; \
    rm -rf /var/lib/apt/lists/*; \
    rustup target add "$triple"; \
    echo "$triple" > /triple

COPY Cargo.toml Cargo.lock ./
COPY src ./src
COPY web ./web
COPY mcpb ./mcpb
RUN --mount=type=cache,target=/usr/local/cargo/registry \
    --mount=type=cache,target=/usr/local/cargo/git \
    --mount=type=cache,target=/build/target \
    set -eux; \
    triple=$(cat /triple); \
    . /cross-env; \
    cargo build --release --locked --target "$triple"; \
    cp "target/$triple/release/sagex-hours" /sagex-hours

FROM debian:bookworm-slim
COPY --from=builder /usr/share/zoneinfo /usr/share/zoneinfo
COPY --from=builder /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt

ENV TZ=Europe/Zurich \
    SAGEX_DATA_DIR=/data \
    SAGEX_PORT=8080 \
    SAGEX_HOST=0.0.0.0

COPY --from=builder /sagex-hours /usr/local/bin/sagex-hours

VOLUME ["/data"]
EXPOSE 8080

ENTRYPOINT ["sagex-hours"]
CMD ["serve"]
