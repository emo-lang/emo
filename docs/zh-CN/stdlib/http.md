# `http` 包

标准库的 HTTP 客户端，用纯 Emo 写在 `net` 包之上。通篇直接风格：一次请求读起来就是普通函数调用，socket 忙碌时调度器在底层挂起进程。提供 HTTP 服务是 [`httpd`](httpd.md) 包的那半边。本包声明 `ocaml`、`c` 与 `typescript` 三个目标(`targets = ["ocaml", "c", "typescript"]`);依赖解析在其他一切目标上拒绝它。`https://` 在三者之上都走 `net` 的 TLS——`ocaml` 上是 ocaml-ssl，`typescript` 上是 `node:tls`，`c` 上是系统 OpenSSL/LibreSSL(覆盖面细节见 `net` 包文档)。

## 引入

```emo
import "http"
```

标准库随编译器一起发布，但它的包和其他依赖一样带版本：`import "http"` 需要在 manifest 的 `deps` 块里钉上 `"http" = "0.1.0"`;它依赖的 `net` 由 `http` 自己的 manifest 带入。本包声明 `ocaml`、`c`、`typescript` 三个目标。

## 客户端

动词助手覆盖常见场景;通用形式把每个开关都显式列出：

```emo
http.get(url, params)                        // 带 query 参数的 GET;无参数传 {}
http.post(url, body)                         // POST,带 body
http.put(url, body)                          // PUT,带 body
http.delete(url)                             // DELETE,无 body
http.request(method, url, headers, body, timeout)
http.request_with(method, url, headers, body, timeout, tls_options)
http.with_proxy(proxy)                       // 绑定了一个代理的 Client
http.with_timeout(seconds)                   // 短调用按一份预算运行的 Client
http.with_header(key, value)                 // 自带一个 header 的直连 Client
```

`http.get` 的完整签名：

```emo
def get(url String, params Map[String, String]) (R, HttpResponse)
```

- `params` 的条目按 Map 插入顺序拼成 query 字符串，每项写作 `key=value`。没有 `?` 的 url 加 `?`;已有 query 的 url 加 `&`(除非 url 已经以 `?` 或 `&` 结尾);参数放在 `#fragment` 之前(url 没有路径时请求目标为 `/?...`)。传空 `{}` 时 `url` 保持不变。键和值按 UTF-8 做表单编码(`A-Za-z0-9-._~` 原样保留，空格编码为 `+`，其余每个字节编码为大写 `%XX`)。
- `Client` 方法 `client.get(url, params)` 接受同样的两个参数，并保留客户端的 header、代理和超时设置。

`http.request` 的完整签名：

```emo
def request(method String, url String, headers Array[(String, String)], body String, timeout Float64) (R, HttpResponse)
```

- `headers` 是 `(name, value)` 元组的数组，追加在内置的 `Host`、`Content-Length`、`Connection: close` 几行之后。
- `timeout` 是整个请求的一份预算——连接、代理隧道、请求写入与响应读取都从中扣除。`0.0`(动词助手用的值)表示无限等待。
- `request` 永远直连：环境里的代理变量(`http_proxy` 一族)不被读取，除非调用者显式指定代理，请求就去 url 指向的地方。代理 url 形如 `http://host:port`(裸 `host:port` 也可);`https://` URL 经它开 `CONNECT` 隧道。代理只有一种用法:`http.with_proxy` 建立的 `Client`。
- URL 必须带显式的 `http://` 或 `https://` scheme，其他一律以错误元组返回——`net` 包上报的每种传输失败同理：匹配这个元组，别假设响应已到手。`https://` 走 `net.tls_connect`——TLS 且按 `net` 包的默认开启证书校验。默认端口 80 与 443;`host:port` 可覆盖。

成功时以 `(R.ok, resp)` 回答一个 `HttpResponse`：

```emo
class HttpResponse {
  // 字段:status Int64, headers Array[(String, String)], body String
  def header(name String) String   // 大小写不敏感查找;不存在时返回 ""
}
```

`http.request_with` 就是 `http.request` 加上逐连接 TLS 策略：`tls_options` 是 `net.tls_client_options()` 给出的 `net.TlsClientOptions`(`with_ca_file`、`with_client_certificate`、`with_server_name`、`without_verification`)，`https://` URL 经 `net.tls_connect_with` 连接。普通 `http://` URL 没有 TLS 环节，所以策略只作用于 `https`。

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

