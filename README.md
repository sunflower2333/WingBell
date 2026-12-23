# 羽铃

羽铃是一款自托管的 AI 消息收件箱。Agent 通过 MCP 或 HTTP 发送消息，Android 和 iOS 客户端通过 WebSocket 实时同步、离线补收。配置推送凭据后，服务会根据设备注册结果选择厂商通道或 FCM。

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
