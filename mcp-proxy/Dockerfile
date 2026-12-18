# syntax=docker/dockerfile:1
#
# The MCP proxy (docs/design/mcp-step-tool-allowlist.md §4.2). The build context is this
# directory: the module has no replace directive.
#
#   docker build mcp-proxy

FROM --platform=$BUILDPLATFORM golang:1.27-alpine AS build
ARG TARGETOS TARGETARCH

WORKDIR /src
RUN go env -w GOPROXY=https://proxy.golang.org,direct
# go.sum is committed: the build downloads exactly what it lists and verifies each
# module against it.
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -mod=readonly -trimpath -ldflags "-s -w" -o /bin/aixle-mcp-proxy ./cmd/aixle-mcp-proxy

FROM alpine:3.24
RUN addgroup -S app && adduser -S app -G app
USER app
WORKDIR /app
COPY --from=build /bin/aixle-mcp-proxy /app/aixle-mcp-proxy
# The proxy (reached from inside the cluster only), and the admin port: /healthz, /readyz
# and /metrics.
EXPOSE 8080 9090
ENTRYPOINT ["/app/aixle-mcp-proxy"]
