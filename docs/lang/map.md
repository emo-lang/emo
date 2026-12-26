# Map

`Map` is the mutable, insertion-ordered hash table: values by key, in the order the keys were first inserted.

## The surface

| Form | Answers | What it does |
| --- | --- | --- |
| `{ "a": 1, "b": 2 }` | `Map` | a literal; each pair is a key and a value |
| `Map.new((k1, v1), (k2, v2))` | `Map` | built from `(key, value)` pairs; `Map.new()` is empty |
| `m.get(k)` | the value | the value at `k` — a missing key is a runtime error |
| `m.set(k, v)` | `Map` | inserts or replaces and answers the map |
| `m.has(k)` | `Bool` | whether the key is present |
| `m.remove(k)` | `Map` | removes the key and answers the map; a key that is absent changes nothing |
| `m.length()` | `Int64` | the number of entries |
| `m.keys()`, `m.values()` | `Array[K]`, `Array[V]` | in insertion order |

The type is spelled `Map[K, V]`. A key is one of the six scalars — `String`, `Int64`, `Byte`, `Bool`, `Char`, `Float64`; anything else is an error. Indexing is refused — `m["k"]` does not compile — because `get` is the door that says what a missing key does.

## A literal

```emo run id=map-literal
const ages = { "alice": 30, "bob": 25 }
println(ages.get("alice"))
println(ages.length())
println(ages.keys())
println(ages.values())
```

```output
30
2
["alice", "bob"]
[30, 25]
```

## `set`, `has`, and `remove`

`set` answers the map, so a change can be printed in place. A replacement keeps its key's position:

```emo run id=map-set
const ages = { "alice": 30 }
ages.set("bob", 25)
ages.set("alice", 31)
println(ages.has("bob"))
println(ages.has("carol"))
println(ages.remove("alice"))
println(ages.remove("carol"))
```

```output
true
false
{"bob": 25}
{"bob": 25}
```

`println` renders a map as `{key: value, ...}` in insertion order, every String key and value quoted and escaped.

## Insertion order

A key keeps the position of its first insertion across updates; a removed key that returns is new again:

```emo run id=map-order
const m = Map.new(("a", 1), ("b", 2), ("c", 3))
m.remove("b")
m.set("d", 4)
m.set("a", 10)
println(m.keys())
```

```output
["a", "c", "d"]
```

## A missing key

`get` on an absent key is a runtime error, so ask `has` first whenever the key may be absent:

```emo no-run id=map-missing
const ages = { "alice": 30 }
println(ages.get("bob"))    // at the run: error[E3004]: no key "bob" in this Map
```

```emo run id=map-has
const ages = { "alice": 30 }
if ages.has("bob") {
  println(ages.get("bob"))
} else {
  println("no bob")
}
```

```output
"no bob"
```

## Keys beyond strings

Any of the six scalars keys a map, and a mixed-key map is ordinary:

```emo run id=map-int-keys
const by_code = Map.new((200, "ok"), (404, "missing"))
by_code.set(500, "server error")
println(by_code.get(404))
println(by_code.keys())
```

```output
"missing"
[200, 404, 500]
```

## Walking the entries

`keys()` answers an array, so the `for` loop is the walk:

```emo run id=map-iterate
const ages = { "alice": 30, "bob": 25 }
const names = ages.keys()
for var i = 0; i < names.length(); i = i + 1 {
  println("${names[i]} is ${ages.get(names[i])}")
}
```

```output
"alice is 30"
"bob is 25"
```

## The types

A literal types its map from its entries — `{ "alice": 30 }` is a `Map[String, Int64]` — and `set` is checked against it:

```emo no-run id=map-set-refuses
const ages = { "alice": 30 }
ages.set("bob", "twenty")    // error[E4004]: `set` expects Int64, got String
```

A map is not held to one value type. A literal whose values differ is a map of any values, and nothing read from it or set into it is checked:

```emo run id=map-unlike-values
const entry = { "name": "alice", "age": 30, "admin": true }
entry.set("note", "pending")
println(entry.get("name"))
println(entry.get("age") + 1)
```

```output
"alice"
31
```

A heterogeneous Map has no key or value element type, so `keys()` and `values()` refuse it — an array always holds one known element type. Declare the Map's types (`Map[String, Int64]`) to enumerate it, or read entries with `get`:

```emo no-run id=map-values-refuses
const entry = { "name": "alice", "age": 30 }
const vs = entry.values()    // error[E4004]: `values` needs a Map whose value type is known; declare it, e.g. `Map[String, Int64]` — a heterogeneous Map has no value element type
```

A map built empty takes its types from a declaration — the binding's, `const ages Map[String, Int64] = Map.new()`, or a parameter's:

```emo run id=map-param
def bump(scores Map[String, Int64], name String) Map[String, Int64] {
  if scores.has(name) {
    return scores.set(name, scores.get(name) + 1)
  }
  return scores.set(name, 1)
}

const scores = Map.new()
println(bump(scores, "ada"))
println(bump(scores, "ada"))
println(scores)
```

```output
{"ada": 1}
{"ada": 2}
{"ada": 2}
```

The map is one object: what `bump` sets through its parameter is in the caller's `scores`. A bare `Map` parameter takes any keys and values.

## A value reached through `get`

An element assignment's base is a name or a field chain, so bind the value before changing it in place:

```emo run id=map-nested
const table = { "rows": [1, 2] }
const rows = table.get("rows")
rows[0] = 9
println(table.get("rows"))
```

```output
[9, 2]
```

## Equality

`==` compares entries, whatever their order:

```emo run id=map-equal
println({ "a": 1, "b": 2 } == Map.new(("b", 2), ("a", 1)))
println({ "a": 1 } == { "a": 2 })
```

```output
true
false
```

## What refuses

| Written | The diagnostic | Where |
| --- | --- | --- |
| `ages["alice"]` | `` a Map does not support indexing; use `get` `` (E4004) | at the check |
| `ages.get(1)` on a `Map[String, Int64]` | `` `get` expects String, got Int64 `` (E4004) | at the check |
| `Map.new("a")` | `` `Map.new` takes (key, value) pairs, got String `` (E4009) | at the check |
| `ages.delete("alice")` | `` NoMethodError: `Map[String, Int64]` has no method `delete` `` (E4001) | at the check |
| `m.set([1], "x")` on an open map | `` a map key must be a String, Int64, Byte, Bool, Char, or Float64; got Array `` (E3001) | at the run |
| `m.get("absent")` | `` no key "absent" in this Map `` (E3004) | at the run |

## Across processes

Sending a map to another process delivers a snapshot copy; the sender's later changes stay its own.

```emo run id=map-send
def sender(boss Pid, m Map) {
  m.set("sent", true)
  boss <- m
  m.set("after", true)
  boss <- m
}

def take() {
  receive {
    got then { println(got.keys()) }
  }
}

const me = self_pid()
do sender(me, Map.new())
take()
take()
```

```output
["sent"]
["sent", "after"]
```

## See also

- `emo man Array` — what `keys()` and `values()` answer
- `emo man List`, `emo man ArrayBuilder` — the other mutable containers
