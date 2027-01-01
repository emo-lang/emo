/* The Emo C runtime — hosted profile: libc plus these sources. The
   compiler emits one main.c per program, compiles it next to
   emo_c_runtime.c, and links a standalone binary with the system cc
   (plan/step-23-c-target.md). This file carries hosted startup,
   println, the integer core's wrap-around helpers (T23.2), the scalar
   runtime (T23.3), and the dynamic value model (T23.4): one tagged
   word per value, 8-byte-aligned heap cells, boxed Int64/Float64
   two-word cells, Bool/Char immediates. Structs, enums, interfaces,
   and closures extend the cell kind set in T23.5, and step 49 extends
   the T23.5 refcounting to every cell kind: each cell is malloc'd
   with a refcount header and freed at zero, while the bump allocator
   serves only native transient buffers. */

#ifndef EMO_C_RUNTIME_H
#define EMO_C_RUNTIME_H

#include <inttypes.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

/* Generated metadata tables an unused interface leaves unreferenced. */
#if defined(__GNUC__)
#define EMO_META_UNUSED __attribute__((unused))
#else
#define EMO_META_UNUSED
#endif

/* A String in native (typed) positions: length-prefixed bytes, no
   NUL terminator — one is added only when a string crosses the FFI
   boundary (T23.8). Passed by value; literals are (emo_str){len,
   "..."} compound literals. */
typedef struct {
  int64_t len;
  const char *bytes;
} emo_str;

/* ---- The dynamic value model (T23.4) ----

   One machine word. Low three bits:
     000  a pointer to an 8-byte-aligned cell (kind in the header)
     001  a Bool immediate (false = 0b0001, true = 0b1001)
     011  a Char immediate (codepoint in bits 3 and up)

   A cell is [header][payload...]: the header word holds the kind.
   Int64 and Float64 are boxed two-word cells — header plus payload —
   because the full 2⁶⁴ bit patterns must be representable, so
   neither is an immediate (and there is no NaN-boxing). An immediate
   is never a valid pointer, so a future precise collector can walk
   the heap without layout churn. */
typedef uintptr_t emo_value;

enum emo_kind {
  EMO_INT64 = 1,
  EMO_FLOAT64,
  EMO_STRING,
  EMO_TUPLE,
  EMO_ARRAY,
  EMO_BOX,
  EMO_ATOMIC,
  EMO_INSTANCE,
  EMO_ENUM,
  EMO_CLOSURE,
  EMO_BYTES,
  EMO_LIST,
  EMO_PID,
  EMO_MAP,
  EMO_BUILDER,
  EMO_REF,
  EMO_TCP_CONN,
  EMO_TCP_LISTENER,
  EMO_UDP_SOCKET
};

/* A struct's compile-time vtable: every generated program defines one
   static vtable per struct (T23.5), stored in the instance cell.
   Identity is vtable-pointer equality; `is(Interface)` matches
   structurally against the method name/arity list. */
typedef struct {
  const char *method_name;
  int32_t method_arity; /* parameters, self excluded */
  /* The dynamic-convention thunk for runtime dispatch (interface and
     Unknown receivers): NULL on interface contract entries. */
  emo_value (*thunk)(emo_value self, const emo_value *args);
} emo_method_sig;

typedef struct {
  const char *struct_name; /* the source-level display name */
  int64_t method_count;
  const emo_method_sig *methods;
  int64_t field_count;
  const char *const *field_names; /* init-assignment order */
  bool is_class; /* class references compare by identity and render bare */
} emo_vtable;

/* An interface's compile-time contract: the shape `is(Interface)`
   matches against. */
typedef struct {
  const char *interface_name;
  int64_t method_count;
  const emo_method_sig *methods;
} emo_iface;

/* A closure's code: the canonical dynamic calling convention — the
   closure word itself plus the arguments as dynamic words. The
   emo_closure_callN helpers pack the arguments. */
typedef emo_value (*emo_closure_fn)(emo_value closure, const emo_value *args);

/* ---- Hosted startup and println ---- */

/* Every generated main calls this first. The scheduler's
   initialization hooks in here (T23.9). */
void emo_startup(void);

