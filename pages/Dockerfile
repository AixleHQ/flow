# syntax=docker/dockerfile:1
#
# The pages service (docs/design/interactive-pages.md §6.2). The build context is this
# directory: the module has no replace directive.
#
#   docker build pages

FROM --platform=$BUILDPLATFORM golang:1.27-alpine AS build
ARG TARGETOS TARGETARCH

WORKDIR /src
RUN go env -w GOPROXY=https://proxy.golang.org,direct
# go.sum is committed: the build downloads exactly what it lists and verifies each
# module against it.
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH go build -mod=readonly -trimpath -ldflags "-s -w" -o /bin/aixle-pages ./cmd/aixle-pages

FROM alpine:3.24
RUN addgroup -S app && adduser -S app -G app
USER app
WORKDIR /app
COPY --from=build /bin/aixle-pages /app/aixle-pages
# The pages domain (routed by the ingress), and the admin port: /healthz and /readyz,
# which the ingress never routes.
EXPOSE 8080 9090
ENTRYPOINT ["/app/aixle-pages"]
