# The `http` Package

The standard library's HTTP client, written in pure Emo on top of the
`net` package. Direct style throughout: a request reads like any other
function call, and the scheduler parks the process underneath while the
socket is busy. Serving HTTP is the [`httpd`](httpd.md) package's
half of the wire. The package declares the `ocaml`, `c`, and
`typescript` targets (`targets = ["ocaml", "c", "typescript"]`);
dependency resolution refuses it on every other target. `https://` rides
`net`'s TLS on every one of them — ocaml-ssl on `ocaml`, `node:tls` on
`typescript`, the system OpenSSL/LibreSSL on `c` (see the `net`
package's coverage notes).

## Using the package

```emo
import "http"
```

The standard library ships with the compiler, but its packages are
versioned like any other: `import "http"` needs `"http" = "0.1.0"` in
the manifest's `deps` block; the `net` package it builds on comes
through `http`'s own manifest. The package declares the `ocaml`, `c`,
and `typescript` targets.

## Client

The verb helpers cover the common cases; the general form takes every knob
explicitly:

```emo
http.get(url)                                // GET, no body
http.post(url, body)                         // POST with a body
http.put(url, body)                          // PUT with a body
http.delete(url)                             // DELETE, no body
http.request(method, url, headers, body, timeout)
http.request_with(method, url, headers, body, timeout, tls_options)
http.request_via(proxy, method, url, headers, body, timeout)
http.request_with_via(proxy, method, url, headers, body, timeout, tls_options)
http.with_proxy(proxy)                       // a Client bound to one proxy
http.with_timeout(seconds)                   // a Client whose short calls run on one budget
```

`http.request`'s full signature:

```emo
def request(method String, url String, headers Array[(String, String)], body String, timeout Float64) (R, HttpResponse)
```

- `headers` is an array of `(name, value)` tuples, appended after the
  built-in `Host`, `Content-Length`, and `Connection: close` lines.
- `timeout` is one budget for the whole request — the connect, the
  proxy tunnel, the request write, and the response read all draw from
  it. `0.0` (what the verb helpers use) waits indefinitely.
- `request` takes the proxy from the environment: `https_proxy` for
  `https://` URLs and `http_proxy` for `http://`, falling back to
  `all_proxy` (each variable in lower- and upper-case), with `no_proxy`
  honoring `*`, domain suffixes, and `host:port` entries. The proxy url
  is `http://host:port` (bare `host:port` works); an `https://` URL
  opens a `CONNECT` tunnel through it. `request_via` states the proxy
  explicitly and skips the lookup; `""` forces a direct connection.
- The URL must carry an explicit `http://` or `https://` scheme;
  anything else is the error tuple, as is every transport failure the
  `net` package reports — match the pair, don't assume the response.
  `https://` URLs go through `net.tls_connect` — TLS with
  certificate verification on, per the `net` package's default. Default
  ports are 80 and 443; `host:port` overrides them.

Every success answers `(R.ok, resp)` with an `HttpResponse`:

```emo
class HttpResponse {
  // fields: status Int64, headers Array[(String, String)], body String
  def header(name String) String   // case-insensitive lookup; "" when absent
}
```

`http.request_with` is `http.request` plus the per-connection TLS
policy: `tls_options` is a `net.TlsClientOptions` from
`net.tls_client_options()` (`with_ca_file`, `with_client_certificate`,
`with_server_name`, `without_verification`), and an `https://` URL
connects through `net.tls_connect_with`. A plain `http://` URL has no
TLS leg, so the policy applies only to `https`. `http.request_with_via`
is the same pair with an explicit proxy.

```emo
import "http"

case http.get("http://127.0.0.1:8901/hello.txt") {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then {
    println(resp.status)                 // 200
    println(resp.header("content-type")) // text/plain
    println(resp.body)
  }
}
```

Redirects are never followed: a 3xx is a response like any other, and
following it (reading `resp.header("location")` and issuing the next
request) is the caller's explicit, visible move.

Each request opens one connection and closes it after the exchange — the
client always sends `Connection: close`, so there is no pooling to reason
about.

## One proxy for many requests: `http.with_proxy`

`request_via` states the proxy on every call. `http.with_proxy` states it
once and answers a `Client` that sends every request through it:

```emo
import "http"

const client = http.with_proxy("http://localhost:7892")

case client.get("https://example.com/") {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status) }
}

case client.post("https://example.com/submit", "hello") {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status) }
}
```

The call chains straight through, so a one-off request never names a
client: `http.with_proxy("http://localhost:7892").get(url)`. A client from
`with_proxy` is bound to its proxy: its calls are the package's six
request calls minus the leading proxy argument, and each takes
`request_via`'s route — no environment lookup:

```emo
class Client {
  // fields: proxy String, timeout Float64, bound Bool
  def get(url String) (R, HttpResponse)
  def post(url String, body String) (R, HttpResponse)
  def put(url String, body String) (R, HttpResponse)
  def delete(url String) (R, HttpResponse)
  def request(method String, url String, headers Array[(String, String)], body String, timeout Float64) (R, HttpResponse)
  def request_with(method String, url String, headers Array[(String, String)], body String, timeout Float64, tls_options net.TlsClientOptions) (R, HttpResponse)
  def with_timeout(seconds Float64) Client
}
```

The proxy url follows the rules above — `http://host:port`, an `https://`
URL through a `CONNECT` tunnel — and a proxy url `request_via` would
refuse is the error tuple on each request, the same reason. `""` is the
one difference: `request_via("")` is a direct connection, but a client
from `with_proxy` stated a proxy, so the empty string is the error tuple
(`http: a client from with_proxy needs a proxy url`) instead of a request
sent where the caller never pointed it.

## One timeout for many requests: `http.with_timeout`

The verb helpers and a client's four short calls carry no timeout
argument of their own; `with_timeout` states one for them, in seconds as
`Float64` — the unit `net`'s timeouts and `time`'s timing family take.
`http.with_timeout` answers a client that is the verb helpers on that
budget: its `get`, `post`, `put`, and `delete` give up once the budget is
spent, and every request it makes takes `request`'s route — the proxy
from the environment:

```emo
import "http"

const client = http.with_timeout(1.0)

case client.get("http://127.0.0.1:8901/hello.txt") {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status) }
}
```

The call chains straight through here as well:
`http.with_timeout(1.0).get(url)` is `http.get(url)` that gives up after
one second.

On a client, `with_timeout` answers a new client and leaves this one as
it is — the `with_*` shape `net`'s and `httpd`'s options take — and the
new client keeps the old one's route (`bound` travels with it), so a
bound client takes its budget the same way:

```emo
const client = http.with_proxy("http://localhost:7892").with_timeout(1.0)

case client.get("https://example.com/") {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status) }
}
```

A client straight from `with_proxy` carries `0.0`, the verb helpers' own
default, so its short calls wait indefinitely. `request` and
`request_with` name their timeout per call, and there the argument
decides, whatever the client carries.

## Limitations

- **Three targets.** The package declares `targets = ["ocaml", "c", "typescript"]`;
  resolution refuses it for wasm, BEAM, and riscv64 builds. On `c`, UDP
  and Unix-domain sockets stay refused (inherited from `net`), and names
  resolve to IPv4 addresses only; `https` works.
- **No connection pooling.** One TCP connection per request, closed after
  the exchange.
- **No redirect following.** 3xx responses are returned as-is.
- **Body framing.** A `Content-Length` body is read exactly; a
  `Transfer-Encoding: chunked` body has its framing decoded; a response
  with neither reads until the connection closes.
- **No header continuation or compression** — headers are read as flat
  `Name: value` lines, and chunked trailers are consumed but not
  exposed.
- **HTTP proxies only.** The proxy url must be `http://host:port`;
  SOCKS and TLS proxies, IPv6 proxy addresses, and credentials in the
  proxy url, are refused with a stated reason rather than silently
  ignored.