/* A measurement probe (the T49.4 gate): the arena's live byte count.
   A render-shaped loop on the c target holds this flat. */
int64_t emo_arena_bytes(void);

/* println over stdio, one line per value. The integer form is exact
   over the full Int64 range, INT64_MIN included. */
void emo_println_str(emo_str s);
void emo_println_i64(int64_t v);
void emo_println_f64(double v);
void emo_println_bool(bool v);
void emo_println_char(int32_t v);
void emo_println_byte(uint8_t v);
void emo_println_pid(int64_t v);

/* The scalar renderings a string interpolation and to_string() lower
   to. The Float64 rule matches the interpreter's emo_to_string:
   integral magnitudes below 1e16 keep one decimal ("2.0"); anything
   else goes through %g (six significant digits, exponent form below
   1e-4 and at 1e6 and above, two-digit signed exponent). */
emo_str emo_str_from_i64(int64_t v);
emo_str emo_str_from_f64(double v);
emo_str emo_str_from_bool(bool v);
emo_str emo_str_from_char(int32_t v);

/* Concatenation and content equality. */
emo_str emo_str_concat(emo_str a, emo_str b);
bool emo_str_eq(emo_str a, emo_str b);

/* The FFI boundary (T23.8): a String crossing OUT gets a
   NUL-terminated copy (the length prefix does not survive the C
   ABI); a char * coming IN is copied into a cell. */
const char *emo_str_cstr(emo_str s);
emo_str emo_str_from_cstr(const char *cs);

/* A Bytes crossing OUT (the emo-db byte view, D10): the C side
   receives a borrowed view of the cell's inline bytes, valid for the
   duration of the call only — it must not retain `data`. The same
   view carries an out-parameter: the callee writes up to `len` bytes
   through `data`, and the Emo side owns the buffer. */
typedef struct {
  unsigned char *data;
  int64_t len;
} emo_bytes_view;

/* ---- The dynamic world (T23.4) ---- */

/* Boxing: a native scalar into the dynamic world. String copies its
   bytes into a cell; Bool and Char are immediates. */
emo_value emo_box_i64(int64_t v);

/* ---- The GC heap's doors (docs/gc-heap.md): the arena, the binding
   of header offsets to blocks, and the checked access. The allocator
   and the collector are the gc package's own Emo code. ---- */
int64_t emo_gc_heap_new(int64_t words);
int64_t emo_gc_heap_load(int64_t addr);
void emo_gc_heap_store(int64_t addr, int64_t w);
int64_t emo_gc_heap_carve(int64_t addr, int64_t n, int64_t kind);
void emo_gc_heap_release(int64_t h);
int64_t emo_gc_heap_rebind(int64_t h, int64_t addr);
emo_value emo_gc_heap_slide(emo_value pairs);
int64_t emo_gc_heap_float_bits(double f);
double emo_gc_heap_bits_float(int64_t w);
int64_t emo_gc_struct_get(int64_t h, int64_t i);
void emo_gc_struct_set(int64_t h, int64_t i, int64_t w);
int64_t emo_gc_array_len(int64_t h);
int64_t emo_gc_array_get(int64_t h, int64_t i);
void emo_gc_array_set(int64_t h, int64_t i, int64_t w);
int64_t emo_gc_block_kind(int64_t h);
int64_t emo_gc_block_size(int64_t h);
int64_t emo_gc_float_array_get(int64_t h, int64_t i);
void emo_gc_float_array_set(int64_t h, int64_t i, int64_t w);
emo_value emo_gc_ref_new(int64_t w);
int64_t emo_gc_ref_read(emo_value r);
void emo_gc_ref_write(emo_value r, int64_t w);
emo_value emo_gc_ref_roots(void);
emo_value emo_gc_heap_blocks(void);
int64_t emo_gc_heap_words(void);
emo_value emo_box_f64(double v);
emo_value emo_box_str(emo_str s);
emo_value emo_vbool(bool v);
emo_value emo_vchar(int32_t v);
emo_value emo_vbyte(uint8_t v);
emo_value emo_vvoid(void);

/* Unboxing: the dynamic world into a native scalar. A wrong-kind
   word is a runtime type error: printed like the interpreter's and
   the process exits 70. */
