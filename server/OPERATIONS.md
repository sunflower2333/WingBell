# Operating WingBell

Use one server process per database. A user may pair multiple devices. Each MCP or HTTP key can target only that user's devices and query only the delivery status of messages sent with that key. Run as an unprivileged Linux user. Keep the database directory private. It contains message bodies, provider tokens and hashed device keys. The mobile app stores its credential in secure storage and up to 300 messages in its application-private directory. This is not end-to-end encryption.

## Run and pair

Extract the matching Linux archive. Set a dedicated administrator token in the service environment if you want to manage users from the app.

```sh
umask 077
export WINGBELL_DB="$HOME/wingbell.db"
# Inject a stable random token from your secret manager at each start.
: "${WINGBELL_ADMIN_TOKEN:?Set the administrator token first}"
export WINGBELL_ADMIN_TOKEN
./wingbell serve
```

### Docker and first administrator

Copy [compose.yaml](compose.yaml) into a private deployment directory or run the following commands from `server/`. The Compose service pulls a Linux amd64 or arm64 image from [GHCR](https://github.com/sunflower2333/WingBell/pkgs/container/wingbell). If the package is private, log in to `ghcr.io` with a token that has `read:packages` access.

Generate a stable administrator secret once with `openssl rand -hex 32`. Supply it from a secret manager or a private `.env` file (mode 0600) next to the Compose file. Keep it separate from agent keys and reuse it when upgrading. Set `WINGBELL_PUBLIC_URL` to the HTTPS base URL reachable from the phone. An empty value skips automatic enrollment.

For a first run, set the secret in your environment and select the development image until the first stable image is published.

```sh
export WINGBELL_TAG=main
export WINGBELL_PUBLIC_URL=https://push.example.com
docker compose pull
docker compose up -d --wait
docker compose logs --no-log-prefix --tail 60 wingbell
```

Compose uses a named volume for SQLite by default. To use a bind mount, set `WINGBELL_DATA=./data` and create the directory with mode 0700 and owner 65532:65532 first. Keep the same mount when upgrading. The host binding defaults to `127.0.0.1:8787`. Use `BIND_PORT` to change the host port. For a reverse proxy on another machine, set `BIND_IP` to the private address of the Docker host and restrict TCP port 8787 to the proxy. Traffic on this hop is plaintext.

Keep the database and console logs private. The first person who redeems a valid administrator code gets administrator access. Restrict access to Docker logs and exclude them from log forwarding during setup.

From **设置 → 配对设备 → 扫描配对二维码**, scan the latest QR, check the full URL and confirm. You can also enter the URL and code manually. The code expires after ten minutes. The server consumes it atomically when it issues a device token and returns the device role. A restart issues a replacement code only when no administrator device exists. To replace an expired or exposed administrator code or authorize an additional administrator, run

```sh
docker compose exec wingbell /wingbell pair "$WINGBELL_PUBLIC_URL" --admin
```

This invalidates any previous unused administrator code. It leaves existing devices paired. To revoke a lost device, run `docker compose exec wingbell /wingbell devices` and then `docker compose exec wingbell /wingbell revoke DEVICE_ID`. If the administrator secret changes, recreate the container with the new environment. Each former administrator device moves to a separate ordinary account. Pending user invitations expire and existing administrator keys stay with the administrator account.

For a standalone binary, export the same two variables before starting the service for automatic enrollment. With only the administrator secret set, use `./wingbell pair https://push.example.com --admin` against the same database. With no secret, administrator enrollment is disabled.

### Manage access in the app

Administrators can create users under **设置 → 用户管理**. Select a user and tap **添加配对码** to generate a one-use invitation. The app renders the QR locally with the full paired URL (including any path prefix) and a code. Send a screenshot privately to the intended user. Each code expires after ten minutes. Administrators can reopen or revoke an unused code from the same user's page. Issue a separate code for each additional device. Deleting a user invalidates that user's codes, keys and device access. It cannot erase local history on a phone.

Every paired user, including the administrator, manages personal keys under **设置 → MCP 密钥管理**. Save the one-time secret as `WINGBELL_API_KEY` in the agent environment. Revocation blocks subsequent requests. A key targets its own user's devices, including when no device ID is specified. The server derives the user from the paired device credential on `/v1/keys`. Only administrators may access `/v1/admin/users` and the nested invitation endpoints. The legacy `/v1/admin/keys` alias is limited to the administrator's own keys. Codes from `wingbell pair` without `--admin` and the legacy `/v1/admin/codes` endpoint create a separate ordinary account on redemption.

All devices use `POST /v1/pair`. The app stores the returned device credential in secure storage. SQLite stores token digests. Avoid logging request bodies, responses or authorization headers at the proxy. Optional server-side `WINGBELL_API_KEY` and `WINGBELL_AGENTS` belong to the administrator. Revocation persists in SQLite.

**Upgrade from a single-owner database.** Back up SQLite first. Upgrade the server before the clients. On first start existing administrator devices and keys stay together. Each existing ordinary device receives a separate account. Create a personal key on that device to receive new messages. To group devices, pair them again using invitations for the same user. Do not run an older single-owner binary against the migrated database. It lacks user filtering. Restore the backup if you need to roll back.

The inbox opens even on unpaired devices. Disconnecting keeps cached messages readable locally and removes the device credential. After pairing again, open **设置 → 本机历史** for earlier inboxes. If you disconnected locally while offline, revoke the old device on the server as well.

### Public listener and device pairing

The default API listen address is `127.0.0.1:8787`. Set `WINGBELL_LISTEN` to another loopback IP and port if needed. Put a TLS reverse proxy on the same host in front of the API port only. Preserve Authorization and WebSocket upgrades. For example, a Caddyfile can contain

```caddy
push.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

To share a host with other services, set `WINGBELL_PUBLIC_URL` to a directory URL such as `https://push.example.com/wb/`. Use a trailing slash and only letters, digits, hyphens and underscores in each path segment. Use an app version that supports path prefixes. Pair with the full URL and point MCP clients at `https://push.example.com/wb/mcp`. Configure the reverse proxy to remove the prefix once, keeping the upstream routes at `/health`, `/v1/` and `/mcp`. In Nginx, `location /wb/` with `proxy_pass http://127.0.0.1:8787/;` strips the prefix. Forward authorization and WebSocket upgrades on every proxy hop.

In a second terminal with the same database path run

```sh
WINGBELL_DB="$HOME/wingbell.db" ./wingbell pair https://push.example.com
```

Scan the one-use QR in the app or enter the HTTPS base URL and code manually within ten minutes. Check the host before confirming. Use `wingbell devices` and `wingbell revoke DEVICE_ID` against the same database to manage devices. For recovery after reboot run `wingbell serve` under a process supervisor. Back up SQLite with its online backup API or stop the service before copying.

## Updating the server

### Compose

Compose sets `WINGBELL_DISABLE_UPDATES=1` so the image determines the executable. Set `WINGBELL_TAG` in `.env` to select a channel or pin a version. The default `latest` tracks stable releases. Use `main` for the development branch, including before the first container release. Stable tags such as `v1.2.3` and commit tags such as `sha-1234567` are available for builds published by the image workflow. Back up SQLite and keep the same database and administrator secret when upgrading.

```sh
docker compose pull
docker compose up -d --wait
docker compose ps
```

For a local source build, run `docker buildx build --load -t wingbell:local .` in `server/`. The publishing workflow selects the `prebuilt` target to package the verified Linux archives from the same run.

### Standalone binary

Install [the first update-capable build](https://github.com/sunflower2333/WingBell/releases) manually once. In an administrator inbox open **设置 → 后端更新** and tap the version button. The app polls until the requested version responds. Reopening the page after a connection loss checks the running version. Ordinary devices and MCP keys cannot perform updates.

The Linux launcher runs on amd64 and arm64. The worker uses the public GitHub releases API without a token. Only a newer stable `vMAJOR.MINOR.PATCH` release of `sunflower2333/WingBell` is eligible. The server selects the matching archive, checks its size and SHA-256 against GitHub release metadata and extracts a single executable. This trusts the repository and GitHub release permissions. Restrict release tags and workflow edits to trusted maintainers.

The service user needs a private, writable, executable directory. By default it is `.wingbell-updates` beside the database, under `/data` in Compose. Set `WINGBELL_UPDATE_DIR` to choose a separate persistent path. The launcher keeps the original binary. A new worker has 30 seconds to open SQLite and bind the listener before it replaces the active binary on disk. Startup failure triggers a retry with the previous version. Back up SQLite before upgrading. Binary rollback cannot reverse a schema migration. Set `WINGBELL_DISABLE_UPDATES=1` in the service environment to start the original binary directly and disable installation.

For maintainers, push a new stable version tag on a tested commit, for example `git tag v0.2.0 && git push origin v0.2.0`. The server workflow verifies the tag, tests both the service and launcher, and publishes both Linux archives with `SHA256SUMS`. Keep the default version in `internal/update/release.go` aligned for Docker builds. App builds remain separate.

## Android Live Updates

For an active task, send `display: alert` with its `task_id` to request a promoted status and a banner. A one-time alert without a task ID uses the regular notification channel. End the ongoing task with `display: done`. System settings and the device determine banner visibility.

For `display: question`, expand the conversation in the Android notification shade. Tap Reply to type a response in the notification itself, or tap one of up to two optional reply buttons to submit that answer. The buttons are hidden when notification previews are private. Tapping the notification body selects the matching conversation and opens its inline reply bar. For a blocking task, Android can also show an ongoing status independently of the reply controls. The app clears both notices on completion.

Use `channel` as a session name. Sessions and their messages are ordered newest first. The phone can remove an item locally without resetting its sync cursor or deleting another device's history. Swipe from the left edge to switch sessions. Search applies to the current session. Long-press a session in the drawer to delete its local messages, with a short undo window.

The Android client renders new events received during sync. Android 16 and later may promote a live task to the status bar. Earlier versions use a progress notification. Banners and inline replies use a separate high-importance channel. The system and user settings determine their presentation. A reply is queued locally if the app is offline and retried on resume. Keep the client connected for immediate updates. An active task can keep the socket open for up to 15 minutes after leaving the app, subject to process and power restrictions. A stopped process cannot receive WebSocket events. Vendor push is separate.

## Push channels

A build without client credentials still supports pairing, foreground sync, notification history and receipts. Automatic routing requires both a working device registration and a configured server provider. The unconfigured app cannot guarantee background or lock-screen notifications. Keep server credentials outside the app. Configure only the client settings enabled for the signed app ID `life.kancy.wingbell` in [config.example.json](../app/config.example.json). Use that JSON as the Actions secret `WINGBELL_CLIENT_JSON` or supply `--dart-define-from-file=client.json`. All client fields are extractable from the binary.

| Provider | Client settings | Server environment variables |
| --- | --- | --- |
| Xiaomi | MI_APP_ID, MI_APP_KEY | WINGBELL_MI_SECRET, optional WINGBELL_MI_CHANNEL |
| OPPO | OPPO_APP_KEY, OPPO_CLIENT_SECRET (SDK AppSecret only) | WINGBELL_OPPO_KEY, WINGBELL_OPPO_MASTER, optional WINGBELL_OPPO_CHANNEL |
| vivo | VIVO_APP_ID, VIVO_APP_KEY | WINGBELL_VIVO_ID, WINGBELL_VIVO_KEY, WINGBELL_VIVO_SECRET |
| Huawei | HUAWEI_APP_ID | WINGBELL_HUAWEI_ID, WINGBELL_HUAWEI_SECRET |
| Honor | HONOR_APP_ID | WINGBELL_HONOR_ID, WINGBELL_HONOR_CLIENT_ID, WINGBELL_HONOR_SECRET |
| Firebase | FIREBASE_PROJECT_ID, FIREBASE_SENDER_ID and platform-specific APP_ID and API_KEY | WINGBELL_FCM_CREDENTIALS points to a service-account JSON file on disk |

The server reads optional credentials from environment variables at startup. To use pre-issued credentials instead of automatic token exchange, supply the following raw values without an authorization prefix. Rotate expiring tokens externally and restart the service. A direct token takes precedence over the matching automatic credentials. Leave all variables for an unused provider unset.

| Provider | Server variables for direct authentication |
| --- | --- |
| OPPO | `WINGBELL_OPPO_AUTH_TOKEN` |
| Xiaomi | `WINGBELL_MI_SECRET` (server key) |
| vivo | `WINGBELL_VIVO_ID`, `WINGBELL_VIVO_AUTH_TOKEN` |
| Huawei | `WINGBELL_HUAWEI_ID`, `WINGBELL_HUAWEI_ACCESS_TOKEN` |
| Honor | `WINGBELL_HONOR_ID`, `WINGBELL_HONOR_ACCESS_TOKEN` |
| Firebase | `WINGBELL_FCM_PROJECT_ID`, `WINGBELL_FCM_ACCESS_TOKEN` |

For automatic Firebase token exchange, `WINGBELL_FCM_CREDENTIALS_JSON` accepts the service account JSON itself and takes precedence over the file path. Never set backend credentials in the mobile build. Device registration tokens come from the phone SDKs.

For mobile builds, set individual client variables named in `app/config.example.json` as GitHub Actions secrets or in the local build environment. From `app`, run `dart tool/client_settings.dart` then `flutter build apk --dart-define-from-file=client.json`. Explicit SDK variables override the legacy `WINGBELL_CLIENT_JSON`. Only allowlisted client values enter the APK.

Use mainland OEM credentials for the included mainland endpoints. Register channels and approve categories with each provider where required. Android notification channels are `wingbell_normal`, `wingbell_high` and `wingbell_urgent`. Allow notifications and check the registered routes under device settings. Firmware, signatures and vendor eligibility affect registration. For iOS enable Push Notifications, configure APNs in Firebase, select the correct entitlement environment and sign the app with a matching provisioning profile. The CI iOS artifact is an unsigned device build. CI uses a test signing key for Android by default. Different keys require uninstalling and pairing again. Use a stable signing key for provider testing.

## Delivery semantics

The service writes a message and its target list in one transaction. A connected client gets a WebSocket sync hint. A receipt before the four-second grace period prevents a redundant provider alert. A definite rejection can fall back to FCM. Throttled jobs retry with backoff. An ambiguous network response is recorded as unknown to avoid an immediate duplicate on a second route. Providers can duplicate notifications after a crash. Devices merge by numeric message ID. A provider's acceptance does not prove delivery. Messages expire after seven days by default and at most thirty days. Expired messages and their idempotency keys are periodically purged. Privacy mode sends generic notification text to the provider. It does not hide the message from the self-hosted server.
