# List

`List` is a double-ended queue that mutates in place: push and pop at either end. Where an `ArrayBuilder` only grows and hands out an array, a `List` is the container things leave again — a queue, a stack, a worklist.

## The surface

| Form | Answers | What it does |
| --- | --- | --- |
| `List.new(array)` | `List` | copies the array's elements into a fresh deque, front to back |
| `q.push_front(x)`, `q.push_back(x)` | `List` | insert at an end and answer the list, so they chain |
| `q.pop_front()`, `q.pop_back()` | the element | remove the end's element and answer it |
| `q.to_array()` | `Array[T]` | a fresh array of the elements front to back; the list stays intact |
| `q.length()` | `Int64` | the number of elements |

The type is spelled `List[T]`, where `T` is the element type. The ends
are the whole interface; the one read is `to_array()` — a copy — and
there is no indexing (`q[0]` is a compile error) and no `get`.

`List` runs on every hosted target; the `riscv64` target does not carry it yet.

## A queue

First in, first out: enter at the back, leave from the front.

```emo run id=list-queue
const q = List.new([])
q.push_back("a")
q.push_back("b")
q.push_back("c")
println(q.pop_front())
println(q.pop_front())
println(q)
```

```output
a
b
List[c]
```

## A stack

Last in, first out: the same end both ways.

```emo run id=list-stack
const s = List.new([1, 2, 3])
println(s.pop_back())
s.push_back(4)
println(s.pop_back())
println(s)
```

```output
3
4
List[1, 2]
```

## A worklist

A `List` is one object with many names, so a loop can drain it in place:

```emo run id=list-worklist
const todo = List.new([3])
todo.push_front(2).push_front(1)
println(todo)
while todo.length() > 0 {
  println(todo.pop_back())
}
```

```output
List[1, 2, 3]
3
2
1
```

`println` renders a list as `List[...]`, its elements comma-separated.

## The array is only a source

`List.new` takes the array once and keeps nothing of it: the two never see each other's changes. This is the opposite of `ArrayBuilder.to_array`, which copies on the way *out*.

```emo run id=list-copy
const src = [1, 2]
const q = List.new(src)
q.push_back(3)
println(src)
println(q)
```

```output
[1, 2]
List[1, 2, 3]
```

## Reading the list out

`to_array()` copies the elements front to back into a fresh array, and
the list stays intact — a push after the copy leaves the array it
already returned untouched:

```emo run id=list-to-array
const q = List.new(["a", "b"])
const xs = q.to_array()
println(xs)
q.push_back("c")
println(xs)
println(q)
```

```output
[a, b]
[a, b]
List[a, b, c]
```

Like `ArrayBuilder.to_array`, it copies once per call; the array is a
snapshot at the moment of the call.

## The element type

`List.new([1, 2])` is a `List[Int64]` from its first line, and every push is checked against it:

```emo no-run id=list-push-refuses
const q = List.new([1, 2])
q.push_back("x")    // error[E4004]: `push_back` expects Int64, got String
```

A list holds one element type, like an array. `List[Any]` names the top type as its element type, so it may hold values of different types; a read is `Any`, usable only after an `is` test narrows it. A list born from an empty array has no element type yet: declare it — on the binding, `const q List[Int64] = List.new([])`, or on a parameter, `def drain(q List[Int64])` — or let the first push pin a `const` binding:

```emo run id=list-empty-pin
const q = List.new([])
q.push_back(1)
q.push_back(2)
println(q)
```

```output
List[1, 2]
```

A `var` born empty, a field, or a value narrowed by `is(List)` has no pinned element type: pushing into one refuses with `` `push_back` needs a known element type `` until a type is declared. A bare `List` parameter is refused; write `List[T]`. Unlike elements are a tuple's job (or an explicit `List[Any]`), not a pinned list's:

```emo no-run id=list-unlike
const q = List.new([])
q.push_back(1)
q.push_back("two")    // error[E4004]: `push_back` expects Int64, got String
```

## Equality and aliases

`==` compares element by element, and an alias sees every push and pop:

```emo run id=list-equal
const a = List.new([1, 2])
const b = List.new([1, 2])
println(a == b)
b.push_back(3)
println(a == b)
const same = a
same.push_back(3)
println(a == b)
```

```output
true
false
true
```

A function that pops through its parameter drains the caller's list:

```emo run id=list-drain
def drain(q List[Int64]) Int64 {
  var sum = 0
  while q.length() > 0 {
    sum = sum + q.pop_front()
  }
  return sum
}

const q = List.new([1, 2, 3])
println(drain(q))
println(q.length())
```

```output
6
0
```

## What refuses

| Written | The diagnostic | Where |
| --- | --- | --- |
| `List.new()` | `` `List.new` expects 1 argument, got 0 `` (E4009) | at the check |
| `List.new("nope")` | `` `List.new` expects an Array, got String `` (E4004) | at the check |
| `q[0]` | `` List[Int64] does not support indexing `` (E4004) | at the check |
| `q.get(0)` | `` NoMethodError: `List[Int64]` has no method `get` `` (E4001) | at the check |
| `q.pop_front()` on an empty list | `` `pop_front` on an empty List `` (E3004) | at the run |

Popping an empty list is the one runtime error: test `q.length() > 0` first, the way the worklist and the drain above do.

## Across processes

Sending a list to another process delivers a snapshot copy; the sender's later pushes stay its own.

```emo run id=list-send
def sender(boss Pid, q List[Int64]) {
  q.push_back(2)
  boss <- q
  q.push_back(3)
  boss <- q
}

def take() {
  receive {
    got then { println(got) }
  }
}

const me = self_pid()
do sender(me, List.new([1]))
take()
take()
```

```output
List[1, 2]
List[1, 2, 3]
```

## Choosing the container

- Collecting elements to hand out as one array: `ArrayBuilder`.
- A run of values that leave in an order of their own — a queue, a stack, a worklist: `List`.
- A fixed set reached by position: `Array`.

## See also

- `emo man ArrayBuilder` — the growing array
- `emo man Array` — the fixed-length array `List.new` reads