int64_t emo_unbox_i64(emo_value v);
double emo_unbox_f64(emo_value v);
emo_str emo_str_of(emo_value v); /* borrows the cell's bytes */
bool emo_bool_of(emo_value v);
bool emo_bool_dyn(emo_value v, const char *op);
bool emo_not_dyn(emo_value v);
int32_t emo_char_of(emo_value v);
uint8_t emo_byte_of(emo_value v);

/* Tuples, arrays, and Box. Tuples and arrays are value-semantic:
   the constructors copy the element words and equality is
   structural. A Box is the one identity: replace writes through it. */
emo_value emo_tuple_new(int64_t arity, emo_value *elems);
emo_value emo_array_new(int64_t len, emo_value *elems);
emo_value emo_array_append(emo_value arr, emo_value v); /* value semantics: a new array */
emo_value emo_array_sort(emo_value arr, int64_t mode); /* value semantics: a new array; the mode picks the compare, the emitter's static element type or the dynamic table's inference */
void emo_array_set(emo_value arr, int64_t i, emo_value v); /* mutates in place */
emo_value emo_box_new(emo_value v);
emo_value emo_box_read(emo_value box);
emo_value emo_box_replace(emo_value box, emo_value v);

/* The Atomic cell — Box's synchronized sibling (CHECK.md, the atomic
   memory model). The same one-payload shape; every access goes through
   the __atomic builtins at sequential consistency. Copying an Atomic
   shares the cell: emo_deep_copy passes it through like a Pid. */
emo_value emo_atomic_new(emo_value v);
emo_value emo_atomic_load(emo_value cell);
emo_value emo_atomic_store(emo_value cell, emo_value v);
emo_value emo_atomic_exchange(emo_value cell, emo_value v);
emo_value emo_atomic_compare_exchange(emo_value cell, emo_value expected,
                                      emo_value fresh);
emo_value emo_atomic_fetch_add(emo_value cell, emo_value v);
emo_value emo_atomic_fetch_sub(emo_value cell, emo_value v);
emo_value emo_atomic_fetch_and(emo_value cell, emo_value v);
emo_value emo_atomic_fetch_or(emo_value cell, emo_value v);
emo_value emo_atomic_fetch_xor(emo_value cell, emo_value v);
void emo_atomic_fence(void);

/* The List deque: an identity, like a Box — mutation is visible through
   every alias. A doubly-linked node chain gives O(1) push and pop at
   both ends; List.new copies an Array's elements, push returns the
   list, pop yields the element, and popping an empty List is the
   E3004 domain error. */
emo_value emo_list_new(emo_value arr);
emo_value emo_list_push_front(emo_value l, emo_value v);
emo_value emo_list_push_back(emo_value l, emo_value v);
emo_value emo_list_pop_front(emo_value l);
emo_value emo_list_pop_back(emo_value l);
emo_value emo_list_to_array(emo_value l);
int64_t emo_list_length(emo_value l);

/* The ArrayBuilder: a growable array under construction, an identity
   like a List. Push returns the builder (so pushes chain), get reads an
   element back, and to_array hands out a fresh Array copy — the builder
   stays free to grow without touching the array it already returned.
   Growth is the Map's amortized doubling; the superseded buffer frees
   at the growth, and release frees the last one with its elements. */
emo_value emo_builder_new(void);
emo_value emo_builder_push(emo_value b, emo_value v);
int64_t emo_builder_length(emo_value b);
emo_value emo_builder_get(emo_value b, int64_t i);
emo_value emo_builder_to_array(emo_value b);

/* The Map: a mutable, insertion-ordered hash table (chained buckets
   over an append-only entry array, so entries never move and the
   array order is the insertion order). Keys are the primitive types —
   String, Int64, Byte, Bool, Char, Float64 — validated at every
   insertion like the interpreter's. `set` inserts or replaces (a
   replacement keeps the key's position) and returns the map;
   `remove` unlinks when present and returns the map; `get` on a
   missing key is a runtime error. */
