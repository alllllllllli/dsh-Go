# dsh-Go Gateway Relay (`dsh-go-relay/1`)

Zero-knowledge blind WebSocket relay for dsh-Go gateways. Pure Node 22 ESM with zero external dependencies.

Full protocol and Cloudflare Worker Durable Object mapping: [`docs/design/gateway-relay.md`](../../docs/design/gateway-relay.md).

## Quick Start (Node 22+)

```bash
node bin/dsh-go-relay.js
# or with options / env:
RELAY_TOKEN=your-secret BASE_PATH=/relay PORT=8787 node bin/dsh-go-relay.js
```

Verify health:

```bash
curl -s http://127.0.0.1:8787/healthz
# {"ok":true,"protocol":"dsh-go-relay/1"}
```

## SakuraFrp / Relay 使用说明

SakuraFrp 只负责把公网连接转发到本机 Relay。Relay 仍负责 WebSocket
连接、主机身份校验和配对邀请。SakuraFrp 的登录密钥只填写在 SakuraFrp
官方客户端或管理面板中，不要写入 DSH GO 配置。

### 必须配置 `RELAY_TOKEN`

通过 SakuraFrp 对外提供 Relay 时，`RELAY_TOKEN` 是必填项。它同时保护
主机注册、拨号和配对邀请领取。不要使用示例值，也不要把令牌提交到代码库、
截图或日志中。

```bash
RELAY_TOKEN='<本机生成的随机令牌>' \
node bin/dsh-go-relay.js --sakura-frp
```

`--sakura-frp` 会让 Relay 只监听 `127.0.0.1`，默认端口是 `8787`，默认路径
是 `/relay`。SakuraFrp 隧道只需要指向这个本机端口。令牌需要在所有需要访问
该 Relay 的 DSH GO 客户端中填写同一份值。

### 创建 SakuraFrp 隧道

1. 在 SakuraFrp 中选择支持 TCP 或 HTTPS 的节点。
2. 将隧道目标指向 `127.0.0.1:8787`。如果使用 HTTPS 隧道，目标应指向能正确
   转发 WebSocket Upgrade 的本地 HTTPS 反向代理。
3. 使用 HTTPS 域名对外提供服务。客户端地址应使用 `https://` 或 `wss://`，
   不要把公网连接降级为明文 `ws://`。
4. 访问公网地址的 `/relay/healthz`，确认返回 `protocol: dsh-go-relay/1`。

### 在 DSH GO 客户端填写地址和令牌

在客户端的 **设备 → 加入另一台电脑** 对话框中填写：

- **中继地址**：SakuraFrp 暴露的 Relay 基础地址，例如
  `https://relay.example.com/relay`。客户端会自动使用对应的 WebSocket 地址。
- **中继访问令牌**：启动 Relay 时设置的同一份 `RELAY_TOKEN`。

点击配置或加入后，客户端会向 `POST /v1/join` 请求当前在线主机发布的配对邀请。
也可以直接粘贴已有的 `dshgo://pair` 链接。客户端会校验返回的 Relay 地址、主机
公钥和在线状态，然后再通过现有的 Noise 配对流程建立端到端加密连接。

### 一次性邀请的生命周期

主机只发布当前有效的一份配对邀请。邀请绑定主机公钥，最长有效期为 10 分钟，
主机离线、主动取消或邀请过期后立即失效。Relay 的匿名 `GET /v1/join` 只返回
能力描述，不返回配对密钥。只有带正确 `Authorization: Bearer <RELAY_TOKEN>`
的 `POST /v1/join` 才能领取当前邀请。

配对密钥最终由网关的 Noise 配对流程消费，Relay 不参与 Noise 握手，也不会把密钥
保存成长期账号凭证。不要把邀请链接或 `RELAY_TOKEN` 发到公共群组。多人同时请求时，
每个人都只能看到同一台在线主机当前发布的短期邀请，不能借此读取其他主机的邀请。

### `PUBLIC_URL` 与反向代理

