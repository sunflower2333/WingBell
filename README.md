# 羽铃

羽铃是一款自托管的 AI 消息收件箱。Agent 通过 MCP 或 HTTP 发送消息，Android 和 iOS 客户端通过 WebSocket 实时同步、离线补收。配置推送凭据后，服务会根据设备注册结果选择厂商通道或 FCM。

## MCP 配置

按[运维指南](server/OPERATIONS.md)使用 [Docker Compose](server/OPERATIONS.md#docker-compose) 或 [Linux 二进制文件](server/OPERATIONS.md#standalone-linux-binary)启动服务。在「设置 → 配对设备」扫描首次启动时的管理员二维码。管理员可在「设置 → 用户管理」创建用户，并向对方发送一次性配对二维码。

配对后，每位用户都能在「设置 → MCP 密钥管理」创建自己的密钥。消息只会发送到该用户的设备。

将密钥保存到 Agent 的环境变量 `WINGBELL_API_KEY`。将以下模板放入 Claude Code 的 `.mcp.json`，替换服务地址。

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