emo_value emo_map_new(int64_t npairs, emo_value *pairs);
emo_value emo_map_get(emo_value map, emo_value key);
emo_value emo_map_set(emo_value map, emo_value key, emo_value value);
bool emo_map_has(emo_value map, emo_value key);
emo_value emo_map_remove(emo_value map, emo_value key);
int64_t emo_map_length(emo_value map);
emo_value emo_map_keys(emo_value map);   /* an Array, insertion order */
emo_value emo_map_values(emo_value map); /* an Array, insertion order */

/* Instances (T23.5): the vtable rides in the cell; fields are
   dynamic words addressed by the compile-time field index. */
emo_value emo_instance_new(const emo_vtable *vt, int64_t nfields);
const emo_vtable *emo_vtable_of(emo_value instance);
emo_value emo_instance_field(emo_value instance, int64_t i);
void emo_set_field(emo_value instance, int64_t i, emo_value v);
bool emo_is_struct(emo_value instance, const emo_vtable *vt);
emo_value emo_field_by_name(emo_value instance, const char *name);
void emo_set_field_by_name(emo_value instance, const char *name, emo_value v);
bool emo_is_iface(emo_value instance, const emo_iface *ifc);
int emo_is_instance(emo_value v);
/* `x.is(Name)` over the builtin kind names: the value's own kind
   answers, the same rule the interpreter's runtime_is rides. */
bool emo_is_builtin(emo_value v, const char *name);
emo_value emo_check_param(emo_value v, const char *pname, const char *expected,
                          const char *kind, int64_t arity);

/* Reclamation (CHECK.md, the T23.5 gate; step 49): reference counting
   over every dynamic cell — the T23.5 identity discipline (instances,
   closures, Box) extended to the value families, so a value cell
   reaches refcount zero and frees, and an aggregate's release frees
   what it holds. The emitter owns the discipline: retain on capture
   into a longer-lived slot (bindings, fields — a barrier inside
   set_field/box_replace — closures, aggregates), release at
   binding-scope exit and on overwrite, and an autorelease pool
   draining at statement boundaries carries expression-internal
   temporaries. Cycles leak, documented. */
emo_value emo_retain(emo_value v); /* pass-through */
void emo_release(emo_value v);
emo_value emo_autorelease(emo_value v); /* pass-through: pools the word */
void emo_drain(void);
void emo_pool_enter(void); /* every generated body opens a frame pool */
void emo_pool_exit(void);  /* and closes it at every return */
int64_t emo_identity_live_count(void); /* a reclamation probe for tests;
                                          counts every live cell */

/* The dynamic builtin send: an untyped receiver answers through its
   vtable when it is an instance, and through the builtin that owns the
   method name otherwise. The receiver value is evaluated once. */
emo_value emo_dynamic_builtin(emo_value recv, const char *name, int64_t arity,
                              const emo_value *args);

/* Dynamic method dispatch: look the (name, arity) up in the
   receiver's vtable and call its thunk. A missing method is a
   runtime "message not understood" error. */
emo_value emo_send(emo_value recv, const char *name, int64_t arity,
                   const emo_value *args);

/* Sequence kind tests for pattern matching (the accessors themselves
   are fatal on the wrong kind; the tests short-circuit first). */
bool emo_is_tuple(emo_value v);

/* A case expression with no matching branch. */
void emo_no_match(void);

/* A destructured binding whose pattern missed: the initializer's message
   and the value that did not fit. */
void emo_binding_mismatch(const char *message, emo_value v);

/* An uncaught raise (T23.6): the root process renders the value like the
   interpreter's E3010 and exits 1; a spawned process's ends only that
   process, the interpreter's `Exit_raised`. `begin`/`catch`/`ensure`
   stays unscheduled, so nothing unwinds — a dead fiber is discarded and
   its pooled identities reclaimed from its frame chain. */
void emo_raise(emo_value v);

/* Enums (T23.5): a member is (enum name, member name), compared and
   rendered by name — no data on members (a carrying tag rides in a
   tuple). */
emo_value emo_enum_new(const char *enum_name, const char *member);
bool emo_enum_is(emo_value v, const char *enum_name, const char *member);

/* Closures (T23.5): [header][fn][captured...]. Creation and the
   call sites agree on the arity syntactically. */
