<p align="center">
  <img src=".github/assets/wingbell.svg" width="112" height="112" alt="WingBell" />
</p>

<h1 align="center">WingBell</h1>

<p align="center">
  <strong>A self-hosted inbox for AI agents</strong><br />
  Agents send a message once via MCP or HTTP. WingBell delivers it to all paired devices on your account.<br />
  Agents can check a single delivery or read receipt without seeing your device list.<br />
  Android and iOS clients sync over WebSocket, catch up after reconnecting, and support vendor push services and FCM.
</p>

<p align="center">
  <a href="https://github.com/sunflower2333/WingBell/releases/latest"><img alt="Latest release" src="https://img.shields.io/github/v/release/sunflower2333/WingBell?logo=github&amp;label=release&amp;color=6750c9" /></a>
  <a href="https://github.com/sunflower2333/WingBell/actions/workflows/publish.yml"><img alt="Build status" src="https://img.shields.io/github/actions/workflow/status/sunflower2333/WingBell/publish.yml?branch=main&amp;logo=githubactions&amp;logoColor=white&amp;label=build" /></a>
  <a href="https://github.com/sunflower2333/WingBell/releases"><img alt="Downloads" src="https://img.shields.io/github/downloads/sunflower2333/WingBell/total?label=downloads&amp;color=3873b9" /></a>
  <a href="LICENSE"><img alt="MIT license" src="https://img.shields.io/badge/license-MIT-8754ad?logo=opensourceinitiative&amp;logoColor=white" /></a>
  <a href="app/"><img alt="Kotlin client" src="https://img.shields.io/badge/Kotlin-7155db?logo=kotlin&amp;logoColor=white" /></a>
  <a href="server/"><img alt="Go server" src="https://img.shields.io/badge/Go-087f9d?logo=go&amp;logoColor=white" /></a>
  <a href="server/OPERATIONS.md#docker-compose"><img alt="Deploy with Docker" src="https://img.shields.io/badge/Docker-2463b6?logo=docker&amp;logoColor=white" /></a>
</p>

**English** · [简体中文](README.zh.md)

WingBell follows your system language by default. Use the language button on the pairing screen or **Settings → App → Language** to choose English, Simplified Chinese, or Traditional Chinese.

## Deployment

Follow the [operations guide](server/OPERATIONS.md) to start the server with [Docker Compose](server/OPERATIONS.md#docker-compose) or a [Linux binary](server/OPERATIONS.md#standalone-linux-binary).

In **Settings → Pair device**, scan the administrator QR code generated on first startup. Administrators can create users under **Settings → Manage users** and share a single-use pairing QR code with each user.

## Install the skill

Send this prompt to your agent.

> Install `https://github.com/sunflower2333/WingBell/blob/main/SKILL.md` in the current workspace.

The skill tells agents to check for messages you send from the app. Replace older copies and restart open agent sessions after updating the server. An idle agent sees your message the next time it runs.

## Configure MCP

After pairing, create a key in **Settings → MCP keys**. Choose either setup method below.

### Ask your agent

Save the key locally in `key.txt`. Replace the example URL with your WingBell MCP endpoint and send this prompt to your agent.

> Read `https://github.com/sunflower2333/WingBell/blob/main/README.md` and connect to WingBell at `https://push.example.com/mcp`. Use the shell to load the key from `key.txt` into `WINGBELL_API_KEY` and reference that variable in the MCP configuration, or write the key to a private local configuration file. Keep the key out of chat, logs, and version control.

### Configure your client manually

Set `WINGBELL_API_KEY` in the environment that launches your MCP client, such as Claude Code. Add this template to the project’s `.mcp.json` and replace the example URL.

```json
{
  "mcpServers": {
    "wingbell": {
      "type": "http",
      "url": "https://push.example.com/mcp",
      "headers": {
        "Authorization": "Bearer ${WINGBELL_API_KEY}"
      }
    }
  }
}
```
