# Tuple

A tuple is a fixed group of values of any kinds — `(1, "one")` — immutable once made. It is how a function answers several values at once.

## The surface

| Form | What it is |
| --- | --- |
| `(a, b, c)` | a tuple value; each element may be of any type |
| `t[i]` | the element at `i`, counting from 0 — the index is a literal, checked at compile time |
| `t.length()` | the number of elements, an `Int64` |
| `const (a, b) = t` | destructuring: binds each name to its element |

The type is written `(Int64, String)` — the element types in order, in parentheses. A tuple does not mutate: there is no `t[i] = v`, no `append`, and no `sort`. A tuple is not an Array.

## Reading a tuple

```emo run id=tuple-read
const pair = (1, "one")
println(pair)
println(pair.length())
println(pair[0])
println(pair[1])
```

```output
(1, "one")
2
1
"one"
```

`println` renders a tuple as `(a, b, c)`, its elements comma-separated, with every String element quoted and escaped.

## Destructuring

A binding pattern takes the tuple apart in one line:

```emo run id=tuple-destructure
const pair = (7, "seven")
const (n, label) = pair
println(n + 1)
println(label)
```

```output
8
"seven"
```

A pattern that does not fit the tuple is a compile error when the types say so, and a runtime error otherwise — the `case` rule.

## Answering several values

A function declares its several answers as a tuple type and returns them as one tuple; the caller destructures:

```emo run id=tuple-return
def min_max(xs Array[Int64]) (Int64, Int64) {
  var lo = xs[0]
  var hi = xs[0]
  for var i = 1; i < xs.length(); i = i + 1 {
    if xs[i] < lo {
      lo = xs[i]
    }
    if xs[i] > hi {
      hi = xs[i]
    }
  }
  return (lo, hi)
}

const (lo, hi) = min_max([4, 1, 9, 3])
println("${lo} ${hi}")
```

```output
"1 9"
```

The tuple may be kept whole instead — `const both = min_max([7, 2])` — and read by index.

## The type

A parameter and a return declare a tuple's element types; a binding may too, on the name or on the pattern:

```emo run id=tuple-type
const pair (Int64, String) = (7, "seven")
const (n, label) (Int64, String) = pair

def show(p (Int64, String)) String {
  return "${p[1]}: ${p[0]}"
}

println(show(pair))
println(n.to_float64())
println(label.length())
```

```output
"seven: 7"
7.0
5
```

Each name destructured under a declared type carries its own element's type.

## Nesting

A tuple may hold tuples and arrays; reading nests directly:

```emo run id=tuple-nesting
const nested = ((1, 2), (3, 4))
println(nested.length())
println(nested[1][0])
println(nested[0])
```

```output
2
3
(1, 2)
```

## Equality

`==` compares element by element, length first:

```emo run id=tuple-equal
println((1, "a") == (1, "a"))
println((1, "a") == (1, "b"))
println((1, 2) == (1, 2, 3))
```

```output
true
false
false
```

## What refuses

| Written | The diagnostic | Where |
| --- | --- | --- |
| `pair[2]` on two elements | `` tuple index 2 is out of bounds for (Int64, Int64) `` (E4006) | at the check |
| `pair[0] = 9` | `` `a[i] = v` assigns into an Array, got (Int64, Int64) `` (E4004) | at the check |
| `const (a, b) = (1, 2, 3)` | `` a 2-element tuple pattern cannot match (Int64, Int64, Int64) `` (E4013) | at the check |
| `const one = (5,)` | `` tuples do not take a trailing comma `` (E2004) | at the check |
| `pair.append(3)` | `` NoMethodError: `(Int64, Int64)` has no method `append` `` (E4001) | at the check |
| `:foreach x in pair { ... }` | `` `:foreach` expects an Array, got (Int64, Int64) `` (E4004) | at the check |

A tuple's length is known to the compiler, so an index past the end is caught at the check — where an Array's is caught at the run.

## See also

- `emo man Array` — the fixed-length sequence whose slots do mutate
- `docs/intro/syntax.md` — bindings and patterns