emo_value emo_closure_new(emo_closure_fn fn, int64_t ncaps, const emo_value *caps);
emo_closure_fn emo_closure_fn_of(emo_value closure);
emo_value emo_closure_get(emo_value closure, int64_t i);
emo_value emo_closure_call0(emo_value f);
emo_value emo_closure_call1(emo_value f, emo_value a);
emo_value emo_closure_call2(emo_value f, emo_value a, emo_value b);
emo_value emo_closure_call3(emo_value f, emo_value a, emo_value b, emo_value c);
emo_value emo_closure_call4(emo_value f, emo_value a, emo_value b, emo_value c,
                            emo_value d);

/* Shared accessors: a tuple and an array index and measure alike. */
emo_value emo_index(emo_value v, int64_t i); /* bounds-checked */
int64_t emo_length(emo_value v);

/* Dynamic operations — the runtime dispatches the interpreter's
   semantics when the static type is Unknown. Arithmetic and
   comparisons require the same kind on both sides, `+` on two
   strings concatenates, and equality is structural. A mixed pair
   refuses with the interpreter's own sentence: the operator, the rule,
   and both kinds. */
emo_value emo_add_dyn(emo_value a, emo_value b);
emo_value emo_sub_dyn(emo_value a, emo_value b);
emo_value emo_mul_dyn(emo_value a, emo_value b);
emo_value emo_div_dyn(emo_value a, emo_value b);
emo_value emo_mod_dyn(emo_value a, emo_value b);
emo_value emo_neg_dyn(emo_value v);
double emo_add_f64(double x, double y);
double emo_sub_f64(double x, double y);
double emo_mul_f64(double x, double y);
double emo_div_f64(double x, double y);
double emo_fmod_f64(double x, double y);
emo_value emo_bnot_dyn(emo_value v);
emo_value emo_bit_and_dyn(emo_value a, emo_value b);
emo_value emo_bit_or_dyn(emo_value a, emo_value b);
emo_value emo_bit_xor_dyn(emo_value a, emo_value b);
emo_value emo_shl_dyn(emo_value a, emo_value b);
emo_value emo_shr_dyn(emo_value a, emo_value b);

#include <math.h>
bool emo_eq_dyn(emo_value a, emo_value b);
bool emo_lt_dyn(emo_value a, emo_value b);
bool emo_le_dyn(emo_value a, emo_value b);
bool emo_gt_dyn(emo_value a, emo_value b);
bool emo_ge_dyn(emo_value a, emo_value b);
int64_t emo_str_cmp(emo_value a, emo_value b); /* byte order, the sort's compare */

/* The one stringification rule over dynamic values: the scalar
   renderings, plus tuples "(a, b)", arrays "[a, b]", maps
   "{"k": v}" in debug form, Box as "<box>", enums by member name,
   instances as "#Name(field: value, ...)", and closures as "<block>"
   — matching the interpreter's emo_to_string. */
emo_str emo_to_string_dyn(emo_value v);
void emo_println_dyn(emo_value v);

/* printf: the C anchor of the format contract. Numeric conversions go
   through snprintf with a constructed C format; `%s` and `%c` render
   by hand over (len, bytes) strings. Wrong-kind or wrong-count
   arguments are fatal runtime errors. */
void emo_printf(emo_str fmt, emo_value args);

/* The to_string surface over a dynamic value: the rendered bytes copy
   into a fresh cell (the memstream transient dies inside). */
emo_value emo_to_string_cell(emo_value v);

/* Cell-native string builders (step 49): the result cell is allocated
   directly and the bytes copied in — no bump-arena intermediate. The
   operands are borrowed; the answer's claim is the caller's to pool. */
emo_value emo_cell_concat(emo_value a, emo_value b);
emo_value emo_cell_from_i64(int64_t v);
emo_value emo_cell_from_f64(double v);
emo_value emo_cell_from_char(int32_t v);
emo_value emo_cell_from_pid(int64_t v);
emo_value emo_cell_from_handle(int64_t fd, uintptr_t kind);
emo_value emo_cell_from_cstr(const char *cs);
emo_value emo_cell_substring(emo_value s, int64_t start, int64_t len);
emo_value emo_cell_lower(emo_value s);
emo_value emo_cell_upper(emo_value s);
emo_value emo_cell_trim(emo_value s);
emo_value emo_cell_split(emo_value s, emo_value sep); /* an Array of cells */
emo_value emo_cell_replace(emo_value s, emo_value needle,
                           emo_value replacement);
