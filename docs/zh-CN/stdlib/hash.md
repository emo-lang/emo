# `hash` 包

摘要自己的包：SHA-256 与 SHA-224——一次性或流式。纯 Emo 写在
`Int64` 与 `Bytes` 上，每个目标应答同样的字节，引擎由 RFC 向量钉死。

它起初是 [`crypto`](crypto.md) 包 SHA-2 的机器孪生：引擎逐字携带于此，因为 crypto 的错误面(守卫用 raise)曾把 `riscv64` 目标整个拒掉——编译器当时还没有可在那里降低的 raise——而机器的锁只需要摘要，不需要其余的 crypto 世界。raise 缺口已合拢(step 91)，crypto 已上金属;本包**留下**——这是决策，不是墙：锁的面就是一份摘要，只需要这些的程序不该把密码与签名一起拉进来。两个包钉同一组向量，钉即孪生的证明：本引擎应答的任何字节，crypto 的也应答。

英文原文： [`docs/stdlib/hash.md`](../../stdlib/hash.md)。

一个 SHA-2 模块，按限定名调用：

```emo
// hash.sha2:   sha256, sha224, sha512, sha384, sha512_224, sha512_256,
//              以及流式 Digest 与 Wide 类
```

Bytes 进，Bytes 出。`sha256("noctalia")` 是 `721ee3c57b31edacf3bede6867f93ebaa5c46857ef633b972903f911cac0da14`——桌面锁金测钉住的向量，与 crypto 的 sha256 同样应答。摘要阅读时所经的小写 hex 渲染住在 [`hex`](hex.md) 包里:`hex.encode` 负责渲染，`hex.decode` 负责读回。tag 判词所骑的常数时间比较移到了 [`time`](time.md) 包:`time.constant_compare`。
