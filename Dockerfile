FROM --platform=$BUILDPLATFORM docker.io/library/golang:1.27.5-alpine3.25@sha256:0b07b382df676c9676f48b3a675e0bf1b7fdd9b99d359351f2358fe9244d6eeb AS build

ARG TARGETOS
ARG TARGETARCH
ENV GOTOOLCHAIN=local

RUN --mount=type=cache,target=/go/pkg/mod <<'SH'
set -eu
go telemetry off
go mod download -json tailscale.com@v1.106.4 > /tmp/upstream.json
grep -F '"Sum": "h1:ovVFRX+0ftg1mEtfiA6ZO+M3U5UGbQmZE7M9mgA4L7M="' /tmp/upstream.json
grep -F '"GoModSum": "h1:6EuGRqNJEPb8kqgFOFPWRc+/kOBZBMjOl/ita8NATWo="' /tmp/upstream.json
mkdir /src
cp -R /go/pkg/mod/tailscale.com@v1.106.4/. /src/
chmod u+w /src/cmd/derper /src/cmd/derper/derper.go
SH

WORKDIR /src
COPY derper/ cmd/derper/
RUN --mount=type=cache,target=/go/pkg/mod --mount=type=cache,target=/root/.cache/go-build <<'SH'
set -eu
# Register a read-only map on the same TLS listener. Leave DERP and STUN to upstream.
file=cmd/derper/derper.go
hook='^[[:blank:]]*mux := http\.NewServeMux()$'
test "$(grep -c "$hook" "$file")" = 1
sed -i "/$hook/a\\	if err := registerTemplateMap(mux, *hostname, *publicHTTPSPort, *stunPort, *runSTUN, serveTLS); err != nil { log.Fatal(err) }" "$file"
gofmt -w "$file"
CGO_ENABLED=0 go test -mod=readonly -run '^TestTemplate' ./cmd/derper
install -d -m 0700 -o 10001 -g 10001 /out/state /out/state/certs
CGO_ENABLED=0 GOOS="$TARGETOS" GOARCH="$TARGETARCH" \
  go build -mod=readonly -trimpath -ldflags='-s -w' -o /out/derper ./cmd/derper
test -s /etc/ssl/certs/ca-certificates.crt
SH

FROM docker.io/library/alpine:3.25@sha256:69447917796609cfd4bc55d0e4989e311549510ca3c5ee4eb768e25dce5f78bc
LABEL org.opencontainers.image.source="https://github.com/bigsk1/derp-relay" \
      org.opencontainers.image.description="A self-hosted DERP relay with a WhatsUp-compatible relay map"
COPY --from=build /out/derper /usr/local/bin/derper
COPY --from=build /src/LICENSE /usr/share/licenses/tailscale/LICENSE
COPY --from=build /etc/ssl/certs/ca-certificates.crt /etc/ssl/certs/ca-certificates.crt
COPY --from=build --chown=10001:10001 /out/state/ /var/lib/derper/
COPY --chmod=0555 entrypoint.sh /usr/local/bin/relay-entrypoint
COPY --chmod=0444 rate.json /etc/derper-rate.json

ENV HOME=/var/lib/derper
USER 10001:10001
EXPOSE 80/tcp 443/tcp 3478/udp
ENTRYPOINT ["/usr/local/bin/relay-entrypoint"]