emo_value emo_cell_chars(emo_value s); /* one Char per scalar, an Array */

/* ---- The systems layer (T23.7) ---- */

/* Bytes: a fixed-length mutable byte buffer — [header][len][bytes...].
   All indices and values are Int64 at the surface; get zero-extends,
   set rejects values outside 0-255, the little-endian accessors bound
   the whole field, and the u16/u32 setters mask the value like the
   interpreter. */
emo_value emo_bytes_new(int64_t len);
int64_t emo_bytes_length(emo_value b);
int64_t emo_bytes_get(emo_value b, int64_t i);
int64_t emo_bytes_set(emo_value b, int64_t i, int64_t v); /* returns v */
emo_value emo_bytes_of_str(emo_value s); /* copies into a cell */
emo_str emo_str_of_bytes(emo_value b); /* borrows the cell's bytes */
emo_value emo_bytes_to_hex(emo_value b); /* a fresh lowercase-hex String */
emo_bytes_view emo_bytes_view_build(emo_value b); /* borrows the cell's bytes */

int64_t emo_bytes_get_u16_le(emo_value b, int64_t i);
int64_t emo_bytes_get_u32_le(emo_value b, int64_t i);
int64_t emo_bytes_get_u64_le(emo_value b, int64_t i);
int64_t emo_bytes_set_u16_le(emo_value b, int64_t i, int64_t v);
int64_t emo_bytes_set_u32_le(emo_value b, int64_t i, int64_t v);
int64_t emo_bytes_set_u64_le(emo_value b, int64_t i, int64_t v);

/* Shifts with the interpreter's rules: a negative count is a runtime
   error, a count at or past the width gives 0 (arithmetic `>>` gives
   the sign fill). */
int64_t emo_shl_i64(int64_t a, int64_t c);
int64_t emo_shr_i64(int64_t a, int64_t c);

/* Bit-casts. */
int64_t emo_f64_bits(double d);
double emo_f64_from_bits(int64_t bits);

/* The checked Byte constructor: E3004 on anything outside 0-255, the
   interpreter's own text. */
int64_t emo_byte_from_int64(int64_t v);

/* The Float64 method surface: the libm rounding/root functions the
   interpreter offers as methods. */
double emo_f64_sqrt(double x);
double emo_f64_floor(double x);
double emo_f64_ceil(double x);
double emo_f64_trunc(double x);

/* ---- Processes and the cooperative scheduler (T23.9) ----

   One OS thread; every Emo process is a ucontext fiber with its own
   stack. `do` spawns a fiber; `send` delivers to a FIFO mailbox, wakes
   the target and yields the sender's slice; `receive` scans the
   mailbox for the first message matching a branch (generated code owns
   the matching), parking the fiber when nothing matches. The policy
   mirrors emo_sched_det: a FIFO run queue, spawn enqueues the child
   without suspending the spawner, send re-queues the sender at the
   tail. */

int64_t emo_spawn_process(void (*entry)(void), int64_t nargs,
                          const emo_value *args);
int64_t emo_process_self_pid(void);
void emo_process_halt_current(void);
emo_value *emo_process_spawn_args(void); /* the current fiber's boxed args */
void emo_process_send(int64_t pid, emo_value message);
void emo_process_park_current(void); /* block on receive; rescans on wake */
void emo_scheduler_run(void); /* the loop; every generated main ends here */

/* Mailbox access for the generated selective receive. */
bool emo_mailbox_empty(void);
void *emo_mailbox_first(void);
void *emo_mailbox_next(void *m);
emo_value emo_msg_value(void *m);
void emo_mailbox_take_current(void *m);

/* Pids in the dynamic world: an EMO_PID cell. */
emo_value emo_box_pid(int64_t pid);
int64_t emo_unbox_pid(emo_value v);

/* Socket handles in the dynamic world: each socket kind boxes its fd
   payload under its own cell kind, so a handle that crossed a gradual
   position still answers its own `is` kind and never `is(Int64)`. */
