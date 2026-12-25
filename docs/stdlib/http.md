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
http.get(url, params)                        // GET with query params; {} for none
http.post(url, body)                         // POST with a body
http.put(url, body)                          // PUT with a body
http.delete(url)                             // DELETE, no body
http.request(method, url, headers, body, timeout)
http.request_with(method, url, headers, body, timeout, tls_options)
http.with_proxy(proxy)                       // a Client bound to one proxy
http.with_timeout(seconds)                   // a Client whose short calls run on one budget
http.with_header(key, value)                 // a direct Client carrying a header
```

`http.get`'s full signature:

```emo
def get(url String, params Map[String, String]) (R, HttpResponse)
```

- `params` entries become the query string in map insertion order, each
  as `key=value`. A url without `?` gets `?`; a url with an existing query
  gets `&` unless it already ends in `?` or `&`; params are placed before
  any `#fragment` (a url with no path sends the query on `/?...`). An
  empty `{}` leaves `url` unchanged. Keys and
  values are form-encoded over UTF-8 (`A-Za-z0-9-._~` literal, space `+`,
  every other byte `%XX`).
- The `Client` method `client.get(url, params)` takes the same two
  arguments and keeps the client's headers, proxy, and timeout.

`http.request`'s full signature:

```emo
def request(method String, url String, headers Array[(String, String)], body String, timeout Float64) (R, HttpResponse)
```

- `headers` is an array of `(name, value)` tuples, appended after the
  built-in `Host`, `Content-Length`, and `Connection: close` lines.
- `timeout` is one budget for the whole request — the connect, the
  proxy tunnel, the request write, and the response read all draw from
  it. `0.0` (what the verb helpers use) waits indefinitely.
- `request` connects direct, always: a proxy the environment carries
  (`http_proxy` and friends) is never read, and a request goes where
  the url points unless the caller states a proxy. The proxy url
  is `http://host:port` (bare `host:port` works); an `https://` URL
  opens a `CONNECT` tunnel through it. A proxy exists only through
  `http.with_proxy`, the `Client` bound to one.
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
TLS leg, so the policy applies only to `https`.

```emo
import "http"

case http.get("http://127.0.0.1:8901/hello.txt", {}) {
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

The verb helpers and the general form are direct; the one proxy door is
`http.with_proxy`. It states the proxy once and answers a `Client` that
sends every request through it:

```emo
import "http"

const client = http.with_proxy("http://localhost:7892")

case client.get("https://example.com/", {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status) }
}

case client.post("https://example.com/submit", "hello") {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status) }
}
```

The call chains straight through, so a one-off request never names a
client: `http.with_proxy("http://localhost:7892").get(url, {})`. A client from
`with_proxy` is bound to its proxy: its calls are the package's six
request calls, and each goes through it — no environment lookup:

```emo
class Client {
  // fields: proxy String, timeout Float64, bound Bool, headers Array[(String, String)]
  def get(url String, params Map[String, String]) (R, HttpResponse)
  def post(url String, body String) (R, HttpResponse)
  def put(url String, body String) (R, HttpResponse)
  def delete(url String) (R, HttpResponse)
  def request(method String, url String, headers Array[(String, String)], body String, timeout Float64) (R, HttpResponse)
  def request_with(method String, url String, headers Array[(String, String)], body String, timeout Float64, tls_options net.TlsClientOptions) (R, HttpResponse)
  def with_timeout(seconds Float64) Client
  def with_header(key String, val String) Client
}
```

The proxy url follows the rules above — `http://host:port`, an `https://`
URL through a `CONNECT` tunnel — and a refused one is the error tuple on
each request, the same reason. The empty string is the error tuple too
(`http: a client from with_proxy needs a proxy url`): a client from
`with_proxy` stated a proxy, and a quiet fallback to direct would send
the request where the caller never pointed it.

## One timeout for many requests: `http.with_timeout`

The verb helpers and a client's four short calls carry no timeout
argument of their own; `with_timeout` states one for them, in seconds as
`Float64` — the unit `net`'s timeouts and `time`'s timing family take.
`http.with_timeout` answers a client that is the verb helpers on that
budget: its `get`, `post`, `put`, and `delete` give up once the budget is
spent, and every request it makes takes `request`'s route — direct,
never a proxy the environment names:

```emo
import "http"

const client = http.with_timeout(1.0)

case client.get("http://127.0.0.1:8901/hello.txt", {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status) }
}
```

The call chains straight through here as well:
`http.with_timeout(1.0).get(url, p)` is `http.get(url, p)` that gives up after
one second.

On a client, `with_timeout` answers a new client and leaves this one as
it is — the `with_*` shape `net`'s and `httpd`'s options take — and the
new client keeps the old one's route (`bound` travels with it), so a
bound client takes its budget the same way:

```emo
const client = http.with_proxy("http://localhost:7892").with_timeout(1.0)

case client.get("https://example.com/", {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status) }
}
```

A client straight from `with_proxy` carries `0.0`, the verb helpers' own
default, so its short calls wait indefinitely. `request` and
`request_with` name their timeout per call, and there the argument
decides, whatever the client carries.

## Headers for many requests: `with_header`

`with_header(key, value)` returns a new client carrying that header on
every request it makes — the four verb helpers, `request`, and
`request_with` — and leaves the original client unchanged. Chain calls
to attach several headers, or combine `with_header` with `with_proxy`
and `with_timeout`; the proxy route and timeout carry over:

```emo
import "http"

const client = http.with_header("Authorization", "Bearer token")
  .with_header("Accept", "application/json")
  .with_timeout(5.0)

case client.get("https://example.com/items", { "page": "2", "sort": "asc" }) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status) }
}
```

Header names match case-insensitively: setting the same name again (with
`with_header` or with the `headers` argument of `request` /
`request_with`) replaces the client's value rather than sending two
copies, and headers for different names are all sent. A header set on a
client is separate from the built-in `Host`, `Content-Length`, and
`Connection: close` lines, which are still added to every request.

## Limitations

- **Three targets.** The package declares `targets = ["ocaml", "c", "typescript"]`;
  resolution refuses it for wasm, BEAM, and riscv64 builds. On `c`, UDP
  and `net.resolve` stay refused (inherited from `net`), and names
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