Relay 位于 Nginx、Caddy、Cloudflare Tunnel 或 SakuraFrp HTTPS 域名之后时，建议显式
设置 `PUBLIC_URL`。它必须是客户端实际访问的 HTTPS 基础地址，并包含 `BASE_PATH`，
例如：

```bash
RELAY_TOKEN='<本机生成的随机令牌>' \
BASE_PATH=/relay \
PUBLIC_URL=https://relay.example.com/relay \
node bin/dsh-go-relay.js --sakura-frp
```

设置后，`/v1/join` 会用该地址生成 WebSocket 端点，并检查配对链接中的 Relay 地址。
Relay 不默认信任 `X-Forwarded-*` 请求头，避免客户端伪造公网地址。反向代理需要透传
WebSocket Upgrade，并把 `/relay/` 转发到本机 Relay 的 `/relay/`。

[SakuraFrp HTTPS 隧道文档](https://doc.natfrp.com/app/http.html) ·
[自动 HTTPS 文档](https://doc.natfrp.com/frpc/auto-https.html)

## Docker / Docker Compose


```bash
docker build -t dsh-go-gateway-relay .
docker run --rm -p 8787:8787 -e RELAY_TOKEN=your-secret dsh-go-gateway-relay
```

Or with Compose:

```bash
RELAY_TOKEN=your-secret docker compose up -d
```

## Environment Variables

| Variable | Default | Description |
|---|---|---|
| `HOST` | `0.0.0.0` | Listen address |
| `PORT` | `8787` | Listen port |
| `BASE_PATH` | `/` | Optional subpath prefix when mounted behind a reverse proxy (e.g. `/relay`) |
| `RELAY_TOKEN` | _(unset)_ | Shared secret for `register`, `dial`, and authenticated join discovery. Required when Relay is published through SakuraFrp. |
| `HEARTBEAT_MS` | `25000` | Server-to-host control heartbeat interval in milliseconds |
| `MAX_STREAMS_PER_HOST` | `64` | Pending + active stream cap per host `keyHash` |
| `MAX_TOTAL_STREAMS` | `1024` | Global pending + active stream cap |
| `STUN_URLS` | _(unset)_ | Optional comma-separated STUN URLs (`stun:` / `stuns:`) included in `registered` and `ready` `iceServers` |
| `TURN_URLS` | _(unset)_ | Optional comma-separated TURN URLs (`turn:` / `turns:`), paired with `TURN_SECRET` |
| `TURN_SECRET` | _(unset)_ | Optional coturn `use-auth-secret` static secret used to mint ephemeral HMAC-SHA1 credentials (never sent to clients) |
| `TURN_TTL_SEC` | `3600` | Ephemeral TURN credential lifetime in seconds (positive integer, clamped `60..86400`) |
| `PUBLIC_URL` | _(unset)_ | Explicit public HTTP(S) base URL used for join discovery and reverse-proxy address validation, including `BASE_PATH` when mounted below a subpath |

## Reverse Proxy Example (Nginx)

Terminate TLS at your reverse proxy (`wss://`), forward WebSocket upgrades, disable buffering, and keep long-lived timeouts:

```nginx
location /relay/ {
    proxy_pass http://127.0.0.1:8787/relay/;
    proxy_http_version 1.1;
    proxy_set_header Upgrade $http_upgrade;
    proxy_set_header Connection "upgrade";
    proxy_set_header Host $host;
    proxy_buffering off;
    proxy_read_timeout 3600s;
    proxy_send_timeout 3600s;
}
```

(Set `BASE_PATH=/relay` on the relay, or strip `/relay` in the proxy and leave `BASE_PATH=/`.)

When the public address differs from the direct `Host` header, set `PUBLIC_URL` to the
external HTTPS base URL, including the mounted path. Do not rely on client supplied
`X-Forwarded-*` headers.

## Cloudflare Workers + Durable Objects

A zero-dependency Cloudflare Workers + Durable Objects implementation (compatible with the Cloudflare Free plan via SQLite-backed DOs and WebSocket Hibernation) lives in [`cloudflare/`](./cloudflare/README.md).

## Tests

```bash
npm test
```
