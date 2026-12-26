<p align="center">
  <img src=".github/assets/wingbell.svg" width="112" height="112" alt="羽铃" />
</p>

<h1 align="center">羽铃</h1>

<p align="center">
  <strong>自托管的 AI 消息收件箱</strong><br />
  Agent 通过 MCP 或 HTTP 发送一次，后端分发到该账号的所有已配对设备。<br />
  任一设备收到或已读，Agent 就能查到一条账号回执，无法查看设备列表。<br />
  Android 和 iOS 客户端通过 WebSocket 同步，断线重连后自动补收消息，支持厂商推送和 FCM。
</p>

<p align="center">
  <a href="https://github.com/sunflower2333/WingBell/releases/latest"><img alt="最新版本" src="https://img.shields.io/github/v/release/sunflower2333/WingBell?logo=github&amp;label=release&amp;color=6750c9" /></a>
  <a href="https://github.com/sunflower2333/WingBell/actions/workflows/publish.yml"><img alt="构建状态" src="https://img.shields.io/github/actions/workflow/status/sunflower2333/WingBell/publish.yml?branch=main&amp;logo=githubactions&amp;logoColor=white&amp;label=build" /></a>
  <a href="https://github.com/sunflower2333/WingBell/releases"><img alt="累计下载量" src="https://img.shields.io/github/downloads/sunflower2333/WingBell/total?label=downloads&amp;color=3873b9" /></a>
  <a href="LICENSE"><img alt="MIT 许可证" src="https://img.shields.io/badge/license-MIT-8754ad?logo=opensourceinitiative&amp;logoColor=white" /></a>
  <a href="app/"><img alt="Kotlin 客户端" src="https://img.shields.io/badge/Kotlin-7155db?logo=kotlin&amp;logoColor=white" /></a>
  <a href="server/"><img alt="Go 服务端" src="https://img.shields.io/badge/Go-087f9d?logo=go&amp;logoColor=white" /></a>
  <a href="server/OPERATIONS.md#docker-compose"><img alt="Docker 部署" src="https://img.shields.io/badge/Docker-2463b6?logo=docker&amp;logoColor=white" /></a>
</p>

[English](README.md) · **简体中文**

羽铃默认跟随系统语言。首次打开时可通过配对引导页的语言按钮切换英语、简体中文或繁体中文，之后可在「设置 → 应用 → 语言」中修改。

## 部署

按[运维指南](server/OPERATIONS.md)使用 [Docker Compose](server/OPERATIONS.md#docker-compose) 或 [Linux 二进制文件](server/OPERATIONS.md#standalone-linux-binary) 启动服务。

在「设置 → 配对设备」扫描服务首次启动时生成的管理员二维码。管理员可在「设置 → 用户管理」创建用户，并向对方发送一次性配对二维码。

## 安装 Skill

将这段话发给 Agent。

> 将 `https://github.com/sunflower2333/WingBell/blob/main/SKILL.md` 安装到当前工作区。

Skill 会要求 Agent 主动查看你在 App 中发送的消息。更新服务端后，请重新安装旧版 Skill，并重启已打开的 Agent 会话。空闲的 Agent 会在下次运行时看到消息。

## 配置 MCP

配对后，在「设置 → MCP 密钥管理」创建密钥。选择以下任一方式接入。

### 让 Agent 配置

将 MCP 密钥保存到本地的 `key.txt`。把示例地址换成你的羽铃 MCP 地址，再将这段话发给 Agent。

> 阅读 `https://github.com/sunflower2333/WingBell/blob/main/README.zh.md`，接入羽铃 MCP。服务地址是 `https://push.example.com/mcp`。请通过命令行将 `key.txt` 中的密钥注入环境变量 `WINGBELL_API_KEY` 并在 MCP 配置中引用，或将密钥写入本地私有配置。请勿将密钥输出到对话、日志或版本库。

### 手动配置

在启动 MCP 客户端（如 Claude Code）的环境中设置 `WINGBELL_API_KEY`。将以下模板放入项目的 `.mcp.json`，并替换示例地址。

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
