"""Core language API catalog: built-in functions, types, methods, and runtime doors.

Signatures mirror src/emo_check/emo_check.ml (builtin_functions, method
matching arms, constructors, and the binding tables). The consistency test
cross-checks method names against the checker's match arms.
"""

import re


def ps(*items):
    return [{"name": name, "type": typ} for name, typ in items]


def fn(name, params, ret, doc, doc_zh=None, usage=None, extra=None):
    row = {
        "name": name,
        "params": params,
        "return_type": ret,
        "doc": doc,
        "doc_zh": doc_zh or doc,
    }
    if usage is not None:
        row["usage"] = usage
    if extra:
        row.update(extra)
    return row


def _table_docs(text):
    out = {}
    for line in text.splitlines():
        if not line.startswith("|") or line.startswith("| ---"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if len(cells) < 3 or cells[0] in ("Form", "写法"):
            continue
        forms = re.findall(r"`([^`]+)`", cells[0])
        calls = []
        for form in forms:
            for part in re.split(r"[、,]\s*(?=[a-zA-Z_\[][^`]*\()`", form):
                part = part.strip()
                m = re.match(r"^[a-zA-Z_][\w.\[\]]*\.([a-zA-Z_][\w?]*)\(", part)
                if m:
                    calls.append((m.group(1), part))
        answers = re.findall(r"`([^`]+)`", cells[1])
        for i, (method, call_form) in enumerate(calls):
            ret = answers[i] if i < len(answers) else cells[1]
            out.setdefault(method, (call_form, ret, cells[2]))
    return out


def load_lang_table_docs(root):
    import os

    en_dir = os.path.join(root, "docs", "lang")
    zh_dir = os.path.join(root, "docs", "zh-CN", "lang")
    mapping = {
        "String": "string.md",
        "Array": "array.md",
        "Map": "map.md",
        "List": "list.md",
        "ArrayBuilder": "array_builder.md",
        "Box": "box.md",
        "Atomic": "atomic.md",
        "Bytes": "bytes_type.md",
        "Tuple": "tuple.md",
    }
    docs = {}
    for key, filename in mapping.items():
        en_path = os.path.join(en_dir, filename)
        zh_path = os.path.join(zh_dir, filename)
        en = _table_docs(open(en_path, encoding="utf-8").read()) if os.path.exists(en_path) else {}
        zh = _table_docs(open(zh_path, encoding="utf-8").read()) if os.path.exists(zh_path) else {}
        merged = {}
        for method in set(en) | set(zh):
            e = en.get(method)
            z = zh.get(method)
            merged[method] = {
                "doc": e[2] if e else z[2],
                "doc_zh": z[2] if z else (e[2] if e else None),
            }
        docs[key] = merged
    return docs


def builtin_function_meta():
    return {
        "println": {
            "param_overrides": {"value": "Any"},
            "return_display": "T (the input value's type)",
            "doc": "Writes the ordinary rendering of `value` plus a newline to stdout and returns `value` unchanged. Strings print bare without surrounding quotes; structs, classes, containers, and tuples render structurally.",
            "doc_zh": "把 `value` 的常规渲染加上换行写到标准输出，并原样返回 `value`。字符串不加引号直接输出；struct、class、容器和元组按结构渲染。",
            "usage": 'println("hello, Emo")',
        },
        "printf": {
            "param_overrides": {"data": "Tuple (checker: Unknown)"},
            "doc": "Writes formatted output to stdout: `format` is a `String` and `data` is a tuple of conversion arguments (pass `()` when there are none). Returns `Void`.",
            "doc_zh": "按格式向标准输出写文本：`format` 是格式字符串，`data` 是转换参数组成的元组（无参数时传 `()`）。返回 `Void`。",
            "usage": 'printf("answer: %d\\n", (42))',
        },
        "self_pid": {
            "doc": "Returns the current process's `Pid` on the runtime scheduler.",
            "doc_zh": "返回当前进程在运行时调度器中的 `Pid`。",
            "usage": "const me = self_pid()",
        },
        "halt": {
            "param_overrides": {},
            "return_display": "Never returns (terminates the process; checker: Unknown)",
            "doc": "Halts the current program immediately. The checker records its result as `Unknown` because no value ever comes back.",
            "doc_zh": "立即终止当前程序。因为没有返回值，检查器把结果记为 `Unknown`。",
            "usage": "halt()",
        },
        "fence": {
            "doc": "Emits a memory barrier for atomic operations on supported targets; returns `Void`.",
            "doc_zh": "在支持的目标上为原子操作插入内存屏障；返回 `Void`。",
            "usage": "fence()",
        },
        "expect_equal": {
            "param_overrides": {"expected": "Any", "actual": "Any"},
            "doc": "Test assertion: passes when `expected` and `actual` are equal and raises an `Exception` otherwise. Returns `Void`.",
            "doc_zh": "测试断言：`expected` 与 `actual` 相等时通过，否则抛出 `Exception`。返回 `Void`。",
            "usage": 'expect_equal("hello", "he" + "llo")',
        },
        "expect_true": {
            "param_overrides": {"value": "Bool (checker: Unknown)"},
            "doc": "Test assertion: passes when `value` is `true`, otherwise raises an `Exception`. Returns `Void`.",
            "doc_zh": "测试断言：`value` 为 `true` 时通过，否则抛出 `Exception`。返回 `Void`。",
            "usage": "expect_true(2 < 3)",
        },
        "expect_false": {
            "param_overrides": {"value": "Bool (checker: Unknown)"},
            "doc": "Test assertion: passes when `value` is `false`, otherwise raises an `Exception`. Returns `Void`.",
            "doc_zh": "测试断言：`value` 为 `false` 时通过，否则抛出 `Exception`。返回 `Void`。",
            "usage": "expect_false(2 > 3)",
        },
        "expect_fail": {
            "doc": "Test assertion: unconditionally raises an `Exception` with `message`; intended for code paths a test expected not to reach. Checker result is `Void` at call sites; runtime raises.",
            "doc_zh": "测试断言：无条件抛出带 `message` 的 `Exception`，用于测试不应走到的代码分支。",
            "usage": 'expect_fail("unexpected branch reached")',
        },
    }


def _m(name, params, ret, doc, doc_zh=None):
    return fn(name, params, ret, doc, doc_zh)


def _add_universal(type_key, methods, include_to_string=True):
    names = {m["name"] for m in methods}
    if include_to_string and "to_string" not in names:
        methods.append(_m("to_string", [], "String", "Returns the ordinary text rendering of the receiver.", "返回接收者的常规文本渲染。"))
    if "is" not in names:
        methods.append(_m("is", ps(("type", "type name")), "Bool", "Type/kind test: `value.is(SomeType)` or `value.is(Interface)` answers whether the value has that runtime type.", "`value.is(SomeType)` 或 `value.is(Interface)`：测试值的运行时类型，返回 `Bool`。"))


def core_types():
    types = []

    def add(key, title, kind, summary, summary_zh, doc_href=None, methods=None,
            constructors=None, fields=None, members=None, forms=None, note=None):
        methods = methods or []
        if kind != "Block":
            _add_universal(key, methods, include_to_string=(kind != "Block"))
        types.append({
            "key": key,
            "name": title,
            "kind": kind,
            "summary": summary,
            "summary_zh": summary_zh,
            "doc_href": doc_href,
            "methods": methods,
            "constructors": constructors or [],
            "fields": fields or [],
            "members": members or [],
            "forms": forms or [],
            "note": note,
        })

    add("Int64", "Int64", "scalar",
        "64-bit signed integer and the language's default integer literal type. Indexing, lengths, counts, and process identifiers all use `Int64`.",
        "64 位有符号整数，也是默认整数面量的类型。下标、长度、计数和进程号都使用 `Int64`。",
        "/intro/type-system/", [
            _m("to_byte", [], "Byte", "Truncates to the low 8 bits (`value & 255`). Use `Byte.from_int64` when out-of-range input should raise instead.", "截断取低 8 位（`value & 255`）。若希望越界时报错，请改用 `Byte.from_int64`。"),
            _m("to_float64", [], "Float64", "Converts the integer to a `Float64`.", "把整数转换为 `Float64`。"),
        ], forms=[
            ("n.to_string()", "String", "Decimal text.", "十进制文本。"),
        ])
    add("Byte", "Byte", "scalar",
        "One unsigned byte (0–255). Produced by `Byte.from_int64`, `Bytes.get`, or `Int64.to_byte`.",
        "一个无符号字节（0–255）。由 `Byte.from_int64`、`Bytes.get` 或 `Int64.to_byte` 得到。",
        "/intro/type-system/", [
            _m("to_int64", [], "Int64", "Widens the byte to `Int64` (0–255).", "把字节扩展为 `Int64`（0–255）。"),
        ], constructors=[
            _m("Byte.from_int64", ps(("n", "Int64")), "Byte", "Range-checked narrowing from `Int64` (0–255); positional argument only.", "从 `Int64` 做带范围检查的转换（0–255）；只接受位置参数。"),
        ])
    add("Float64", "Float64", "scalar",
        "IEEE 754 binary64 floating-point number. Conversions and basic rounding are methods; the broader math library lives in `math` and `fastmath`.",
        "IEEE 754 binary64 双精度浮点数。转换和基础取整是实例方法；更多数学函数在 `math` 和 `fastmath` 包。",
        "/intro/type-system/", [
            _m("to_bits", [], "Int64", "Reinterprets the IEEE 754 bits as an `Int64`.", "把 IEEE 754 位模式按位解释为 `Int64`。"),
            _m("sqrt", [], "Float64", "Square root.", "平方根。"),
            _m("floor", [], "Float64", "Largest integer not greater than the value, as `Float64`.", "不大于该值的最大整数（仍为 `Float64`）。"),
            _m("ceil", [], "Float64", "Smallest integer not less than the value, as `Float64`.", "不小于该值的最小整数（仍为 `Float64`）。"),
            _m("trunc", [], "Float64", "Truncates the fractional part toward zero.", "向零截去小数部分。"),
            _m("to_int64", [], "Int64", "Converts to `Int64` by truncating toward zero.", "向零截断转换为 `Int64`。"),
        ], constructors=[
            _m("Float64.from_bits", ps(("n", "Int64")), "Float64", "Builds the `Float64` with exactly these IEEE 754 bits.", "按给定的 IEEE 754 位模式构造 `Float64`。"),
        ])
    add("Bool", "Bool", "scalar",
        "`true` or `false`; the condition type of `if`, `while`, guards, and `&&` / `||` / `!`.",
        "`true` 或 `false`；`if`、`while`、`when` 守卫和 `&&` / `||` / `!` 的条件类型。",
        "/intro/syntax/")
    add("Char", "Char", "scalar",
        "One Unicode scalar value (code point), distinct from `Byte` and `String`. Write literals with single quotes such as `'a'` or `'世'`.",
        "一个 Unicode 标量值（码点），与 `Byte`、`String` 不同。用单引号写面量，如 `'a'`、`'世'`。",
        "/lang/string/", [
            _m("to_int64", [], "Int64", "Returns the Unicode code point as `Int64`.", "返回 Unicode 码点的 `Int64` 数值。"),
        ])
    add("String", "String", "type",
        "UTF-8 text. Strings are immutable: transforming methods return a new string. `.length()` counts bytes, while `.chars()` iterates Unicode code points. Strings also support `+`, comparisons, indexing-free substring via `substring`, and `\"...${expr}...\"` interpolation.",
        "UTF-8 文本，不可变：转换方法返回新字符串。`.length()` 数的是字节数，`.chars()` 按 Unicode 码点给出字符。字符串支持 `+`、比较、`substring` 和 `\"...${expr}...\"` 插值。",
        "/lang/string/", [
            _m("length", [], "Int64", "Byte length of the UTF-8 text (not code-point count).", "UTF-8 字节长度（不是码点数）。"),
            _m("chars", [], "Array[Char]", "Returns the Unicode code points as `Array[Char]`.", "把各个 Unicode 码点作为 `Array[Char]` 返回。"),
            _m("substring", ps(("start", "Int64"), ("length", "Int64")), "String", "Extracts `length` bytes starting at byte index `start`; out-of-bounds slices raise.", "从字节下标 `start` 起取 `length` 个字节；越界抛出异常。"),
            _m("split", ps(("sep", "String")), "Array[String]", "Splits on the non-empty separator `sep`. An empty separator raises.", "按非空分隔串 `sep` 切分；空分隔串会抛出异常。"),
            _m("trim", [], "String", "Removes ASCII whitespace from both ends.", "去掉两端的 ASCII 空白。"),
            _m("lower", [], "String", "Folds ASCII letters to lowercase.", "把 ASCII 字母转成小写。"),
            _m("upper", [], "String", "Folds ASCII letters to uppercase.", "把 ASCII 字母转成大写。"),
            _m("index_of", ps(("needle", "String")), "Int64", "First byte index of `needle`, or `-1` when absent.", "`needle` 首次出现的字节下标，不存在则返回 `-1`。"),
            _m("starts_with?", ps(("prefix", "String")), "Bool", "Whether the string starts with `prefix`.", "字符串是否以 `prefix` 开头。"),
            _m("ends_with?", ps(("suffix", "String")), "Bool", "Whether the string ends with `suffix`.", "字符串是否以 `suffix` 结尾。"),
            _m("contains?", ps(("str", "String")), "Bool", "Whether `str` occurs anywhere in the string.", "字符串中是否包含子串 `str`。"),
            _m("replace", ps(("needle", "String"), ("replacement", "String")), "String", "Replaces every occurrence of non-empty `needle` from left to right.", "从左到右替换非空 `needle` 的所有出现。"),
            _m("to_int64", [], "Int64", "Parses the whole string as an `Int64`; malformed text raises.", "把整段文本解析为 `Int64`；非法文本抛出异常。"),
            _m("to_float64", [], "Float64", "Parses the string as a decimal `Float64`; malformed text raises.", "把文本解析为十进制 `Float64`；非法文本抛出异常。"),
            _m("to_bytes", [], "Bytes", "Returns a mutable `Bytes` buffer holding the string's UTF-8 bytes.", "返回保存该字符串 UTF-8 字节的可变 `Bytes` 缓冲区。"),
        ])
    add("Bytes", "Bytes", "type",
        "Fixed-length mutable byte buffer with content equality and little-endian multi-byte accessors. Use `String.to_bytes()` to turn text into bytes.",
        "定长可变字节缓冲区，按内容比较相等，提供小端多字节读写。用 `String.to_bytes()` 把文本转为字节。",
        "/lang/bytes_type/", [
            _m("length", [], "Int64", "Number of bytes in the buffer.", "缓冲区字节数。"),
            _m("get", ps(("i", "Int64")), "Int64", "Reads byte `i` (0–255); out-of-bounds raises.", "读取下标 `i` 处的字节（0–255）；越界抛出异常。"),
            _m("set", ps(("i", "Int64"), ("v", "Int64")), "Int64", "Writes byte value `v` (0–255) at `i` and answers `v`.", "在下标 `i` 写入字节值 `v`（0–255）并返回 `v`。"),
            _m("get_u16_le", ps(("i", "Int64")), "Int64", "Unsigned 16-bit little-endian read starting at `i`.", "从下标 `i` 读取无符号 16 位小端整数。"),
            _m("get_u32_le", ps(("i", "Int64")), "Int64", "Unsigned 32-bit little-endian read starting at `i`.", "从下标 `i` 读取无符号 32 位小端整数。"),
            _m("get_u64_le", ps(("i", "Int64")), "Int64", "Unsigned 64-bit little-endian read starting at `i`.", "从下标 `i` 读取无符号 64 位小端整数。"),
            _m("set_u16_le", ps(("i", "Int64"), ("v", "Int64")), "Int64", "Writes a 16-bit little-endian value at `i` and answers `v`.", "在下标 `i` 写入 16 位小端值并返回 `v`。"),
            _m("set_u32_le", ps(("i", "Int64"), ("v", "Int64")), "Int64", "Writes a 32-bit little-endian value at `i` and answers `v`.", "在下标 `i` 写入 32 位小端值并返回 `v`。"),
            _m("set_u64_le", ps(("i", "Int64"), ("v", "Int64")), "Int64", "Writes a 64-bit little-endian value at `i` and answers `v`.", "在下标 `i` 写入 64 位小端值并返回 `v`。"),
            _m("to_hex", [], "String", "Lowercase hex text, two characters per byte.", "小写十六进制文本，每字节两个字符。"),
        ], constructors=[
            _m("Bytes.new", ps(("n", "Int64")), "Bytes", "Allocates a zero-filled buffer of `n` bytes (`n >= 0`).", "分配 `n` 个字节的全零缓冲区（`n >= 0`）。"),
        ])
    add("Array", "Array[T]", "container",
        "Fixed-length, element-mutable sequence. Length never changes (`append` returns a new array); slot assignment `a[i] = v` mutates in place. Element type `T` is always known — bare `Array` is refused.",
        "定长、元素可变的序列。长度不变（`append` 返回新数组），`a[i] = v` 原地改写元素。元素类型 `T` 必须已知——不能写裸 `Array`。",
        "/lang/array/", [
            _m("length", [], "Int64", "Number of slots.", "元素槽位数。"),
            _m("append", ps(("v", "T")), "Array[T]", "Returns a new array with `v` at the end; the receiver is unchanged.", "返回末尾追加 `v` 的新数组；原数组不变。"),
            _m("sort", [], "Array[T]", "Returns a new sorted array. `T` must be a comparable scalar: `Int64`, `Float64`, `String`, `Byte`, `Char`, or `Bool`.", "返回排序后的新数组。`T` 必须是可比标量：`Int64`、`Float64`、`String`、`Byte`、`Char` 或 `Bool`。"),
            _m("map", ps(("f", "Block[(T), U]")), "Array[U]", "Calls `f(element)` in order and collects the results into a new array; the block must return a value.", "按顺序对元素调用 `f(element)`，把返回值收集成新数组；块必须有返回值。"),
            _m("select", ps(("f", "Block[(T), Bool]")), "Array[T]", "Returns a new array of elements for which `f(element)` is `true`, preserving order.", "返回 `f(element)` 为 `true` 的元素组成的新数组，保持原顺序。"),
            _m("reduce", ps(("initial", "U"), ("f", "Block[(U, T), U]")), "U", "Folds left to right from `initial` with `f(acc, element)`; an empty array returns `initial`. The block's return type must conform to `initial`'s type.", "从 `initial` 起用 `f(acc, element)` 从左向右折叠；空数组返回 `initial`。块返回类型需符合 `initial` 的类型。"),
            _m("join", ps(("sep", "String")), "String", "`Array[String]` only: joins the elements with `sep` between them.", "仅用于 `Array[String]`：用 `sep` 连接各元素。"),
        ], forms=[
            ("[a, b, c]", "Array[T]", "Immutable-length literal; `[]` is empty (annotate the binding or pin it by use).", "定长字面量；`[]` 为空数组（在绑定上标注类型或由后续使用钉住类型）。"),
            ("a[i]", "T", "Reads slot `i` from 0; out-of-bounds raises.", "读取从 0 开始的槽位 `i`；越界抛出异常。"),
            ("a[i] = v", "Void", "Writes slot `i` in place; every holder sees the write.", "原地写入槽位 `i`；所有持有该数组的绑定都能看到修改。"),
        ])
    add("Map", "Map[K, V]", "container",
        "Mutable, insertion-ordered hash table. Keys must be hashable scalars (`String`, `Int64`, `Byte`, `Bool`, `Char`, `Float64`). Indexing `m[k]` is refused — use `get`.",
        "可变、保持插入顺序的哈希表。键必须是可哈希标量（`String`、`Int64`、`Byte`、`Bool`、`Char`、`Float64`）。不支持 `m[k]` 索引，请用 `get`。",
        "/lang/map/", [
            _m("get", ps(("key", "K")), "V", "Returns the value for `key`; a missing key raises at runtime.", "返回 `key` 对应的值；键不存在时抛出运行时错误。"),
            _m("set", ps(("key", "K"), ("value", "V")), "Map[K, V]", "Inserts or replaces in place and returns the map so calls chain; replacement keeps the original key position.", "原地插入或替换并返回该 map（可链式调用）；替换保留原键位置。"),
            _m("has", ps(("key", "K")), "Bool", "Whether `key` is present without raising.", "`key` 是否存在，不抛异常。"),
            _m("remove", ps(("key", "K")), "Map[K, V]", "Removes `key` if present and returns the map; an absent key is a no-op.", "若存在则删除 `key` 并返回该 map；键不存在时不做任何修改。"),
            _m("length", [], "Int64", "Number of entries.", "键值对数量。"),
            _m("keys", [], "Array[K]", "Keys in insertion order. Requires a known `K` (a heterogeneous `Map[Unknown, Unknown]` refuses).", "按插入序返回所有键。要求 `K` 已知（异构的 `Map[Unknown, Unknown]` 会拒绝）。"),
            _m("values", [], "Array[V]", "Values in insertion order. Requires a known `V`.", "按插入序返回所有值。要求 `V` 已知。"),
        ], constructors=[
            _m("Map.new", ps(("pair", "(K, V)")), "Map[K, V]", "Builds a map from zero or more positional `(key, value)` tuples; later duplicate keys overwrite values while keeping the first position.", "由一个或多个位置参数形式的 `(key, value)` 元组构建 map；重复的后键覆盖值但保留首次位置。"),
        ], forms=[
            ('{ "a": 1 }', "Map[K, V]", "Map literal; `{}` is the empty map. Unifies key and value types across entries.", "map 字面量；`{}` 为空 map。各条目的键类型和值类型会统一。"),
        ])
    add("List", "List[T]", "container",
        "Mutable double-ended queue (deque). Mutating push/pop operations mutate in place; `to_array` copies. Bare `List` is refused.",
        "可变双端队列（deque）。入队/出队原地修改，`to_array` 做拷贝。不能写裸 `List`。",
        "/lang/list/", [
            _m("push_front", ps(("x", "T")), "List[T]", "Inserts `x` at the front in place and returns the list.", "在队首原地插入 `x` 并返回该列表。"),
            _m("push_back", ps(("x", "T")), "List[T]", "Appends `x` at the back in place and returns the list.", "在队尾原地追加 `x` 并返回该列表。"),
            _m("pop_front", [], "T", "Removes and returns the front element; an empty list raises.", "移除并返回队首元素；空列表抛出异常。"),
            _m("pop_back", [], "T", "Removes and returns the back element; an empty list raises.", "移除并返回队尾元素；空列表抛出异常。"),
            _m("to_array", [], "Array[T]", "Copies the elements front to back into a fresh array; the list stays intact.", "按从前到后的顺序把元素拷贝成新数组；原列表不变。"),
            _m("length", [], "Int64", "Number of elements.", "元素个数。"),
        ], constructors=[
            _m("List.new", ps(("array", "Array[T]")), "List[T]", "Copies an array's elements into a fresh deque; the element type becomes `T`.", "把数组元素拷贝到新建的双端队列中；元素类型即为 `T`。"),
        ])
    add("ArrayBuilder", "ArrayBuilder[T]", "container",
        "Growable array builder for loops and recursion where repeated `Array.append` would copy quadratically. `push` is amortized constant time and `to_array` copies once.",
        "可增长的数组构建器，适合循环和递归（避免反复 `Array.append` 的平方拷贝）。`push` 摊还常数时间，`to_array` 只拷贝一次。",
        "/lang/array_builder/", [
            _m("push", ps(("v", "T")), "ArrayBuilder[T]", "Appends `v` and returns the builder so pushes chain. The first statement-level push on a `const` builder born empty pins `T`.", "追加 `v` 并返回该构建器以便链式调用。空构建器绑定为 `const` 时，第一条语句级 `push` 会钉住元素类型 `T`。"),
            _m("length", [], "Int64", "Number of pushed elements.", "已推入的元素个数。"),
            _m("get", ps(("i", "Int64")), "T", "Reads pushed element `i` (0-based); out-of-bounds raises.", "读取下标 `i`（从 0 起）处的已推入元素；越界抛出异常。"),
            _m("to_array", [], "Array[T]", "Copies the pushed prefix into a fresh array; the builder keeps its elements.", "把已推入的元素拷贝成新数组；构建器仍保留这些元素。"),
        ], constructors=[
            _m("ArrayBuilder.new", [], "ArrayBuilder[T]", "Creates an empty builder; type `T` is inferred from the binding or first `push`.", "创建空构建器；类型 `T` 由绑定标注或首次 `push` 推断。"),
        ])
    add("Box", "Box[T]", "container",
        "Single mutable cell shared by reference. Equality of boxes compares identity (like reference cells); sending a box to another process sends a snapshot copy.",
        "以引用共享的单值可变单元。相等比较按引用身份；把 Box 发送到另一个进程时传递快照拷贝。",
        "/lang/box/", [
            _m("read", [], "T", "Reads the value currently held by the box.", "读取 Box 当前保存的值。"),
            _m("replace", ps(("v", "T")), "T", "Stores `v` in the box and returns the new value.", "把 `v` 存入 Box 并返回这个新值。"),
        ], constructors=[
            _m("Box.new", ps(("v", "T")), "Box[T]", "Creates a cell holding `v`; positional argument only (`value:` labels are refused).", "创建保存 `v` 的可变单元；只接受位置参数（不能写 `value:` 标签）。"),
        ])
    add("Atomic", "Atomic[T]", "container",
        "Synchronized atomic cell for `T` in `Int64`, `Bool`, or `Bytes`. Arithmetic read-modify-write ops are `Int64`-only; bitwise ops work on `Int64` and `Bool`.",
        "同步原子单元，负载 `T` 支持 `Int64`、`Bool` 或 `Bytes`。算术读改写操作仅支持 `Int64`；位运算支持 `Int64` 和 `Bool`。",
        "/lang/atomic/", [
            _m("load", [], "T", "Atomically reads the current value.", "原子读取当前值。"),
            _m("store", ps(("v", "T")), "Void", "Atomically stores `v`.", "原子写入 `v`。"),
            _m("exchange", ps(("v", "T")), "T", "Atomically stores `v` and returns the previous value.", "原子写入 `v` 并返回先前的值。"),
            _m("compare_exchange", ps(("expected", "T"), ("new", "T")), "(Bool, T)", "If the held value equals `expected`, stores `new`. Returns `(swapped, previous)`.", "若当前值等于 `expected`，则存入 `new`。返回 `(是否交换成功, 调用前的值)`。"),
            _m("fetch_add", ps(("v", "Int64")), "Int64", "`Atomic[Int64]` only: atomically adds `v` and returns the previous value.", "仅 `Atomic[Int64]`：原子加上 `v` 并返回先前的值。"),
            _m("fetch_sub", ps(("v", "Int64")), "Int64", "`Atomic[Int64]` only: atomically subtracts `v` and returns the previous value.", "仅 `Atomic[Int64]`：原子减去 `v` 并返回先前的值。"),
            _m("fetch_and", ps(("v", "T")), "T", "Bitwise AND with `v` atomically; returns the previous value (`T` is `Int64` or `Bool`).", "原子位与 `v` 并返回先前的值（`T` 为 `Int64` 或 `Bool`）。"),
            _m("fetch_or", ps(("v", "T")), "T", "Bitwise OR with `v` atomically; returns the previous value.", "原子位或 `v` 并返回先前的值。"),
            _m("fetch_xor", ps(("v", "T")), "T", "Bitwise XOR with `v` atomically; returns the previous value.", "原子位异或 `v` 并返回先前的值。"),
        ], constructors=[
            _m("Atomic.new", ps(("v", "T")), "Atomic[T]", "Creates an atomic cell holding `v` (`Int64`, `Bool`, or `Bytes`); positional argument only.", "创建保存 `v` 的原子单元（`Int64`、`Bool` 或 `Bytes`）；只接受位置参数。"),
        ])
    add("Tuple", "Tuple", "container",
        "Fixed-length heterogeneous product type `(A, B, ...)` with structural equality. Each element position is checked statically.",
        "定长异构元组 `(A, B, ...)`，按结构比较相等，每个位置独立做静态类型检查。",
        "/lang/tuple/", [
            _m("length", [], "Int64", "Number of elements, known statically.", "元素个数（静态已知）。"),
        ], forms=[
            ("(a, b, c)", "(A, B, C)", "Tuple value; write `(a)` for a one-element tuple and `()` for the empty tuple (no trailing comma).", "元组值；单元素元组写 `(a)`，空元组写 `()`（不允许尾逗号）。"),
            ("t[i]", "element type", "`i` is an `Int64` literal checked at compile time; out-of-bounds is E4006.", "`i` 必须是编译期检查的 `Int64` 字面量；越界报 E4006。"),
            ("const (a, b) = t", "bindings", "Destructures a matching-arity tuple into `const` (or `var`) bindings.", "按匹配元数把元组解构到 `const`（或 `var`）绑定。"),
        ])
    add("R", "R", "enum",
        "Built-in result enum with members `R.ok` and `R.error`. Data-dependent failures return `(R.ok, value)` or `(R.error, reason)` — match both with `case`.",
        "内置结果枚举，成员为 `R.ok` 和 `R.error`。数据导致的失败返回 `(R.ok, value)` 或 `(R.error, reason)`——用 `case` 同时匹配两种情况。",
        "/intro/syntax/", members=[
            {"name": "ok", "doc": "Success tag in `(R.ok, value)`.", "doc_zh": "`(R.ok, value)` 中的成功标记。"},
            {"name": "error", "doc": "Failure tag in `(R.error, reason)` (`reason` is a `String`).", "doc_zh": "`(R.error, reason)` 中的失败标记（`reason` 是 `String`）。"},
        ])
    add("P", "P", "enum",
        "Built-in optional-absence enum with one member `P.none`, used with optional class-reference types `T?`.",
        "内置可选空值枚举，只有一个成员 `P.none`，用于可选类引用类型 `T?`。",
        "/intro/type-system/", members=[
            {"name": "none", "doc": "The absent value for a `T?` binding (`const x Node? = P.none`).", "doc_zh": "`T?` 绑定的空值（如 `const x Node? = P.none`）。"},
        ], note="Optional values narrow to `T` inside `if value != P.none` (or equality checks against `P.none`) branches.")
    add("Exception", "Exception", "struct",
        "The language's one exception struct. There is no catch: raising ends the process (or fails one test process under `emo test`). Construct an exception only as the operand of `raise` (or with `:raise`).",
        "语言唯一的异常 struct。语言没有 `catch`：抛出即终止进程（`emo test` 下终止对应测试）。异常只能作为 `raise` 的操作数构造（或使用 `:raise` 糖）。",
        "/intro/syntax/", fields=[
            {"name": "message", "type": "String", "doc": "The failure message.", "doc_zh": "错误消息文本。"},
            {"name": "data", "type": "Map", "doc": "Machine-readable context map attached with `with_data` (empty map by default).", "doc_zh": "通过 `with_data` 附带、可供程序读取的上下文 map（默认是空 map）。"},
        ], constructors=[
            _m("Exception.new", ps(("message", "String")), "Exception", "Builds an exception with `message`; write `raise Exception.new(...)` so it is raised immediately.", "构造带 `message` 的异常；写成 `raise Exception.new(...)` 使其立即抛出。"),
            _m("Exception.with_data", ps(("message", "String"), ("data", "Map")), "Exception", "Builds an exception carrying `data` alongside `message`; use as the operand of `raise`.", "构造同时携带 `message` 和 `data` 的异常；作为 `raise` 的操作数使用。"),
        ])
    add("Pid", "Pid", "scalar",
        "Process identifier on the scheduler, returned by `self_pid()` and spawn operations. Send messages with `target <- message`.",
        "调度器上的进程标识，由 `self_pid()` 和进程创建操作返回。用 `target <- message` 发送消息。",
        "/intro/concurrency/")
    add("TcpConn", "TcpConn", "handle",
        "Open TCP (or TLS/Unix stream) connection handle returned by `net` functions and accepted sockets. Low-level methods return `(R, ...)` for IO failures.",
        "打开的 TCP（或 TLS/Unix 流）连接句柄，由 `net` 函数或 `accept` 返回。底层 IO 方法用 `(R, ...)` 返回失败。",
        None, [
            _m("read_line", [], "(R, String)", "Reads one line; returns `(R.ok, line)` or `(R.error, reason)`.", "读取一行；返回 `(R.ok, line)` 或 `(R.error, reason)`。"),
            _m("read_exactly", ps(("n", "Int64")), "(R, String)", "Reads exactly `n` bytes as a string or returns `(R.error, reason)`.", "精确读取 `n` 个字节组成字符串，或返回 `(R.error, reason)`。"),
            _m("read_all", [], "(R, String)", "Reads until end of stream; returns `(R.ok, text)` or `(R.error, reason)`.", "读到流结束；返回 `(R.ok, text)` 或 `(R.error, reason)`。"),
            _m("write", ps(("data", "String")), "(R, TcpConn)", "Writes all of `data`; returns `(R.ok, conn)` or `(R.error, reason)`.", "写出 `data` 的全部字节；返回 `(R.ok, conn)` 或 `(R.error, reason)`。"),
            _m("close", [], "(R, TcpConn)", "Closes the connection.", "关闭连接。"),
            _m("set_timeout", ps(("seconds", "Float64")), "TcpConn", "Sets the socket timeout budget in seconds and returns the connection.", "设置套接字超时预算（秒）并返回该连接。"),
        ])
    add("TcpListener", "TcpListener", "handle",
        "Listening TCP socket handle returned by `net.listen` or `net.listen_tls`.",
        "TCP 监听套接字句柄，由 `net.listen` 或 `net.listen_tls` 返回。",
        None, [
            _m("accept", [], "(R, TcpConn)", "Accepts the next incoming connection.", "接受下一个传入连接。"),
            _m("port", [], "Int64", "Local port the listener is bound to.", "监听器绑定的本地端口。"),
            _m("close", [], "(R, TcpListener)", "Closes the listening socket.", "关闭监听套接字。"),
            _m("set_timeout", ps(("seconds", "Float64")), "TcpListener", "Sets the accept timeout budget in seconds.", "设置 `accept` 的超时预算（秒）。"),
        ])
    add("UdpSocket", "UdpSocket", "handle",
        "UDP socket handle returned by `net.udp_bind`.",
        "UDP 套接字句柄，由 `net.udp_bind` 返回。",
        None, [
            _m("send_to", ps(("host", "String"), ("port", "Int64"), ("data", "String")), "(R, UdpSocket)", "Sends a datagram to `host:port`.", "向 `host:port` 发送一个数据报。"),
            _m("recv_from", [], "(R, (String, String, Int64))", "Receives a datagram as `(R.ok, (data, host, port))` or `(R.error, reason)`.", "接收一个数据报，成功时返回 `(R.ok, (data, host, port))`，失败返回 `(R.error, reason)`。"),
            _m("port", [], "Int64", "Local bound port.", "本地绑定端口。"),
            _m("close", [], "(R, UdpSocket)", "Closes the socket.", "关闭套接字。"),
            _m("set_timeout", ps(("seconds", "Float64")), "UdpSocket", "Sets receive timeout in seconds.", "设置接收超时（秒）。"),
        ])
    add("Ref", "Ref", "special",
        "Rooted GC heap reference used with the `heap_*` memory doors on targets that expose the collector heap (`c`, `riscv64`, and the interpreter). See `docs/gc-heap.md`.",
        "与 `heap_*` 内存门配合使用的 GC 根引用，仅在开放收集器堆的目标（`c`、`riscv64` 和解释器）上可用。详见 `docs/gc-heap.md`。",
        None)
    add("Void", "Void", "special",
        "Return type of a function or method that returns no value — either an explicit `: Void` return annotation or an omitted return type.",
        "无返回值函数/方法的返回类型——显式标注 `Void` 或省略返回类型都表示 `Void`。",
        "/intro/syntax/")
    add("Any", "Any", "special",
        "Top type: every value conforms to `Any`. Methods other than `is` and `to_string` are refused on `Any` until `is` narrows it.",
        "顶类型：任何值都符合 `Any`。在通过 `is` 窄化之前，`Any` 上只能调用 `is` 和 `to_string` 等方法检查规则允许的操作。",
        "/intro/type-system/")
    add("Block", "Block", "special",
        "Callback value type: `Block` for an untyped callback or `Block[(P1, P2), R]` for declared parameter and return types. Call with `f(...)` or pass an arrow block `-> (x P1) { ... }` / `-> { ... }`.",
        "回调值类型：裸 `Block` 表示未显式约束签名的回调，`Block[(P1, P2), R]` 显式声明参数与返回类型。用 `f(...)` 调用，或传箭头块 `-> (x P1) { ... }` / `-> { ... }`。",
        "/intro/syntax/", note="`Block` values are callable, passable, and storable, but do not have `.length`, `.is`, or `.to_string` methods.")
    add("Syntax", "Syntax", "special",
        "Compile-time syntax tree value available only inside a `// #macro` macro definition (`// #macro` defs take leading scalar parameters, one trailing `Syntax` parameter, and return `Syntax`).",
        "仅在 `// #macro` 宏定义内可用的编译期语法树类型（宏定义接收前导标量参数、最后一个 `Syntax` 参数并返回 `Syntax`）。",
        "/intro/macros/")
    return types


def merge_table_docs(types, table_docs):
    for t in types:
        td = table_docs.get(t["key"], {})
        for m in t["methods"]:
            extra = td.get(m["name"])
            if extra:
                if not m.get("doc") or m["doc"] == "Returns the ordinary text rendering of the receiver.":
                    m["doc"] = extra["doc"]
                if m.get("doc_zh") == m.get("doc") or not m.get("doc_zh"):
                    m["doc_zh"] = extra["doc_zh"]
        # Prefer localized table descriptions on methods where the table
        # is more specific than a generic universal note.
        for m in t["methods"]:
            extra = td.get(m["name"])
            if extra and m["name"] not in ("to_string", "is"):
                if extra.get("doc_zh"):
                    m["doc_zh"] = extra["doc_zh"]
    return types
