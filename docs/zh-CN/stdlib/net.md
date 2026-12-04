# `net` 包

标准库的 socket 包：TCP、UDP、Unix 域 socket、DNS 与 TLS。它是运行时网络实现之上一层薄薄的、可读的 Emo 源码——这里每个函数都只是对运行时实现的一次调用，语义(超时、EOF、错误)就是运行时的语义。本包声明 `ocaml`、`c` 与 `typescript` 三个目标(`targets = ["ocaml", "c", "typescript"]`);依赖解析在其他一切目标上拒绝它。各目标覆盖面不同：`ocaml` 与 `typescript` 实现完整能力，`c` 实现 TCP 与 TLS——UDP、Unix 域 socket 与 `net.resolve` 在 `c` 上运行时被拒绝，`connect` 与 `listen` 接受的名字只解析为 IPv4 地址。`c` 目标的 TLS 通过手写原型调用本机的 OpenSSL/LibreSSL(不需要头文件，不新增包)：Linux 经发行版的开发包装上 distro OpenSSL,macOS 经 `--cclib -L<dir>` 使用 Homebrew 的 openssl@3 等同类安装，两者皆无的机器会在构建期得到指明修法的拒绝，而不是裸链接器报错。库版本下限为 OpenSSL 1.1.1 / LibreSSL 3.5.0;从不触碰 TLS 的程序既不链接也不依赖它。

网络是**直接风格**：阻塞调用读起来就是普通函数调用，socket 忙碌时调度器把进程挂起。没有 `async`/`await`，没有回调注册。每一种失败——连接被拒、名字解析不出、超过期限、socket 已关——都以 `(R.error, reason)` 返回：reason 是 String，写明操作、对端与原因。用 `case` 匹配它，别让它崩掉进程。

## 引入

```emo
import "net"
```

标准库随编译器一起发布，但它的包和其他依赖一样带版本：`import "net"` 需要在 manifest 的 `deps` 块里钉上 `"net" = "0.1.0"`。本包声明 `ocaml`、`c`、`typescript` 三个目标。

## 函数

```emo
net.resolve(host)                                   // (R, Array[String])
net.env(name)                                       // (R, String)
net.connect(host, port, timeout)                    // (R, TcpConn)
net.listen(host, port)                              // (R, TcpListener)
net.connect_unix(path, timeout)                     // (R, TcpConn)
net.listen_unix(path)                               // (R, TcpListener)
net.tls_connect(host, port, timeout)                // (R, TcpConn)
net.tls_connect_insecure(host, port, timeout)       // (R, TcpConn)
net.tls_client_options()                            // TlsClientOptions
net.tls_connect_with(host, port, timeout, options)  // (R, TcpConn)
net.tls_wrap(conn, server_name, options)            // (R, TcpConn)
net.listen_tls(host, port, cert_path, key_path)     // (R, TcpListener)
net.tls_server_options()                            // TlsServerOptions
net.listen_tls_with(host, port, cert_path, key_path, options)
net.udp_bind(host, port)                            // (R, UdpSocket)
```

