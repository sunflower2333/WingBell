# Operating WingBell

Start with [Docker Compose](#docker-compose) or a [standalone Linux binary](#standalone-linux-binary), then [configure HTTPS](#https-and-reverse-proxy) and [pair an administrator](#pairing-and-device-management). For an existing installation, see [updates](#updating-the-server), [backup and restore](#backup-and-restore), [troubleshooting](#troubleshooting) or [push channels](#push-channels).

Use one server process per database. A user may pair multiple devices. Each MCP or HTTP key can target only that user's devices and query only the delivery status of messages sent with that key. Run as an unprivileged Linux user. Keep the database directory private. It contains message bodies, provider tokens and hashed device keys. The mobile app stores its credential in secure storage and synced messages in a private SQLite file per pairing. The server can read message contents.

## Run and pair

Replace `https://push.example.com` throughout this guide with the HTTPS base URL that the phone can reach. Keep the administrator secret separate from agent keys. Never commit secrets, databases or pairing output.

### Docker Compose

Use Docker Engine, Compose v2, Bash, curl and OpenSSL on Linux amd64 or arm64. The [Compose template](compose.yaml) pulls a prebuilt image from [GHCR](https://github.com/users/sunflower2333/packages/container/package/wingbell). For a private image, log in to `ghcr.io` with a token that has `read:packages` access.

On a new installation, download the template into an empty private directory. If you already have the source checkout, you can instead use the template in `server/`. Run all Compose commands from the directory containing `compose.yaml`.

```bash
mkdir -m 700 wingbell
cd wingbell
curl -fL https://raw.githubusercontent.com/sunflower2333/WingBell/main/server/compose.yaml -o compose.yaml
```

Generate the administrator secret once. Replace the example URL before starting the service. The following command refuses to overwrite an existing `.env`. For a migration, restore your original secret and data together.

```bash
(
  set -euC
  umask 077
  key=$(openssl rand -hex 32)
  cat > .env <<EOF
WINGBELL_ADMIN_TOKEN=$key
WINGBELL_PUBLIC_URL=https://push.example.com
WINGBELL_TAG=main
GH_TOKEN=
EOF
)
```

Compose reads `.env` automatically in this directory. Exported shell variables take precedence. Keep `.env` private (mode 0600). To pass additional settings such as [push credentials](#push-channels) to the container, reference them in the service's `environment` section.

| Variable | Effect |
|---|---|
| `WINGBELL_ADMIN_TOKEN` | Required by Compose. Keep it stable across upgrades. See [administrator secret rotation](#administrator-secret-rotation) before changing it. |
| `WINGBELL_PUBLIC_URL` | Base URL embedded in device QR codes. Leave empty to skip automatic enrollment. |
| `WINGBELL_RETENTION_DAYS` | Default lifetime for new messages in whole days, 1–30. Defaults to `7`. |
| `WINGBELL_OVERFLOW_POLICY` | `reject` by default. Set `drop_oldest` to allow automatic eviction within each user's quota. |
| `WINGBELL_TAG` | The example uses the development image `main`. The default `latest` tracks stable image releases. For production, select a published stable tag from GHCR. |
| `GH_TOKEN` | Optional GitHub token for backend release checks. Leave empty for anonymous access. Keep the value in the server environment, outside the app and source control. |
| `WINGBELL_DISABLE_UPDATES` | Defaults to `0`, allowing administrators to start updates from the app. Set to `1` to run only the executable bundled with the image. |
| `WINGBELL_DATA` | Defaults to a Docker named volume. For a bind mount, set a directory path and prepare its [permissions](#backup-and-restore) before starting. |
| `BIND_IP`, `BIND_PORT` | The published port defaults to host loopback. If the proxy runs elsewhere, bind a private interface and restrict access to the proxy. |

Validate the configuration without printing secrets, pull the image and wait for a healthy container. The last command shows the host address and port for the reverse proxy.

```bash
docker compose config --quiet
docker compose config --images
docker compose pull wingbell
docker compose up -d --wait --wait-timeout 120 wingbell
docker compose ps
docker compose port wingbell 8787
```

### Standalone Linux binary

Extract the matching archive from [GitHub Releases](https://github.com/sunflower2333/WingBell/releases). Generate a dedicated administrator secret once with `openssl rand -hex 32` and load it from your secret manager at each start. Set the same database path and administrator secret for all management commands.

```sh
umask 077
export WINGBELL_DB="$HOME/wingbell.db"
: "${WINGBELL_ADMIN_TOKEN:?Set the administrator token first}"
export WINGBELL_ADMIN_TOKEN
export WINGBELL_PUBLIC_URL=https://push.example.com
./wingbell serve
```

Set `WINGBELL_LISTEN` to change the loopback address or port. Run `wingbell serve` under a process supervisor for recovery after reboot. Without an administrator secret, administrator enrollment is disabled.

### HTTPS and reverse proxy

Terminate TLS at the proxy. Restrict the plaintext backend to a trusted network. With the default listener and a proxy on the same host, a Caddyfile can contain the following block.

```caddy
push.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

Preserve the Authorization header and WebSocket upgrades on every hop. Avoid logging credentials, request bodies or responses. The paths below are relative to the public base URL.

| Path | Purpose |
|---|---|
| `health` | Returns HTTP 200 and `{"ok":true}` when the server responds |
| `mcp` | Agent access with a Bearer key |
| `v1/live` | Real-time device synchronization over WSS |
| `v1/pair` | One-time device enrollment |

For a shared hostname, use a directory URL such as `https://push.example.com/inbox/`. Each path segment may contain letters, digits, underscores and hyphens. Keep the trailing slash and use a compatible app. Include the prefix in pairing and MCP URLs. Strip it exactly once at the proxy. For example, in Nginx a `location /inbox/` block with `proxy_pass http://127.0.0.1:8787/;` forwards `/inbox/health` to `/health`.

Check the public endpoint before pairing. Adjust the example if you use a path prefix.

```bash
curl -fsS https://push.example.com/health
```

### Pairing and device management

When the administrator secret and public URL are set and no administrator device exists, the server prints a new administrator QR code on startup. The first person to redeem the code gains administrator access. Use a private terminal and exclude pairing output from log forwarding.

View the initial QR code in the startup logs.

```bash
docker compose logs --no-log-prefix --tail 60 wingbell
```

To replace an expired or exposed code or enroll another administrator, generate a new code.

```bash
docker compose exec wingbell /wingbell pair https://push.example.com --admin
```

In **设置 → 配对设备**, scan the QR or enter the full URL and code manually. Verify the address before confirming. Each code expires after ten minutes and can be used once. A new administrator code invalidates previous unused administrator codes. Existing paired devices and MCP keys remain valid.

Under **设置 → 我的设备**, every user can see their pairing count, identify the current device, and revoke another device. Each entry has a random pairing ID and a creation time. Pairings created before the migration have an unknown date. Optional labels are local to the viewing installation. The count includes every valid pairing, even after an uninstall or an offline local disconnect. No hardware identifier or presence tracking is required.

Removing a device does not revoke the MCP keys it created. If the device was lost or stolen, select the option to revoke its keys in the same step. **设置 → MCP 密钥管理** marks keys whose device is no longer paired. Keys created before this version have no recorded device, so review those manually. The `revoke` command does not remove keys.

In **设置 → 用户管理**, select a user to remove an old pairing or choose **替换设备**. Share the replacement QR only with that user. It expires in ten minutes. Successful redemption atomically revokes the original pairing and issues a new ID, keeping the count unchanged. Reissuing, cancelling or allowing a code to expire leaves the original pairing intact. Removing the target cancels its replacement code. For a lost device, revoke it immediately and issue a normal invitation later.

To revoke a device from the command line, list devices first. Replace `DEVICE_ID` with the ID you intend to revoke.

```bash
docker compose exec wingbell /wingbell devices
docker compose exec wingbell /wingbell revoke DEVICE_ID
```

For a standalone installation, run the appropriate command in a second terminal with the same database path and administrator secret. Omit `--admin` for an ordinary device.

```bash
./wingbell pair https://push.example.com --admin
./wingbell pair https://push.example.com
./wingbell devices
./wingbell revoke DEVICE_ID
```

### Manage access in the app

Administrators can create users under **设置 → 用户管理**. Select a user and tap **添加配对码** to generate a one-use invitation. The app renders the QR locally with the full paired URL (including any path prefix) and a code. Send a screenshot privately to the intended user. Each code expires after ten minutes. Administrators can reopen or revoke an unused code from the same user's page. Issue a separate code for each additional device. Deleting a user invalidates that user's codes, keys and device access, and deletes that user's messages from the server. It cannot erase local history on a phone.

Every paired user, including the administrator, manages personal keys under **设置 → MCP 密钥管理**. Save the one-time secret as `WINGBELL_API_KEY` in the agent environment. For the example base URL, connect to `https://push.example.com/mcp` with `Authorization: Bearer <client-key>`. Revocation blocks subsequent requests. The server derives the user from the paired device credential on `/v1/keys`. Only administrators may access `/v1/admin/users` and the nested invitation endpoints. The legacy `/v1/admin/keys` alias is limited to the administrator's own keys. Codes from `wingbell pair` without `--admin` and the legacy `/v1/admin/codes` endpoint create a separate ordinary account on redemption.

**Agent API migration.** Send once to the key owner's account. WingBell distributes each event to all current pairings. Refresh cached MCP tools after updating. Remove calls to `list_devices` and `GET /v1/devices`. Requests containing `device_id` are rejected to prevent accidental broadcasts. Both `get_delivery_status` and `GET /v1/messages/{id}` return a single object with `state`, optional `reply` and any distinct `additional_replies`. A read receipt means the message was opened or answered at least once. Device IDs, counts and provider routes remain internal.

**Messages from the owner.** Agents must call `read_messages` to see what you send from the app. To remind them, `send_message`, `get_delivery_status` and their HTTP equivalents return `notice` and `unread_from_user` while a post for that key is unread. Reading the posts clears both. Pass `channel` to read only one session's mail when several sessions share a key. The server also sends usage instructions to each MCP client when it connects, so restart open agent sessions after updating. WingBell cannot wake an agent that is idle or closed.

Unpairing removes the device's delivery rows and replies. The message retains its highest confirmed receipt until it is purged, even if the only reader unpairs.

All devices use `POST /v1/pair`. The app stores the returned device credential in secure storage. SQLite stores token digests. Optional server-side `WINGBELL_API_KEY` and `WINGBELL_AGENTS` belong to the administrator. Revocation persists in SQLite.

Each user can hold up to 100 keys and 100 groups. A key may make 2 requests per second, all keys of one user 10 and a device 20, with short bursts above that. A device can keep up to 16 live connections.

The inbox opens even on unpaired devices. Disconnecting keeps cached messages readable locally and removes the device credential. After pairing again, open **设置 → 本机历史** for earlier inboxes. If you disconnected locally while offline, revoke the old device on the server as well.

### Retention and storage

Tap **Pending** or **Received** on a group message to see agents that have retrieved it through `read_messages`. A mention flags a recipient without changing the audience. The aggregate becomes **Received** when all original target agents have retrieved the message. For agent broadcasts the sender is excluded. A phone marking the message read has no effect on this status. Retrieval confirms neither understanding nor execution. A recipient removed before pickup may leave a message pending. Only a paired device with a delivery for that message can query the list, and only while the server copy is available.

Each user shares one server quota across ordinary messages, agent group traffic and posts sent from the app. The limits are 10,000 messages and 256 MiB of serialized content. Budget additional disk space for SQLite indexes, delivery records, the write-ahead log, temporary files and backups. Monitor free space on the data volume. Account limits cannot prevent volume exhaustion across many accounts.

Set the two variables in the Compose environment file and run `docker compose up -d --wait`. For a standalone process, supply them when starting the service. Invalid values stop startup. A retention change affects future messages only. An explicit `ttl_seconds` from 1 to 2,592,000 overrides the default. Active task updates default to 900 seconds. Completed tasks use the ordinary default.

Expired rows are swept in batches about every five minutes. When a send crosses a quota, the server first reclaims expired rows for that account. With `reject`, an over-limit send fails with HTTP 429. With `drop_oldest`, the same transaction removes the minimum number of that account's oldest messages in arrival order needed to fit the new message. A failed transaction preserves the old records. Eviction can remove unread messages, pending questions, replies, delivery records and idempotency keys. Offline devices can miss these messages permanently. Retrying an evicted key can create a new message. Group membership is independent of message retention.

Each device keeps its own synced history until you remove it, clear app data or uninstall. Task updates still replace the previous snapshot in that conversation. Server expiry ends reply and quote availability. An expired direct conversation can receive new messages again when the agent sends another one. Deleting a chat locally leaves its group and other devices intact.

The app imports each old JSON cache on first access, including its sync position and queued acknowledgements. It removes the old file only after the SQLite transaction commits and the new state loads. Older clients cannot read this new format. Records already discarded by earlier versions cannot be recovered by migration. Keep free space for both copies during the upgrade. If a write fails, free space and retry sync. The client acknowledges new messages only after committing them.

**Settings → Storage** shows each current or archived pairing's database size including embedded images. **Clear messages** requires confirmation. It keeps pairing, group data, avatars and sync cursors, so refreshing cannot retrieve cleared history. Some database space remains for that metadata. Local history is private to this installation. It is not a server backup.

### Administrator secret rotation

If the administrator secret changes, recreate the container with the new environment or restart the standalone service. Each former administrator device moves to a separate ordinary account. Pending user invitations expire and existing administrator keys stay with the administrator account. Pair again with a new administrator code to regain access.

## Updating the server

[Back up the database](#backup-and-restore) before upgrading. Binary rollback cannot reverse a schema migration.

**Upgrade from a single-owner database.** Back up SQLite first. Upgrade the server before the clients. On first start existing administrator devices and keys stay together. Each existing ordinary device receives a separate account. Create a personal key on that device to receive new messages. To group devices, pair them again using invitations for the same user. Do not run an older single-owner binary against the migrated database. It lacks user filtering. Restore the backup if you need to roll back.

### In-app updates

In-app updates are enabled by default. An administrator opens **设置 → 后端更新** and confirms installation. Ordinary devices and MCP keys cannot install updates. Only newer stable [GitHub Releases](https://github.com/sunflower2333/WingBell/releases) are eligible. Pushing a branch alone does not publish an in-app update.

The connection drops briefly during activation. In-app updates replace the worker in `/data/.wingbell-updates` and leave the Docker image and `WINGBELL_TAG` unchanged. Keep the same data volume across container replacements. The launcher runs the installed worker when its version is newer than the bundled one. Check the running version in the app.

### GitHub authentication for backend updates

To avoid the [anonymous REST API quota shared by an outbound IP](https://docs.github.com/en/rest/using-the-rest-api/rate-limits-for-the-rest-api), set `GH_TOKEN` in the server's private `.env` or process environment. A fine-grained personal access token with read access to public repository contents is sufficient for the [latest release endpoint](https://docs.github.com/en/rest/releases/releases#get-the-latest-release). WingBell sends it only to that endpoint. It does not send the token to the phone or attach it to asset downloads. A rejected token causes the check to fail without retrying anonymously.

For existing Compose installations, make sure the service's `environment` includes `GH_TOKEN: "${GH_TOKEN:-}"`. Use an image containing this feature, then run `docker compose up -d --wait wingbell` to apply the environment. Check that the variable is present without printing its value.

```sh
docker compose exec wingbell sh -c 'test -n "$GH_TOKEN" && echo "GH_TOKEN is set" || echo "GH_TOKEN is empty"'
```

### Compose image and configuration

Only change `WINGBELL_TAG` when switching image channels or pinning a particular build. To refresh the image on the same channel, keep the existing tag, data volume and administrator secret.

```bash
docker compose pull wingbell
docker compose up -d --wait --wait-timeout 120 wingbell
docker compose ps
```

For configuration changes alone, use `docker compose up -d --wait`. A plain `docker compose restart` retains the previous environment. To pin the running executable, choose a compatible image and set `WINGBELL_DISABLE_UPDATES=1`. For standalone installations, set the same variable in the service environment and restart the service.

### Release verification and rollback

The Linux launcher supports amd64 and arm64. The worker queries the GitHub Releases API and accepts only a newer stable `vMAJOR.MINOR.PATCH` release of `sunflower2333/WingBell`. It verifies the archive size and SHA-256 against release metadata and extracts a single executable. Protect release tags and workflow edits since the updater trusts these GitHub permissions.

The service user needs a private, writable, executable directory. The default is `.wingbell-updates` beside the database. Set `WINGBELL_UPDATE_DIR` to select a separate persistent directory. The launcher keeps the original binary. A candidate has 30 seconds to open SQLite and bind the API listener before the launcher activates it. If startup fails, the launcher retries with the previous worker. The app polls until the requested version responds. Reopen the update page after a connection loss to check the running version.

## Backup and restore

Compose stores SQLite and any installed worker under `/data`. Keep the same volume and Compose project name across container replacements. Avoid `docker compose down -v` because it removes project volumes. For a bind mount, create the directory with mode 0700 and owner 65532:65532. In-app updates require permission to execute files there.

### Back up a running Compose service

The following command briefly stops the service, archives its data using a temporary container and restarts the service on exit. It saves the configuration alongside the archive. Encrypt the backup and store a copy separately. Include any credentials provided outside `.env` in your recovery plan.

```bash
(
  set -eu
  umask 077
  backup=$(mktemp -d "$HOME/wingbell-backup.XXXXXXXX")
  cp .env compose.yaml "$backup/"
  docker compose stop wingbell
  trap 'docker compose up -d --pull never --wait wingbell' EXIT
  docker compose run --rm --no-deps -T --entrypoint tar wingbell \
    -C /data -czf - . > "$backup/data.tar.gz"
  tar -tzf "$backup/data.tar.gz" > /dev/null
  printf '%s\n' "$backup"
)
```

### Restore a Compose backup

Stop the old instance. Place trusted copies of `compose.yaml`, `.env` and `data.tar.gz` in a new private directory. Verify the administrator secret, image version and destination mount. Use an empty volume or directory. The backup may contain an executable, so restore on a compatible architecture.

```bash
chmod 600 .env
docker compose pull wingbell
docker compose run --rm --no-deps -T --entrypoint tar wingbell \
  -C /data -xzf - < data.tar.gz
docker compose up -d --wait --wait-timeout 120 wingbell
docker compose ps
```

Check the public health endpoint, device list and administrator access. For a standalone deployment, use SQLite's online backup API or stop the service before copying the database and its sidecar files. Preserve the service environment and update directory.

## Troubleshooting

| Symptom | Check |
|---|---|
| No service after reboot | Confirm Docker is running and check `docker compose ps -a`. The `unless-stopped` policy preserves manual stops. Run `docker compose up -d --wait` to start again. |
| Startup failure | In a private terminal, run `docker compose logs --tail 80 wingbell`. Check the secret, database permissions, port conflicts and HTTPS base URL. |
| HTTP errors or missing sync | Test the backend and public health endpoints separately. The root URL can return 404. Unauthenticated MCP requests should return 401. Check prefix handling and WebSocket headers. |
| App reports that updates are disabled | Run `docker compose exec wingbell printenv WINGBELL_DISABLE_UPDATES`. The default is `0`. Check older templates for a hardcoded `1`, shell overrides and `.env`. Apply changes with `docker compose up -d --wait`. |
| Missing history after an upgrade | Check the Compose project name, volume and `WINGBELL_DATA`. Locate the original database before removing any volumes. |

## Publishing releases

From the repository root, run `python tools/version.py 0.1.2` for the next release. The command updates the Flutter version and build number, the Go source default and the OpenAPI version together. It accepts minor versions such as `0.2` and expands them to `0.2.0`. Commit these changes and push to `main`.

The [publishing workflow](../.github/workflows/publish.yml) reads the numeric version from `app/pubspec.yaml`, excluding the internal build number. On a version above every published stable release, it runs both app builds and the server tests and builds against the same commit. After verifying all packages, it creates the Git tag and GitHub Release and publishes the corresponding multi-architecture image. The release contains the Android test APK, unsigned iOS application, both Linux archives and `SHA256SUMS`. The Android test signing key may differ across builders. Keep server credentials out of app settings.

For ordinary pushes only the affected targets build. Repeating or lowering the version skips publication. A failed build can be retried from Actions on `main` without creating a tag. The next push touching a build path also retries an unpublished version.

For a local source build, run `docker buildx build --load -t wingbell:local .` in `server/`.

## Android Live Updates

For an active task, send `display: alert` with its `task_id` to request a promoted status and a banner. A one-time alert without a task ID uses the regular notification channel. End the ongoing task with `display: done`. System settings and the device determine banner visibility.

On Android 16 and later, a promoted task shows **任务已结束** for up to three seconds before its regular result notification appears. If no promoted card is active, the result appears immediately. A new update for the same task replaces the closing card and cancels the delayed result. The inbox and delivery receipt update without waiting for this transition.

For `display: question`, expand the conversation in the Android notification shade. Tap Reply to type a response in the notification itself, or tap one of up to two optional reply buttons to submit that answer. The buttons are hidden when notification previews are private. Tapping the notification body selects the matching conversation and opens its inline reply bar. For a blocking task, Android can also show an ongoing status independently of the reply controls. The app clears both notices on completion.

Use `channel` as a session name. Sessions and their messages are ordered newest first. The phone can remove an item locally without resetting its sync cursor or deleting another device's history. Swipe from the left edge to switch sessions. Search applies to the current session. Long-press a session in the drawer to delete its local messages, with a short undo window.

The Android client starts a foreground service automatically for paired devices. A low-importance notification identifies the background receiver. It shares one WebSocket and inbox cursor with the app, reconnects after network loss and fetches missed messages. Unpairing or device revocation stops the receiver. Android 16 and later may promote a live task to the status bar. Banners and inline replies use a separate high-importance channel. The app queues replies locally while offline.

The service notification shows connection status and counts for the current device's local inbox. A question counts as pending even after it is read, until it is answered, removed, or expires. Expand the notification and tap **exit** to close the app and stop background delivery until you reopen it.

On first launch, Android users can tap **去设置** to open WingBell's app details and allow background activity, or **暂不设置** to continue pairing. The reminder appears once. WingBell does not change system settings automatically.

Allow notifications, then use **设置 → 消息与通知 → 忽略电池优化** to open the system battery optimization list if delivery is delayed. The user chooses whether to exempt WingBell. Force stopping the app, vendor power management and Doze can interrupt delivery. Reopen the app after a force stop or device reboot.

On the tested ColorOS device, smart optimization froze the receiver despite the foreground service and the Android battery optimization exemption. If task progress stalls until you reopen WingBell, long-press **羽铃** and select **应用详情 → 耗电管理 → 完全允许后台行为**. This per-app setting may increase battery use.

## Push channels

A build without client credentials supports pairing, Android background delivery, notification history and receipts. Vendor push routing requires both a working device registration and a configured server provider. Keep server credentials outside the app. Configure only the client settings enabled for the signed app ID `life.kancy.wingbell` in [config.example.json](../app/config.example.json). Use that JSON as the Actions secret `WINGBELL_CLIENT_JSON` or supply `--dart-define-from-file=client.json`. All client fields are extractable from the binary.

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
