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
  <a href="app/"><img alt="Flutter 客户端" src="https://img.shields.io/badge/Flutter-1769aa?logo=flutter&amp;logoColor=white" /></a>
  <a href="server/"><img alt="Go 服务端" src="https://img.shields.io/badge/Go-087f9d?logo=go&amp;logoColor=white" /></a>
  <a href="server/OPERATIONS.md#docker-compose"><img alt="Docker 部署" src="https://img.shields.io/badge/Docker-2463b6?logo=docker&amp;logoColor=white" /></a>
</p>

## 部署

按[运维指南](server/OPERATIONS.md)使用 [Docker Compose](server/OPERATIONS.md#docker-compose) 或 [Linux 二进制文件](server/OPERATIONS.md#standalone-linux-binary)启动服务。

在 App 的「设置 → 配对设备」扫描首次启动时生成的管理员二维码。管理员可在「设置 → 用户管理」创建用户，并向对方发送一次性配对二维码。

## SKILL 安装
将这段话发给 Agent：
> 安装`https://github.com/sunflower2333/WingBell/blob/main/SKILL.md`到当前工作区。

## MCP 配置
配对后，在「设置 → MCP 密钥管理」创建MCP密钥，接入MCP方式仍选其一：

1. **让 Agent 帮你接入**  
将 MCP 密钥保存到本地的 `key.txt`。把下面的示例地址换成**你的羽铃 MCP 地址**，然后将这段话发给 Agent。
> 阅读`https://github.com/sunflower2333/WingBell/blob/main/README.md`，接入羽铃 MCP，服务地址是 `https://push.example.com/mcp`。`key.txt` 中包含密钥，请不要直接读取或显示密钥内容，通过命令行将密钥注入环境变量 `WINGBELL_API_KEY` 并在 MCP 配置中引用，或通过命令行将密钥写入本地私有的 MCP 配置文件。

2. **手动配置 Harness**  
在启动的Harness（如Claude Code）的环境中设置 `WINGBELL_API_KEY`。将以下模板放入项目的 `.mcp.json`，并替换示例地址。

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
