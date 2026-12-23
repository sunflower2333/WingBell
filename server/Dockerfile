FROM alpine:3.23 AS runtime
RUN apk add --no-cache ca-certificates && mkdir /data && chown 65532:65532 /data
USER 65532:65532
WORKDIR /data
ENV WINGBELL_DB=/data/wingbell.db WINGBELL_LISTEN=0.0.0.0:8787 WINGBELL_CONTAINER=1 WINGBELL_UPDATE_DIR=/data/.wingbell-updates
EXPOSE 8787
HEALTHCHECK --interval=30s --timeout=5s --start-period=10s --retries=3 \
    CMD wget -q -O /dev/null http://127.0.0.1:8787/health || exit 1
ENTRYPOINT ["/wingbell"]
CMD ["serve"]

# CI supplies the verified binaries from the server job.
FROM runtime AS prebuilt
ARG TARGETARCH
COPY dist/${TARGETARCH}/wingbell /wingbell

# Keep a source build available for local development.
FROM golang:1.27.5-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY cmd ./cmd
COPY internal ./internal
RUN CGO_ENABLED=0 go build -mod=readonly -trimpath -ldflags="-s -w" -o /wingbell ./cmd/wingbell

FROM runtime AS local
COPY --from=build /wingbell /wingbell
