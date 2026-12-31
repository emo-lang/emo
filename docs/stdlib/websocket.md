# The `websocket` package

The two WebSocket halves (RFC 6455) in pure Emo on top of `net`: the
client dials with `connect`, the server takes an accepted connection
with `accept`, and both sides meet on one `Websocket` whose unit of
exchange is one text message. Frames are the transport's business and
stay under this roof — the client masks what she sends and refuses
masked frames on the way in, the server mirrors both rules, pings are
answered with their own payload, unsolicited pongs are skipped, a
close frame is answered and ends the message stream, and a message the
peer fragmented across frames is joined before `recv_message` answers.

Targets: `["c"]` (it builds on `net`, `base64`,
`crypto` for the handshake's SHA-1, and `rand` for the frame masks).
Reference: [`docs/stdlib/websocket.md`](websocket.md) · Demos:
`examples/websocket_demo` · `examples/wss_roundtrip`.

## Using the package

`import "websocket"`, with the package and its transitive deps pinned
in your manifest:

```emo
deps {
  "net" = "0.1.0"
  "websocket" = "0.1.0"
}
```

## Dialling and taking

```emo
websocket.connect(host, port, path, timeout)          // (R, Websocket) — verifies the accept
websocket.connect_url(url, timeout)                   // (R, Websocket) — ws:// and wss:// URLs
websocket.accept(conn)                                // (R, Websocket) — the server's door
```

`connect` dials over TCP, sends the upgrade, and verifies the accept
header against the key it sent — the RFC's proof that the peer speaks
this protocol, checked before the first frame moves. The path must
start with `/` (a caller's mistake otherwise, and it raises). `accept`
reads the upgrade request and refuses it unless it asks for the
upgrade, names version 13, and carries the key; then it answers `101`
with the accept derived from that key and hands back the server's
side. The timeout bounds the connect and each later exchange (net's
per-operation deadline); `0.0` waits indefinitely.

`connect_url` takes one URL instead, such as
`"wss://ws.okx.com:8443/ws/v5/public"`:

- `wss://` dials TLS verified against the system trust store with the
  URL's host as the server name (so `net`'s rule applies: an IP
  literal cannot be verified by name); `ws://` dials plain TCP.
- The default port is `443` for `wss` and `80` for `ws`; an explicit
  `:port` overrides it. The path defaults to `/` and keeps any query
  string (`wss://host?a=1` knocks on `/?a=1`).
- On the wire the `Host` header omits a default port and includes a
  non-default one. URL mistakes — another scheme, a missing host, a
  non-numeric or out-of-range port, a `#fragment` — answer
  `(R.error, reason)` rather than raising, with `websocket:` reasons.

### Through an HTTP proxy

```emo
websocket.with_proxy(host, port)                       // Client — HTTP CONNECT route
client.with_proxy(host, port)                          // Client — a new route
client.connect_url(url, timeout)                       // (R, Websocket)
client.connect(host, port, path, timeout)              // (R, Websocket)
```

Mirrors `http.with_proxy`: `with_proxy` names a bare proxy host and
port (no `http://` scheme, e.g. `websocket.with_proxy("127.0.0.1", 7892)`)
and answers a `Client`; `connect_url` on it opens an HTTP `CONNECT`
tunnel to the target through that proxy before speaking WebSocket, so
an endpoint that resets a direct connection (or is only reachable
through the proxy) dials through the tunnel instead. Both `ws://` and
`wss://` URLs tunnel by `CONNECT`; for `wss://` TLS starts *inside* the
tunnel with `net.tls_wrap`, verified against the system trust store
with the target host as its server name — the proxy sees the CONNECT
authority, never the upgrade headers or frames. `connect` on the same
client tunnels plain TCP `host`/`port`/`path` (its path rule still
raises); a `Client` method never changes its receiver.

An empty proxy host, a host carrying `://`, a port outside `1..65535`,
a non-2xx answer to `CONNECT`, or a refused TLS wrap each return
`(R.error, reason)` (the plain socket closed first on a tunnel or wrap
failure) — never a raise.

## The message surface

```emo
ws.send_text(data)     // (R, Websocket) — one text message out
ws.recv_message()      // (R, String) — the next message in, fragments joined
ws.set_timeout(seconds) // per-operation deadline from here on
ws.close()             // (R, Websocket) — one close frame, then the socket
```

`recv_message` handles the control frames it meets along the way: a
ping is answered with its own payload, an unsolicited pong is skipped,
and a close frame is answered, the socket closed, and the end named in
the reason. After the peer's close has been read, `close` answers with
the socket's own refusal — the same end, read twice. Binary frames are
refused: every protocol this package serves speaks text.

## Errors

The standard library's three-way split. A refused handshake, a bare
frame where a masked one was required, an exceeded deadline, a peer
gone — each is the value `(R.error, reason)` with the reason stating
exactly what failed, under the `websocket:` prefix for the reasons the
package finds itself and the net reasons for the transport's own. A
caller's mistake on `connect` — a path without the leading `/` —
raises; malformed URLs on `connect_url` return `(R.error, reason)`.

## Example

One program, both halves, on loopback — the shape
`examples/websocket_demo` pins byte for byte:

```emo
const (R.ok, listener) = net.listen("127.0.0.1", 0)
do echo_serve(listener)                  // accept, then echo until the peer closes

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

## Limitations

- One target: `c`, the same gate `net` rides.
- Text frames only. A binary frame is refused by name.
- No extensions, no permessage-deflate, no subprotocols.
- A peer that fragments a message into more than 4096 pieces is
  refused rather than ridden.
- The handshake walks at most 200 header lines in either direction.