- `net.resolve(host)` 把名字正向解析为 IP 地址字符串数组;DNS 一无所获时以错误元组回答(``cannot resolve host `...` ``)。数字地址解析为其自身。
- `net.env(name)` 回答进程环境中该名字的值;环境没有携带这个名字时是错误元组(`net: env NAME: is not set`)。`http` 包通过这扇门读取代理设置。
- `net.connect(host, port, timeout)` 解析并连接，以 `(R.ok, conn)` 回答 `TcpConn`。`timeout` 以秒计并约束整个连接过程;`0.0` 表示无限等待。候选地址是竞速的——第一个立即开始，此后每 250ms 再启动一个，并在地址族之间交替(RFC 8305 的 happy eyeballs)——所以一条死掉的 IPv6 路径只花四分之一秒，而不是内核的 SYN 超时。连接被拒是错误元组(`connection refused to host:port`)。
- `net.listen(host, port)` 绑定并监听，回答 `TcpListener`。端口 `0` 让内核分配空闲端口，用 `listener.port()` 读回。
- `net.connect_unix(path, timeout)` 与 `net.listen_unix(path)` 是 Unix 域的一对;Unix listener 没有端口。
- `net.tls_connect` 以 TLS 连接并**按系统信任库校验对端证书**——自签证书会让握手失败，失败即错误元组。`timeout` 同时约束 TCP 连接与握手。`SSL_CERT_FILE`/`SSL_CERT_DIR` 在所有实现了 TLS 的目标上都可以改指信任库。`net.tls_connect_insecure` 跳过校验;它是显式的、看起来就危险的逃生门，只用于测试与自签开发环境。
- `net.tls_connect_with` 是同样的连接，外加逐连接策略——`net.tls_client_options()` 从默认值出发，由 `with_ca_file`、`with_client_certificate`、`with_server_name`、`without_verification` 派生出配置好的值。`ca_file` 替换系统信任库，证书/私钥对(两者都给或都不给)把连接变成双向 TLS，`server_name` 是对端名字与 socket 实际连接的地址不同时，SNI 与校验使用的名字。校验需要一个 DNS 证书名：在开启校验时连接 IP 字面量会被拒绝，除非 `server_name` 给出该名字。CA 或证书文件加载失败是错误元组，不是 panic。
- `net.tls_wrap(conn, server_name, options)` 把已经连好的明文 `TcpConn` 就地升级为 TLS——这是代理 `CONNECT` 隧道所需的另一半。同样的 `TlsClientOptions` 策略生效，`server_name` 是校验/SNI 名字(除非 options 自带);返回的句柄就是传入的那个，此后说 TLS。已经是 TLS 的连接是错误元组。
- `net.listen_tls(host, port, cert_path, key_path)` 用 PEM 证书/私钥对服务 TLS;证书加载失败以精确 reason 报错(``cannot load the TLS certificate for ... ``)。
  `net.listen_tls_with` 接收 `net.tls_server_options()` 给出的 `TlsServerOptions`：`with_client_ca(ca_file)` 设置客户端证书信任库，`with_required_client_cert(true)` 拒绝不提供证书的对端。没有客户端 CA 时客户端证书保持关闭;要求证书却没有信任库是错误元组。
- `net.udp_bind(host, port)` 绑定数据报 socket;端口 `0` 挑选空闲端口。

## 连接：`TcpConn`

```emo
conn.read_line()          // (R, String) —— 一行,不含行尾
conn.read_exactly(n)      // (R, String) —— 恰好 n 字节
conn.read_all()           // (R, String) —— 直到对端关闭为止的全部
conn.write(data)          // (R, TcpConn) —— 经解构的 (R.ok, conn) 链式
conn.close()              // (R, TcpConn)
conn.set_timeout(seconds) // TcpConn —— 约束其后的操作
```

- **EOF 永远不会是静默的部分结果。** `read_line` 剥掉 `\n`(以及前面的 `\r`);行边界上的干净关闭返回 `(R.ok, "")`，但**行中途关闭是错误元组**(`the connection to ... closed mid-line`)。`read_exactly(n)` 在对端提前关闭时以 reason 失败(`closed after M of N bytes`)，这样失败的读取，字节随错误一起离去——半行或短缺部分已到的字节，不会留给下一次读取。`read_all` 是唯一把 EOF 视为正常的读：它交付已到达的全部，包括空。未发送 `close_notify` 就关闭的 TLS 对端按同样的边界算作关闭——是流的结束，不是传输失败。
- `write(data)` 写整个字符串(字节而非字符——Emo 字符串是字节串)，并回答连接本身，写经解构出的 `(R.ok, conn)` 链下去。优雅的 `close()` 会先交付未发完的写。
- `set_timeout(seconds)` 为其后的读写设置**按操作计**的期限：预算在每个操作开始时计算，多步读取共享一份预算。`0.0`——默认值——表示不超时;负数是错误。超过期限是错误元组(`timed out ...`)。

## 监听器：`TcpListener`

```emo
listener.accept()           // (R, TcpConn) —— 下一个连接
listener.port()             // Int64 —— 绑定的端口
listener.close()            // (R, TcpListener)
listener.set_timeout(seconds)
```

`accept()` 挂起直到有连接到达。**Unix 域 listener 调 `port()` 是错误**(`a unix-domain listener (...) has no port`)——它没有端口可报。`set_timeout` 以同样方式约束 `accept()`。

## 数据报：`UdpSocket`

```emo
socket.send_to(host, port, data)  // (R, UdpSocket)
socket.recv_from()                // (R, (String, String, Int64)) —— 数据、主机、端口
socket.port()                     // Int64
socket.close()                    // (R, UdpSocket)
socket.set_timeout(seconds)
```

`recv_from()` 等待一个数据报，以 `(R.ok, (data, host, port))` 回答——外层 `case` 接失败，内层元组解载荷。`send_to` 每次调用都按名字解析对端。

## 示例

