# `websocket` 包

构建在 `net` 之上的纯 Emo WebSocket 双半(RFC 6455)：客户端用 `connect` 或 `connect_url`(`ws://` 与 `wss://`)拨号，服务端用 `accept` 接下一条已接受的连接，双方在同一个 `Websocket` 上会合，交换单位是一条文本消息。帧是传输层的事，留在这层屋顶之下——客户端发出前加掩码、收到带掩码的帧即拒绝，服务端对两条规矩各执一 mirrors;ping 用原载荷应答，不请自来的 pong 跳过，close 帧被应答并终结消息流;对端拆成多帧的消息在 `recv_message` 应答前先拼回整条。

目标：`["c"]`(构建在 `net`、`base64`、握手指纹用的 `crypto`、帧掩码用的 `rand` 之上)。参考：[`docs/zh-CN/stdlib/websocket.md`](websocket.md) · 示例：`examples/websocket_demo` · `examples/wss_roundtrip`。

## 引入

`import "websocket"`，manifest 里钉住包与其传递依赖：

```emo
deps {
  "net" = "0.1.0"
  "websocket" = "0.1.0"
}
```

## 拨号与接下

```emo
websocket.connect(host, port, path, timeout)          // (R, Websocket) —— 校验 accept
websocket.connect_url(url, timeout)                   // (R, Websocket) —— ws:// 与 wss:// URL
websocket.accept(conn)                                // (R, Websocket) —— 服务端门
```

`connect` 走 TCP 拨号、发出升级请求、并拿自己发出的 key 校验 accept 头——这是对端真讲这套协议的唯一证明，在第一帧上路之前就校验。path 必须以 `/` 开头(否则是调用方的错，直接 raise)。`accept` 读取升级请求，除非它确实请求升级、写明版本 13、并带上 key，否则拒绝;随后应答 `101`，accept 由这把 key 派生，交还服务端的这一侧。timeout 约束拨号与其后每一次交换(net 的每操作期限);`0.0` 表示无限等待。

`connect_url` 接收一个 URL，例如 `"wss://ws.okx.com:8443/ws/v5/public"`：

- `wss://` 走 TLS，按系统信任库校验证书、以 URL 的 host 为服务器名(`net` 的规则同样适用：IP 字面量无法按名验证)；`ws://` 走普通 TCP。
- 默认端口 `wss` 为 `443`、`ws` 为 `80`，显式 `:port` 覆盖默认值。path 默认为 `/`，并保留查询串(`wss://host?a=1` 请求 `/?a=1`)。
- 线上 `Host` 头对默认端口省略端口、对非默认端口带上端口。URL 写错——别的协议、空 host、非数字或超范围端口、`#fragment`——返回 `(R.error, reason)` 而不是 raise，reason 带 `websocket:` 前缀。

### 走 HTTP 代理

```emo
websocket.with_proxy(host, port)                       // Client —— HTTP CONNECT 路由
client.with_proxy(host, port)                          // Client —— 新路由
client.connect_url(url, timeout)                       // (R, Websocket)
client.connect(host, port, path, timeout)              // (R, Websocket)
```

与 `http.with_proxy` 一致：`with_proxy` 指定裸的代理主机和端口（不带 `http://` 前缀，例如 `websocket.with_proxy("127.0.0.1", 7892)`），返回一个 `Client`；在它上面调用 `connect_url` 会先通过代理与目标建立 HTTP `CONNECT` 隧道，再在隧道里完成 WebSocket 握手——直连被重置或只有代理可达的地址由此经隧道连上。`ws://` 和 `wss://` 都走 `CONNECT` 隧道；对 `wss://`，TLS 在隧道内部由 `net.tls_wrap` 建立，按系统信任库校验证书、以目标主机名为服务器名——代理只看得到 CONNECT 的 authority，看不到升级请求头或帧。同一 `Client` 上的 `connect` 也走隧道（其 path 不以 `/` 开头仍直接 raise）；`Client` 的 `with_*` 方法返回新值，不修改原值。

代理 host 为空、host 带 `://`、端口不在 `1..65535`、代理对 `CONNECT` 返回非 2xx、或隧道上 TLS 包装失败，都会返回 `(R.error, reason)`（隧道或包装失败时先关闭裸套接字），不会 raise。

## 消息面

```emo
ws.send_text(data)      // (R, Websocket) —— 一条文本消息出去
ws.recv_message()       // (R, String) —— 下一条进来,分片已拼回
ws.set_timeout(seconds) // 由此往后的每操作期限
ws.close()              // (R, Websocket) —— 一个 close 帧,然后关套接字
```

`recv_message` 顺路处理遇见的控制帧：ping 用原载荷应答，不请自来的 pong 跳过，close 帧被应答、套接字关闭、并在 reason 里点名这个终结。对端的 close 读过之后，`close` 应答的便是套接字自己的拒绝——同一个终结，读了两遍。二进制帧按名拒绝：这套包服务的协议都讲文本。

## 错误

标准库的三分法。被拒的握手、该带掩码却裸来的帧、超期的期限、离去的对端——每一个都是值 `(R.error, reason)`，reason 说出到底哪里坏了：包自己发现的原因带 `websocket:` 前缀，传输层的原因保留 net 原文。调用方在 `connect` 上的错——少了开头 `/` 的 path——直接 raise；`connect_url` 的 URL 格式错误返回 `(R.error, reason)`。

## 示例

一个程序，两半，回环打通——`examples/websocket_demo` 逐字节钉死的形状：

```emo
const (R.ok, listener) = net.listen("127.0.0.1", 0)
do echo_serve(listener)                  // accept,然后回声直到对端关闭

case websocket.connect("127.0.0.1", listener.port(), "/", 5.0) {
  (R.error, why) then { println("connect failed: ${why}") }
  (R.ok, ws)     then {
    case ws.send_text("hello 回环") {
      (R.error, why) then { println("send failed: ${why}") }
      (R.ok, _)      then {
        case ws.recv_message() {
          (R.error, why) then { println("recv failed: ${why}") }
          (R.ok, back)   then { println(back) }
        }
      }
    }
  }
}
```

## 限制

- 单目标：`c`，与 `net` 同一道闸。
- 只讲文本帧。二进制帧按名拒绝。
- 无扩展、无 permessage-deflate、无子协议。
- 对端把一条消息拆进超过 4096 个分片即拒绝，不硬骑。
- 握手两头各自至多走 200 行头。