emo_value emo_box_tcp_conn(int64_t fd);
emo_value emo_box_tcp_listener(int64_t fd);
emo_value emo_box_udp_socket(int64_t fd);
int64_t emo_unbox_tcp_conn(emo_value v);
int64_t emo_unbox_tcp_listener(emo_value v);
int64_t emo_unbox_udp_socket(emo_value v);

/* ---- Hosted IO (T23.10) ---- */

/* Files: the whole file in one call; failures print the interpreter's
   exception shape and exit 70. */
emo_value emo_file_read(emo_str path);
emo_value emo_file_write(emo_str path, emo_str contents);

/* TCP: a native position holds the fd; a dynamic position boxes it in
   the handle's own kind cell. Blocking reads park the fiber on
   readability — the scheduler polls the parked descriptors. The
   data-driven failures are values: (R.ok, handle) or (R.error, reason),
   the same tuple shape as the os calls. */
emo_value emo_net_listen(emo_str host, int64_t port);
int64_t emo_net_port(int64_t listener);
emo_value emo_net_accept(int64_t listener);
emo_value emo_net_connect(emo_str host, int64_t port, double timeout);
emo_value emo_net_read_line(int64_t fd);
emo_value emo_net_read_exactly(int64_t fd, int64_t n);
emo_value emo_net_read_all(int64_t fd);
emo_value emo_net_write(int64_t fd, emo_str data);
emo_value emo_net_close(int64_t fd, uintptr_t kind); /* (R.ok, handle) */
int64_t emo_net_set_timeout(int64_t fd, double seconds); /* returns fd */

/* Unix-domain sockets: the same handle-cell shape, the same
   cooperative parking, one address family different. */
emo_value emo_net_listen_unix(emo_str path);
emo_value emo_net_connect_unix(emo_str path, double timeout);

/* The fd passage and the shm tier (A18.7): one fd a call, the
   receiver answering (R, data, fd) with −1 when the read carried no
   name; the pool's client-side life is create, size, write-at —
   os_shm_open takes a path and answers an unlinked, seekable,
   mappable fd. */
emo_value emo_net_sendmsg_fd(int64_t fd, emo_str data, int64_t fd_to_pass);
emo_value emo_net_recvmsg_fd(int64_t fd, int64_t cap);
emo_value emo_os_shm_open(emo_str name);
emo_value emo_os_ftruncate(int64_t fd, int64_t size);
emo_value emo_os_pwrite(int64_t fd, emo_str data, int64_t offset);
emo_value emo_os_sleep_ms(int64_t ms);

/* The scheduler hooks: park the current fiber until its fd is
   readable (the reads), or writable (the TLS handshake's
   WANT_WRITE). */
void emo_net_wait_readable(int64_t fd);
void emo_net_wait_writable(int64_t fd);

/* The process environment's value for a name: the door the http
   package's proxy settings read. */
emo_value emo_net_env(emo_str name);

/* TLS (step 51): the three net TLS builtins. Without EMO_HAS_TLS the
   bodies are today's honest refusal; with it the handshake runs on
   the system OpenSSL/LibreSSL — the fence in the .c carries the
   hand-declared subset, the version floor, and the constants. */
emo_value emo_net_tls_connect(emo_str host, int64_t port, double timeout,
                              int insecure);
emo_value emo_net_tls_connect_with(emo_str host, int64_t port, double timeout,
                                   emo_str ca_file, emo_str cert_file,
                                   emo_str key_file, emo_str server_name,
                                   int insecure);
emo_value emo_net_tls_wrap(int64_t fd, emo_str server_name, emo_str ca_file,
                           emo_str cert_file, emo_str key_file, int insecure);
emo_value emo_net_listen_tls(emo_str host, int64_t port, emo_str cert_path,
                             emo_str key_path);
emo_value emo_net_listen_tls_with(emo_str host, int64_t port,
                                  emo_str cert_path, emo_str key_path,
                                  emo_str ca_file, int require_client_cert);