一个程序里的 TCP echo 往返——服务器跑在自己的进程里(`do`)，客户端与它对话。失败用 `case` 接住，正常路径走 `(R.ok, ...)`：

```emo
import "net"

def echo_once(listener TcpListener) Int64 {
  case listener.accept() {
    (R.error, why) then { println("accept failed: ${why}") }
    (R.ok, conn)   then {
      case conn.read_line() {
        (R.error, why) then { println("read failed: ${why}") }
        (R.ok, line)   then {
          conn.write("echo: ${line}\n")
          conn.close()
        }
      }
    }
  }
  return 0
}

const (R.ok, listener) = net.listen("127.0.0.1", 0)
do echo_once(listener)

case net.connect("127.0.0.1", listener.port(), 5.0) {
  (R.error, why) then { println("connect failed: ${why}") }
  (R.ok, conn)   then {
    conn.set_timeout(5.0)
    conn.write("hello\n")
    case conn.read_line() {
      (R.error, why) then { println("read failed: ${why}") }
      (R.ok, line)   then { println(line) }  // echo: hello
    }
    conn.close()
  }
}
```

UDP，两端都在 loopback：

```emo
import "net"

const (R.ok, a) = net.udp_bind("127.0.0.1", 0)
const (R.ok, b) = net.udp_bind("127.0.0.1", 0)

a.send_to("127.0.0.1", b.port(), "ping")
case b.recv_from() {
  (R.error, why)             then { println("recv failed: ${why}") }
  (R.ok, (data, host, port)) then {
    println(data + " from " + host + ":" + port.to_string())
  }
}
b.close()
a.close()
```

自签证书的 TLS(开发环境写法——生产客户端用会校验的 `net.tls_connect`)：

```emo
import "net"

def serve(listener TcpListener) Int64 {
  case listener.accept() {
    (R.error, why) then { println("accept failed: ${why}") }
    (R.ok, conn)   then {
      conn.write("secure: hello\n")
      conn.close()
    }
  }
  return 0
}

const (R.ok, listener) = net.listen_tls("127.0.0.1", 0, "tls-cert.pem", "tls-key.pem")
do serve(listener)

case net.tls_connect_insecure("localhost", listener.port(), 5.0) {
  (R.error, why) then { println("connect failed: ${why}") }
  (R.ok, conn)   then {
    conn.write("hello\n")
    case conn.read_line() {
      (R.error, why) then { println("read failed: ${why}") }
      (R.ok, line)   then { println(line) }  // secure: hello
    }
    conn.close()
  }
}
```

使用私有信任库、带客户端证书、且校验名与实际拨号地址不同的 TLS：

```emo
import "net"

const options = net.tls_client_options().with_ca_file("internal-ca.pem").with_client_certificate("client.pem", "client-key.pem").with_server_name("api.internal.example")

case net.tls_connect_with("10.0.0.7", 443, 5.0, options) {
  (R.error, why) then { println("connect failed: ${why}") }
  (R.ok, conn)   then {
    conn.write("hello\n")
    conn.close()
  }
}
```

服务端用相互匹配的选项：`net.listen_tls_with(host, port, cert_path, key_path, options)`，其中 options 来自 `net.tls_server_options().with_client_ca("client-ca.pem").with_required_client_cert(true)`。`examples/https_roundtrip` 在一个程序里跑通整条路径——`https://` 客户端、架在 `net.listen_tls` 上的 `http.serve_requests`。

## 限制

- **三个目标**——`targets = ["ocaml", "c", "typescript"]`;wasm、BEAM、riscv64 构建在解析期被拒绝。`c` 实现 TCP 与 TLS，其余操作在 `c` 上运行时被拒绝。`wasm` 上的拒绝来自宿主：Node 的 preview1 WASI 没有可用的 socket API，而可用的 socket 表面——preview2 的 `wasi:sockets`——是组件模型形态，后端发射的核心模块无法触及(`plan/step-16-wasm.md`，T16.5)。
- **DNS 只有正向解析。** 在 `ocaml` 与 `c` 上它在调度循环内同步执行——`getaddrinfo` 期间整个循环阻塞;在 `typescript` 上由 Node 的解析器在事件循环中执行。没有反向解析。
- **TLS 的原因文本来自各自的库**——`ocaml` 上是 OpenSSL，`typescript` 上是 Node;两者的证书验证默认都开启。
- **UDP 只有非连接的收发**——没有 `connect` 式数据报，没有组播，没有广播助手。
- **没有原始 socket，没有 socket 选项**——超出上面操作暴露范围的一律没有。
