# Operating WingBell

Use one server process per database for one trusted owner. Each paired device belongs to this owner. Agents can target any paired device but can only query the status of their own messages. Run as an unprivileged Linux user. Keep the database directory private. It contains message bodies, provider tokens and hashed device keys. The mobile app stores its credential in secure storage and up to 300 messages in its application-private directory. This is not end-to-end encryption.

## Run and pair

Extract the matching Linux archive. Generate a random key on the server, store it with your secret manager and set the same value on the Agent host. Do not put the key in chat, shell history or the repository.

```sh
umask 077
export WINGBELL_DB="$HOME/wingbell.db"
export WINGBELL_API_KEY="$(openssl rand -hex 32)"
./wingbell serve
```

For a persistent installation, load stable values from a private environment file before starting the service. Alternatively set `WINGBELL_AGENTS` to a JSON object mapping agent names to distinct 32-byte random keys encoded as hex. The optional single key maps to `default`. Remove a key and restart to revoke it. The default listen address is `127.0.0.1:8787`. Set `WINGBELL_LISTEN` to another loopback IP and port if needed. Put a TLS reverse proxy on the same host in front of all paths. Preserve Authorization and WebSocket upgrades. For example, a Caddyfile can contain

```caddy
push.example.com {
    reverse_proxy 127.0.0.1:8787
}
```

In a second terminal with the same database path run

```sh
WINGBELL_DB="$HOME/wingbell.db" ./wingbell pair https://push.example.com
```

Scan the one-use QR in the app or enter the HTTPS origin and code manually within ten minutes. Check the host before confirming. Use `wingbell devices` and `wingbell revoke DEVICE_ID` against the same database to manage devices. For recovery after reboot run `wingbell serve` under a process supervisor. Back up SQLite with its online backup API or stop the service before copying.

## Android Live Updates

For an active task, send `display: alert` with its `task_id` to request a promoted status and a banner. A one-time alert without a task ID uses the regular notification channel. End the ongoing task with `display: done`. System settings and the device determine banner visibility.

For `display: question`, expand the conversation in the Android notification shade. Tap Reply to type a response in the notification itself, or tap one of up to two optional reply buttons to submit that answer. The buttons are hidden when notification previews are private. Tapping the message body opens the in-app composer instead. For a blocking task, Android can also show an ongoing status independently of the reply controls. The app clears both notices on completion.

Use `channel` as a session name. Sessions and their messages are ordered newest first. The phone can remove an item locally without resetting its sync cursor or deleting another device's history. Swipe from the left edge to switch sessions. Search applies to the current session.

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

For mobile builds, set individual client variables named in `app/config.example.json` as GitHub Actions secrets or in the local build environment. From `app`, run `dart tool/client_settings.dart` then `flutter build apk --dart-define-from-file=client.json`. Explicit SDK variables override the legacy `WINGBELL_CLIENT_JSON`. Only allowlisted client values enter the APK. To install alongside a differently signed build for local UI tests, run `./gradlew -PwingbellPreview=true :app:assembleRelease` from `app/android`. The preview package suffix changes vendor registration eligibility.

Use mainland OEM credentials for the included mainland endpoints. Register channels and approve categories with each provider where required. Android notification channels are `wingbell_normal`, `wingbell_high` and `wingbell_urgent`. Allow notifications and check the registered routes under device settings. Firmware, signatures and vendor eligibility affect registration. For iOS enable Push Notifications, configure APNs in Firebase, select the correct entitlement environment and sign the app with a matching provisioning profile. The CI iOS artifact is an unsigned device build. CI uses a test signing key for Android by default. Different keys require uninstalling and pairing again. Use a stable signing key for provider testing.

## Delivery semantics

The service writes a message and its target list in one transaction. A connected client gets a WebSocket sync hint. A receipt before the four-second grace period prevents a redundant provider alert. A definite rejection can fall back to FCM. Throttled jobs retry with backoff. An ambiguous network response is recorded as unknown to avoid an immediate duplicate on a second route. Providers can duplicate notifications after a crash. Devices merge by numeric message ID. A provider's acceptance does not prove delivery. Messages expire after seven days by default and at most thirty days. Expired messages and their idempotency keys are periodically purged. Privacy mode sends generic notification text to the provider. It does not hide the message from the self-hosted server.
