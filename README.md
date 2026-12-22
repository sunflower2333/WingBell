# WingBell · 羽铃

WingBell 是自托管的 AI 消息收件箱。Agent 通过 MCP 或 HTTP 发送消息，Android 和 iOS 客户端通过 WebSocket 实时同步、离线补收。配置推送凭据后，服务会根据设备注册结果选择厂商通道或 FCM。

## MCP 配置

将以下模板放入 Claude Code 的 `.mcp.json`，替换服务地址，并在运行 Agent 的环境中设置 `WINGBELL_API_KEY`。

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
