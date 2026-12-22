FROM golang:1.27.5-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY cmd ./cmd
COPY internal ./internal
RUN CGO_ENABLED=0 go build -mod=readonly -trimpath -ldflags="-s -w" -o /wingbell ./cmd/wingbell

FROM alpine:3.23
RUN apk add --no-cache ca-certificates && mkdir /data && chown 65532:65532 /data
COPY --from=build /wingbell /wingbell
USER 65532:65532
WORKDIR /data
ENV WINGBELL_DB=/data/wingbell.db WINGBELL_LISTEN=0.0.0.0:8787 WINGBELL_CONTAINER=1 WINGBELL_UPDATE_DIR=/data/.wingbell-updates
EXPOSE 8787
ENTRYPOINT ["/wingbell"]
CMD ["serve"]