重定向从不自动跟随：3xx 和其他响应一样原样返回，跟随它(读 `resp.header("location")` 再发下一个请求)是调用者显式、可见的动作。

每个请求开一条连接、交换完即关——客户端永远发送 `Connection: close`，所以没有连接池需要操心。

## 一个代理发多个请求:`http.with_proxy`

直连之外唯一的代理门是 `http.with_proxy`：它只写一次代理，回答一个 `Client`，它的每个请求都走这个代理：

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

调用可以直接串下去，一次性的请求不必先命名客户端:`http.with_proxy("http://localhost:7892").get(url, {})`。`with_proxy` 建立的客户端绑定在它的代理上:它的调用就是包里那六个请求函数，每个都走它的代理——不查环境变量：

```emo
class Client {
  // 字段:proxy String, timeout Float64, bound Bool, headers Array[(String, String)]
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

代理 url 遵循上面的规则——`http://host:port`，`https://` URL 经 `CONNECT` 隧道——被拒绝的代理 url 在这里每次请求都以错误元组返回同一条原因。空字符串同样是错误元组(`http: a client from with_proxy needs a proxy url`):`with_proxy` 建立的客户端已经声明了代理，悄悄退回直连会把请求发到调用者从未指向的地方。

## 一个超时发多个请求:`http.with_timeout`

动词助手和客户端的四个短调用自己都不带超时参数;`with_timeout` 替它们把超时写一次，单位是秒、类型是 `Float64`——与 `net` 的超时和 `time` 的定时家族一致。`http.with_timeout` 回答一个客户端，它就是按这份预算运行的动词助手:它的 `get`、`post`、`put`、`delete` 在预算用尽时放弃，它的每个请求都走 `request` 的路线——直连，从不取环境变量里的代理：

```emo
import "http"

const client = http.with_timeout(1.0)

case client.get("http://127.0.0.1:8901/hello.txt", {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status) }
}
```

这里调用同样可以直接串下去:`http.with_timeout(1.0).get(url, p)` 就是 `http.get(url, p)`，只是一秒后放弃。

在客户端上，`with_timeout` 回答一个新客户端，原客户端保持不变——`net` 与 `httpd` 的选项所取的 `with_*` 形状——新客户端沿用原客户端的路线(`bound` 一并带过去)，所以绑定了代理的客户端同样这样取预算：

```emo
const client = http.with_proxy("http://localhost:7892").with_timeout(1.0)

case client.get("https://example.com/", {}) {
  (R.error, why) then { println("request failed: ${why}") }
  (R.ok, resp)   then { println(resp.status) }
}
```

直接来自 `with_proxy` 的客户端携带 `0.0`，即动词助手自己的默认值，所以它的短调用无限等待。`request` 与 `request_with` 每次调用各自给出超时，在那里由该参数决定，与客户端携带的值无关。

## 多个请求共用的 header:`with_header`

`with_header(key, value)` 返回一个新客户端，在它发出的每个请求——四个动词助手、`request` 和 `request_with`——上都带上这个 header，原客户端保持不变。连续调用可以设置多个 header，也可以和 `with_proxy`、`with_timeout` 组合；代理路线与超时都会保留：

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

header 名按大小写不敏感匹配：同一个名字再次设置(用 `with_header`，或在 `request` / `request_with` 的 `headers` 参数中传入)会替换客户端原来的值，而不是发出两行；不同名字的 header 都会发出。客户端上的 header 与内置的 `Host`、`Content-Length`、`Connection: close` 三行相互独立，这三行仍然每次都会加上。

## 限制

- **三个目标。** 包声明了 `targets = ["ocaml", "c", "typescript"]`;wasm、BEAM、riscv64 构建在解析期就会被拒绝。在 `c` 上 UDP 与 `net.resolve` 仍被拒绝(继承自 `net`)，名字只解析为 IPv4 地址;`https` 可用。
- **无连接池。** 每个请求一条 TCP 连接，交换完即关。
- **不跟随重定向。** 3xx 响应原样返回。
- **正文定界。** 带 `Content-Length` 的正文按长度精确读取;`Transfer-Encoding: chunked` 的正文会解码其分帧;两者都没有时读到连接关闭为止。
- **无 header 折行与压缩**——header 按扁平的 `Name: value` 行读取;chunked 的 trailer 会被消费，但不会暴露出来。
- **只支持 HTTP 代理。** 代理 url 必须是 `http://host:port`;SOCKS 代理、TLS 代理、IPv6 代理地址，以及代理 url 里的凭据，都会以明确原因拒绝，而不是静默忽略。