/* Strings: the interpreter's method set over length-prefixed bytes. */
emo_str emo_str_substring(emo_str s, int64_t start, int64_t len);
int64_t emo_str_index_of(emo_str s, emo_str needle);
bool emo_str_starts_with(emo_str s, emo_str prefix);
bool emo_str_ends_with(emo_str s, emo_str suffix);
bool emo_str_contains(emo_str s, emo_str str);
emo_str emo_str_lower(emo_str s);
emo_str emo_str_upper(emo_str s);
emo_str emo_str_trim(emo_str s);
int64_t emo_str_length(emo_str s);
int64_t emo_str_to_int64(emo_str s);
double emo_str_to_float64(emo_str s);
emo_value emo_str_split(emo_str s, emo_str sep); /* array of Strings */
emo_str emo_str_replace(emo_str s, emo_str needle, emo_str with);

/* An unimplemented surface (resolve, UDP on this tier): the call
   compiles in any value position (noreturn) and fails at runtime,
   honestly. */
int64_t emo_unsupported(const char *what);

/* `Exception.new(message: ...)`: the value carries the message;
   emo_raise prints it. */
emo_value emo_make_exception(emo_value message); /* the value is the
                                                    message cell */

/* `Exception.with_data(message, data)`: a non-empty data Map renders
   alongside the message (the interpreter's uncaught rule); an empty
   one changes nothing. */
emo_value emo_make_exception_data(emo_value message, emo_value data);

/* ---- the os module: synchronous POSIX syscalls ---- */
int64_t emo_os_getpid(void);
emo_value emo_os_getenv(emo_str name);
int64_t emo_os_getppid(void);
emo_value emo_os_fork(void);
int64_t emo_os_waitpid(int64_t pid);
emo_value emo_os_waitpid_nohang(int64_t pid);
emo_value emo_os_kill(int64_t pid, int64_t sig);
emo_value emo_os_setpgid(int64_t pid, int64_t pgid);
emo_value emo_os_tty_raw(int64_t fd);
emo_value emo_os_tty_restore(int64_t fd, emo_value saved);
emo_value emo_os_pipe(void);
int64_t emo_os_execv(emo_str path, emo_value argv);
void emo_os__exit(int64_t status);
emo_value emo_os_open_read(emo_str path);
emo_value emo_os_open_write(emo_str path);
emo_value emo_os_open_append(emo_str path);
emo_value emo_os_read(int64_t fd, int64_t n);
emo_value emo_rand_bytes(int64_t n);
emo_value emo_os_write(int64_t fd, emo_str data);
emo_value emo_os_close(int64_t fd);
emo_value emo_os_lseek(int64_t fd, int64_t offset, int64_t whence);
emo_value emo_os_stat(emo_str path);
emo_value emo_os_list_dir(emo_str path);
emo_value emo_os_mkdir(emo_str path);
emo_value emo_os_rmdir(emo_str path);
emo_value emo_os_unlink(emo_str path);
emo_value emo_os_rename(emo_str old_path, emo_str new_path);
emo_value emo_os_getcwd(void); /* the working directory as a cell */
emo_value emo_os_chdir(emo_str path);
emo_value emo_os_dup2(int64_t old_fd, int64_t new_fd);
emo_value emo_os_execvp(emo_str file, emo_value argv);
bool emo_os_isatty(int64_t fd);
void emo_args_set(int argc, char **argv);
emo_value emo_os_argv(void); /* the process's argument vector as a cell */
emo_value emo_os_getenv(emo_str name);
emo_value emo_os_setenv(emo_str name, emo_str value);
emo_value emo_os_unsetenv(emo_str name);
emo_value emo_os_signal_ignore(int64_t sig);
emo_value emo_os_signal_default(int64_t sig);

/* ---- the time package: the clock doors and the sleep park ---- */
int64_t emo_time_now_ms(void);  /* the wall clock, UTC epoch milliseconds */
int64_t emo_time_mono_ns(void); /* the monotonic clock, nanoseconds */
void emo_time_sleep_ms(int64_t ms); /* park the calling fiber */

/* ---- The integer core (T23.2) ---- */

/* Wrap-around Int64 division and remainder: INT64_MIN / -1 wraps to
   INT64_MIN with remainder 0 — signed division there is undefined in
   C, so the runtime guards it. Every other case matches C's signed
   semantics, which equal Emo's. */
int64_t emo_div_i64(int64_t a, int64_t b);
int64_t emo_mod_i64(int64_t a, int64_t b);

#endif /* EMO_C_RUNTIME_H */
