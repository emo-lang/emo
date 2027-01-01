/* Feature macros must stand before every include: strict -std=c11
   defines __STRICT_ANSI__, and glibc then hides the POSIX surface
   (open_memstream, struct timeval, suseconds_t) unless one of these
   is set. macOS gates the same surface — and the ucontext fibers —
   behind _XOPEN_SOURCE; 700 is the level that declares
   open_memstream. _DARWIN_C_SOURCE rides beside it: without it macOS
   hides the CMSG_* macros (the fd passage's ancillary data) from a
   strict-ANSI translation unit. _DEFAULT_SOURCE rides beside
   _POSIX_C_SOURCE on the same account: cfmakeraw — the door tty_raw
   goes through — is a BSD extension glibc hides at every POSIX level,
   where musl and macOS declare it whatever the level. */
#if defined(__APPLE__)
#define _XOPEN_SOURCE 700
#define _DARWIN_C_SOURCE
#else
#define _POSIX_C_SOURCE 200809L
#define _DEFAULT_SOURCE
#endif

#include "emo_c_runtime.h"

#include <ucontext.h>

#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <poll.h>
#include <signal.h>
#include <sys/mman.h>
#include <sys/socket.h>
#include <termios.h>
#include <sys/un.h>
#include <dirent.h>
#include <sys/wait.h>
#include <sys/stat.h>
#include <sys/time.h>
#include <time.h>
#include <sys/random.h>
#include <time.h>
#include <unistd.h>

#include <stdarg.h>
#include <stddef.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

static const char *emo_net_meta_desc_or(int64_t fd, const char *fallback);

/* ---- Fatal runtime errors ----
   The interpreter surfaces these as E30xx diagnostics and `emo run`
   exits 70; the standalone binary prints the same shape to stderr
   and exits 70. */

#if defined(__GNUC__)
#define EMO_NORETURN __attribute__((noreturn))
#else
#define EMO_NORETURN
#endif

/* The process state the fatal split reads: defined with the process
   machinery below, forward-declared here because every refusal rides
   this function. */
/* Whether the refusing process is a spawned one: defined with the
   process machinery below, forward-declared here because every
   refusal rides the fatal split. emo_process_halt_current rides
   emo_c_runtime.h's declarations. */
static int emo_fatal_is_child(void);

static EMO_NORETURN void emo_fatal(const char *message) {
  /* A spawned process's refusal ends only that process, silently — the
     interpreter's own rule (the raised-exception path, T23.6, already
     splits the same way); the root's is the program's outcome. */
  if (emo_fatal_is_child()) emo_process_halt_current();
  fprintf(stderr, "runtime error: %s\n", message);
  exit(70);
}

/* ---- The bump allocator ----
   Chunks from malloc; the bump pointer never retreats. Since step 49
   every dynamic cell is malloc'd individually with a refcount, so the
   arena serves only native transient buffers — string bytes on their
   way into a cell, the printf buffer, cstr copies. Large requests get
   a chunk of their own. */

typedef struct emo_chunk {
  struct emo_chunk *next;
  size_t used;
  size_t cap;
  /* payload follows, 8-byte aligned */
} emo_chunk;

static emo_chunk *emo_heap = NULL;

static void *emo_alloc(size_t n) {
  n = (n + 7) & ~(size_t)7;
  if (emo_heap == NULL || emo_heap->cap - emo_heap->used < n) {
    size_t cap = n > 65536 ? n : 65536;
    emo_chunk *c = malloc(sizeof(emo_chunk) + cap);
    if (c == NULL) {
      fputs("emo: out of memory\n", stderr);
      abort();
    }
    c->next = emo_heap;
    c->used = 0;
    c->cap = cap;
    emo_heap = c;
  }
  void *p = (char *)(emo_heap + 1) + emo_heap->used;
  emo_heap->used += n;
  return p;
}

/* A cell: one declared type over the whole allocation — the identity
   head's refcount, the kind word, then the payload words — so every
   view of a cell reads through this one struct and the strict-aliasing
   rule is never tested (the old emo_idhead/emo_cell pair made the
   refcount and the kind different members of different structs over
   one allocation; -fno-strict-aliasing used to paper over it). A
   cell's value points at the allocation's base. */
typedef struct {
  int64_t rc;         /* the identity head: the refcount */
  uintptr_t header;   /* the kind */
  uintptr_t words[];  /* the payload follows */
} emo_cell;

static uintptr_t *emo_payload(emo_value v) {
  return ((emo_cell *)v)->words;
}

/* ---- Reclamation (CHECK.md, the T23.5 gate; step 49) ----

   Reference counting over every dynamic cell. T23.5 counted the
   identity-bearing kinds — instances, closures, Box — and left the
   value families (strings, tuples, arrays, maps, lists, bytes, enums,
   boxed scalars) bump-arena resident; step 49 extends the same
   discipline to them, because a long-running program (the UI render
   loop) rebuilds exactly those kinds per frame. Every cell is now
   malloc'd individually with a refcount ahead of the header, so a
   value cell reaches zero and frees, and an aggregate's release frees
   what it holds — tuple and array elements, list nodes, map entries
   and buckets, builder item buffers. The aggregate constructors retain
   the words they store; the emitter pools expression births at
   statement boundaries and retains at every longer-lived slot. Cycles
   leak, documented (the Swift model): the immutable families are
   structurally acyclic — an element word is evaluated before its
   container exists — and the mutable identities (Box, List, Map,
   ArrayBuilder, instances, closures) can cycle only the way instances
   already could. */

static int64_t emo_identity_live = 0;

/* Memory a cell owns besides its own payload — a list's struct and
   nodes, a map's entry and bucket arrays, a builder's item buffer —
   allocated here and freed by the owning cell's release. */
static void *emo_owned_alloc(size_t n) {
  void *p = malloc(n);
  if (p == NULL) {
    fputs("emo: out of memory\n", stderr);
    abort();
  }
  return p;
}

static emo_value emo_cell_new(uintptr_t kind, int64_t words) {
  /* zeroed: the field write barrier releases the previous word, so a
     fresh cell's fields must read as 0, not as malloc garbage */
  emo_cell *c = calloc(1, sizeof(emo_cell) +
                               (size_t)words * sizeof(emo_value));
  if (c == NULL) {
    fputs("emo: out of memory\n", stderr);
    abort();
  }
  c->rc = 1;
  emo_identity_live++;
  c->header = kind;
  return (uintptr_t)c; /* malloc alignment: low bits 000 */
}

static int64_t *emo_rc_of(emo_value v) {
  return &((emo_cell *)v)->rc;
}

static uintptr_t emo_cell_kind(emo_value v); /* defined with the accessors */

emo_value emo_retain(emo_value v) {
  if (v == 0 || (v & 7) != 0) return v; /* immediates carry no count */
  (*emo_rc_of(v))++;
  return v;
}

/* The release half is defined after the aggregate layouts it walks
   (the list, map, and builder sections): every cell frees its holdings
   at zero. The header's declaration covers the callers above. */

/* ---- Hosted startup and println ---- */

/* A measurement probe (the T49.4 gate; the spike's fuller set lives in
   spike/arena-scope/runtime/): the arena's live byte count. Since step
   49 the arena serves only native transients, so a render-shaped loop
   holds this flat — the property the gate pins. Read-only on purpose:
   the spike's arena_mark/arena_reset stayed out of the shipped runtime
   when the region was rejected. */
int64_t emo_arena_bytes(void) {
  int64_t total = 0;
  for (emo_chunk *c = emo_heap; c != NULL; c = c->next)
    total += (int64_t)c->used;
  return total;
}

void emo_startup(void) {
  /* Line-buffered stdout keeps program output interleaved with
     runtime diagnostics when a terminal is attached; elsewhere the
     platform default applies. */
  setvbuf(stdout, NULL, _IOLBF, 0);
}

void emo_println_str(emo_str s) {
  fwrite(s.bytes, 1, (size_t)s.len, stdout);
  fputc('\n', stdout);
}

void emo_println_i64(int64_t v) {
  printf("%" PRId64 "\n", v);
}

/* The Float64 rendering rule shared by println and the string
   builders (the header comment spells it out); println appends the
   newline to the format instead of a second call. */
static const char *emo_f64_format(double v, bool newline) {
  if (floor(v) == v && fabs(v) < 1e16)
    return newline ? "%.1f\n" : "%.1f";
  return newline ? "%g\n" : "%g";
}

void emo_println_f64(double v) {
  printf(emo_f64_format(v, true), v);
}

void emo_println_bool(bool v) {
  fputs(v ? "true" : "false", stdout);
  fputc('\n', stdout);
}

/* UTF-8 for one codepoint; Emo chars are valid by lexing. */
static int32_t emo_utf8_put(char *p, int32_t cp) {
  if (cp < 0x80) {
    p[0] = (char)cp;
    return 1;
  }
  if (cp < 0x800) {
    p[0] = (char)(0xC0 | (cp >> 6));
    p[1] = (char)(0x80 | (cp & 0x3F));
    return 2;
  }
  if (cp < 0x10000) {
    p[0] = (char)(0xE0 | (cp >> 12));
    p[1] = (char)(0x80 | ((cp >> 6) & 0x3F));
    p[2] = (char)(0x80 | (cp & 0x3F));
    return 3;
  }
  p[0] = (char)(0xF0 | (cp >> 18));
  p[1] = (char)(0x80 | ((cp >> 12) & 0x3F));
  p[2] = (char)(0x80 | ((cp >> 6) & 0x3F));
  p[3] = (char)(0x80 | (cp & 0x3F));
  return 4;
}

void emo_println_char(int32_t v) {
  char buf[4];
  int32_t n = emo_utf8_put(buf, v);
  fwrite(buf, 1, (size_t)n, stdout);
  fputc('\n', stdout);
}

void emo_println_byte(uint8_t v) {
  printf("%u\n", (unsigned)v);
}

/* ---- The scalar renderings ---- */

emo_str emo_str_from_i64(int64_t v) {
  char buf[24];
  int n = snprintf(buf, sizeof buf, "%" PRId64, v);
  emo_str s = {n, emo_alloc((size_t)n)};
  memcpy((char *)s.bytes, buf, (size_t)n);
  return s;
}

emo_str emo_str_from_f64(double v) {
  char buf[48];
  int n = snprintf(buf, sizeof buf, emo_f64_format(v, false), v);
  emo_str s = {n, emo_alloc((size_t)n)};
  memcpy((char *)s.bytes, buf, (size_t)n);
  return s;
}

emo_str emo_str_from_bool(bool v) {
  if (v) return (emo_str){4, "true"};
  return (emo_str){5, "false"};
}

emo_str emo_str_from_char(int32_t v) {
  char buf[4];
  int32_t n = emo_utf8_put(buf, v);
  emo_str s = {n, emo_alloc((size_t)n)};
  memcpy((char *)s.bytes, buf, (size_t)n);
  return s;
}

emo_str emo_str_concat(emo_str a, emo_str b) {
  if (a.len > INT64_MAX - b.len) abort(); /* length overflow */
  emo_str s = {a.len + b.len, emo_alloc((size_t)(a.len + b.len))};
  memcpy((char *)s.bytes, a.bytes, (size_t)a.len);
  memcpy((char *)s.bytes + a.len, b.bytes, (size_t)b.len);
  return s;
}

bool emo_str_eq(emo_str a, emo_str b) {
  return a.len == b.len && memcmp(a.bytes, b.bytes, (size_t)a.len) == 0;
}

/* A malloc'd copy of n bytes as a native string — the shape every
   dynamic→native crossing hands out, so the view owns its bytes. */
static emo_str emo_str_from_parts(const char *p, int64_t n);

const char *emo_str_cstr(emo_str s) {
  char *p = emo_alloc(s.len + 1);
  memcpy(p, s.bytes, (size_t)s.len);
  p[s.len] = '\0';
  return p;
}

emo_str emo_str_from_cstr(const char *cs) {
  size_t n = strlen(cs);
  char *p = emo_alloc((int64_t)n);
  memcpy(p, cs, n);
  emo_str s = {(int64_t)n, p};
  return s;
}

/* ---- The dynamic world ---- */

static const char *emo_wrong_type =
    "a value of the wrong type was used where a type was expected";

static emo_value emo_box_kind(uintptr_t kind, int64_t payload) {
  emo_value v = emo_cell_new(kind, 1);
  *emo_payload(v) = (uintptr_t)payload;
  return v;
}

emo_value emo_box_i64(int64_t v) { return emo_box_kind(EMO_INT64, v); }

emo_value emo_box_tcp_conn(int64_t fd) { return emo_box_kind(EMO_TCP_CONN, fd); }
emo_value emo_box_tcp_listener(int64_t fd) {
  return emo_box_kind(EMO_TCP_LISTENER, fd);
}
emo_value emo_box_udp_socket(int64_t fd) {
  return emo_box_kind(EMO_UDP_SOCKET, fd);
}

emo_value emo_box_f64(double v) {
  int64_t bits;
  memcpy(&bits, &v, sizeof bits);
  return emo_box_kind(EMO_FLOAT64, bits);
}

emo_value emo_vbool(bool v) { return (uintptr_t)(v ? 0b1001 : 0b0001); }

emo_value emo_vchar(int32_t v) {
  return ((uintptr_t)(uint32_t)v << 3) | 0b011;
}

/* A Byte is the 0b101 immediate, its eight bits in the top bits — the
   Char's own shape. It rode an Int64 cell before, which made a Byte and
   an Int64 one value at run time: `b == 7` answered true and `b + 1`
   computed, where the checker refuses both. */
emo_value emo_vbyte(uint8_t v) { return ((uintptr_t)v << 3) | 0b101; }

/* Void is its own immediate — 0b111, the one three-bit tag no scalar
   carries — so a Void value is distinct from nil/false/0 and pools and
   releases as a no-op like every immediate. */
emo_value emo_vvoid(void) { return (emo_value)0b111; }

emo_value emo_box_str(emo_str s) {
  /* The cell: [header][len][bytes...] — the bytes share the cell,
     which owns them from here on; an emo_str borrowed back out
     (emo_str_of) is valid as long as the cell lives. */
  emo_value v = emo_cell_new(EMO_STRING, 1 + (s.len + 7) / 8);
  uintptr_t *p = emo_payload(v);
  p[0] = (uintptr_t)s.len;
  memcpy(p + 1, s.bytes, (size_t)s.len);
  return v;
}

/* ---- Cell-native strings (step 49) ----

   Every string the generated code builds is a cell: the builders
   allocate the result cell directly and copy the bytes in, so no
   bump-arena intermediate ever exists. The [emo_str] views here read
   the operands' own bytes and die with the expression. */

/* The raw concat behind `+` on two strings: a plain birth — the
   dyn-arithmetic caller pools it. */
emo_value emo_cell_concat_raw(emo_value a, emo_value b) {
  emo_str sa = emo_str_of(a), sb = emo_str_of(b);
  if (sa.len > INT64_MAX - sb.len) abort(); /* length overflow */
  emo_value v = emo_cell_new(EMO_STRING, 1 + (sa.len + sb.len + 7) / 8);
  uintptr_t *p = emo_payload(v);
  p[0] = (uintptr_t)(sa.len + sb.len);
  memcpy(p + 1, sa.bytes, (size_t)sa.len);
  memcpy((char *)(p + 1) + sa.len, sb.bytes, (size_t)sb.len);
  return v;
}

/* The leaf builders answer pooled births: they open no pool frame of
   their own, so the claim lands in the calling statement's frame and
   dies at its boundary; a result that crosses a frame re-claims
   through the return's __ret. */
emo_value emo_cell_concat(emo_value a, emo_value b) {
  return emo_autorelease(emo_cell_concat_raw(a, b));
}

emo_value emo_cell_from_i64(int64_t v) {
  char buf[24];
  int n = snprintf(buf, sizeof buf, "%" PRId64, v);
  return emo_autorelease(emo_box_str((emo_str){n, buf}));
}

emo_value emo_cell_from_pid(int64_t pid) {
  /* The interpreter's own Pid render: the tagged identity, `<pid N>`. */
  char buf[32];
  int n = snprintf(buf, sizeof buf, "<pid %lld>", (long long)pid);
  return emo_autorelease(emo_box_str((emo_str){n, buf}));
}

static const char *emo_handle_label(uintptr_t kind) {
  switch (kind) {
    case EMO_TCP_CONN: return "conn";
    case EMO_TCP_LISTENER: return "listener";
    default: return "udp";
  }
}

emo_value emo_cell_from_handle(int64_t fd, uintptr_t kind) {
  char buf[512];
  int n = snprintf(buf, sizeof buf, "<%s %s>", emo_handle_label(kind),
                   emo_net_meta_desc_or(fd, "the socket"));
  if (n >= (int)sizeof buf) n = (int)sizeof buf - 1;
  return emo_autorelease(emo_box_str((emo_str){n, buf}));
}

emo_value emo_cell_from_f64(double v) {
  char buf[48];
  int n = snprintf(buf, sizeof buf, emo_f64_format(v, false), v);
  return emo_autorelease(emo_box_str((emo_str){n, buf}));
}

emo_value emo_cell_from_char(int32_t v) {
  char buf[4];
  int32_t n = emo_utf8_put(buf, v);
  return emo_autorelease(emo_box_str((emo_str){n, buf}));
}

emo_value emo_cell_from_cstr(const char *cs) {
  /* a plain birth — like emo_box_str, this wraps a general
     constructor, so the caller pools the claim where it fits */
  return emo_box_str((emo_str){(int64_t)strlen(cs), cs});
}

emo_value emo_cell_substring(emo_value s, int64_t start, int64_t len) {
  emo_str src = emo_str_of(s);
  if (start < 0 || len < 0 || start + len > src.len)
    emo_fatal("substring is out of bounds for the string");
  return emo_autorelease(emo_box_str((emo_str){len, src.bytes + start}));
}

emo_value emo_cell_lower(emo_value s) {
  emo_str src = emo_str_of(s);
  emo_value v = emo_cell_new(EMO_STRING, 1 + (src.len + 7) / 8);
  uintptr_t *p = emo_payload(v);
  p[0] = (uintptr_t)src.len;
  for (int64_t i = 0; i < src.len; i++) {
    char c = src.bytes[i];
    if (c >= 'A' && c <= 'Z') c = (char)(c - 'A' + 'a');
    ((char *)(p + 1))[i] = c;
  }
  return emo_autorelease(v);
}

emo_value emo_cell_upper(emo_value s) {
  emo_str src = emo_str_of(s);
  emo_value v = emo_cell_new(EMO_STRING, 1 + (src.len + 7) / 8);
  uintptr_t *p = emo_payload(v);
  p[0] = (uintptr_t)src.len;
  for (int64_t i = 0; i < src.len; i++) {
    char c = src.bytes[i];
    if (c >= 'a' && c <= 'z') c = (char)(c - 'a' + 'A');
    ((char *)(p + 1))[i] = c;
  }
  return emo_autorelease(v);
}

/* The five bytes `trim` strips, the interpreter's set: space, tab,
   newline, carriage return, form feed — not the vertical tab, and
   nothing else below 0x20. */
static int emo_trim_space(unsigned char c) {
  return c == ' ' || c == '\t' || c == '\n' || c == '\r' || c == '\f';
}

emo_value emo_cell_trim(emo_value s) {
  emo_str src = emo_str_of(s);
  int64_t lo = 0, hi = src.len;
  while (lo < hi && emo_trim_space((unsigned char)src.bytes[lo])) lo++;
  while (hi > lo && emo_trim_space((unsigned char)src.bytes[hi - 1])) hi--;
  return emo_autorelease(emo_box_str((emo_str){hi - lo, src.bytes + lo}));
}

/* One scalar at [i] of [len] bytes: the code point and its width, or 0
   on malformed input. Strict — overlong forms, surrogates, and values
   past U+10FFFF all refuse. */
static int64_t emo_utf8_get(const char *p, int64_t len, int64_t i,
                            int32_t *cp) {
  if (i >= len) return 0;
  unsigned char b0 = (unsigned char)p[i];
  if (b0 < 0x80) {
    *cp = b0;
    return 1;
  }
  if (b0 >= 0xC2 && b0 <= 0xDF) {
    if (i + 1 >= len) return 0;
    unsigned char b1 = (unsigned char)p[i + 1];
    if ((b1 & 0xC0) != 0x80) return 0;
    *cp = ((int32_t)(b0 & 0x1F) << 6) | (int32_t)(b1 & 0x3F);
    return 2;
  }
  if (b0 >= 0xE0 && b0 <= 0xEF) {
    if (i + 2 >= len) return 0;
    unsigned char b1 = (unsigned char)p[i + 1];
    unsigned char b2 = (unsigned char)p[i + 2];
    if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80) return 0;
    int32_t v = ((int32_t)(b0 & 0x0F) << 12) |
                ((int32_t)(b1 & 0x3F) << 6) | (int32_t)(b2 & 0x3F);
    if (v < 0x800 || (v >= 0xD800 && v <= 0xDFFF)) return 0;
    *cp = v;
    return 3;
  }
  if (b0 >= 0xF0 && b0 <= 0xF4) {
    if (i + 3 >= len) return 0;
    unsigned char b1 = (unsigned char)p[i + 1];
    unsigned char b2 = (unsigned char)p[i + 2];
    unsigned char b3 = (unsigned char)p[i + 3];
    if ((b1 & 0xC0) != 0x80 || (b2 & 0xC0) != 0x80 || (b3 & 0xC0) != 0x80)
      return 0;
    int32_t v = ((int32_t)(b0 & 0x07) << 18) |
                ((int32_t)(b1 & 0x3F) << 12) |
                ((int32_t)(b2 & 0x3F) << 6) | (int32_t)(b3 & 0x3F);
    if (v < 0x10000 || v > 0x10FFFF) return 0;
    *cp = v;
    return 4;
  }
  return 0;
}

/* One Char per Unicode scalar value, in order — the String method
   `chars`. Malformed UTF-8 is the named failure. */
emo_value emo_cell_chars(emo_value s) {
  emo_str str = emo_str_of(s);
  int64_t count = 0, i = 0;
  int32_t cp = 0;
  int64_t w;
  while (i < str.len) {
    w = emo_utf8_get(str.bytes, str.len, i, &cp);
    if (w == 0) {
      char msg[96];
      snprintf(msg, sizeof msg,
               "the String is not valid UTF-8 at byte %lld", (long long)i);
      emo_fatal(msg);
    }
    count++;
    i += w;
  }
  emo_value *elems = malloc((size_t)(count > 0 ? count : 1) * sizeof(emo_value));
  if (elems == NULL) abort();
  i = 0;
  int64_t k = 0;
  while (i < str.len) {
    w = emo_utf8_get(str.bytes, str.len, i, &cp);
    elems[k++] = emo_vchar(cp);
    i += w;
  }
  emo_value out = emo_array_new(count, elems);
  free(elems);
  return emo_autorelease(out);
}

emo_value emo_cell_split(emo_value s, emo_value sep) {
  emo_str str = emo_str_of(s);
  emo_str mark = emo_str_of(sep);
  if (mark.len == 0) emo_fatal("the separator must not be empty");
  int64_t parts = 1;
  for (int64_t i = 0; i + mark.len <= str.len;)
    if (memcmp(str.bytes + i, mark.bytes, (size_t)mark.len) == 0) {
      parts++;
      i += mark.len;
    } else
      i++;
  /* the element array is a transient: malloc'd, copied out by
     emo_array_new, freed here */
  emo_value *elems = malloc((size_t)parts * sizeof(emo_value));
  if (elems == NULL) abort();
  int64_t count = 0, start = 0;
  for (int64_t i = 0; i + mark.len <= str.len;) {
    if (memcmp(str.bytes + i, mark.bytes, (size_t)mark.len) == 0) {
      elems[count++] = emo_box_str((emo_str){i - start, str.bytes + start});
      i += mark.len;
      start = i;
    } else
      i++;
  }
  elems[count++] =
      emo_box_str((emo_str){str.len - start, str.bytes + start});
  emo_value out = emo_array_new(count, elems);
  free(elems);
  return emo_autorelease(out);
}

emo_value emo_cell_replace(emo_value s, emo_value needle,
                           emo_value replacement) {
  return emo_autorelease(emo_box_str(emo_str_replace(
      emo_str_of(s), emo_str_of(needle), emo_str_of(replacement))));
}

/* The to_string surface over a dynamic value: the rendered bytes copy
   into a cell, and the memstream transient dies here. */
emo_value emo_to_string_cell(emo_value v) {
  if (emo_cell_kind(v) == EMO_BYTES) {
    /* the content, not the Bytes[n] rendering — the interpreter's
       to_string over Bytes yields the raw bytes */
    emo_str s = emo_str_of_bytes(v);
    return emo_box_str(s);
  }
  emo_str s = emo_to_string_dyn(v);
  emo_value cell = emo_box_str(s);
  free((void *)s.bytes);
  return cell;
}

/* A malloc'd C copy of a borrowed string — free() it after the POSIX
   call; the underlying cell's claim may not outlive the statement. */
static char *emo_cstr_owned(emo_str s) {
  char *p = malloc((size_t)s.len + 1);
  if (p == NULL) abort();
  memcpy(p, s.bytes, (size_t)s.len);
  p[s.len] = '\0';
  return p;
}

static uintptr_t emo_cell_kind(emo_value v) {
  if ((v & 7) != 0) return 0;
  return ((emo_cell *)v)->header;
}

static emo_value emo_expect_kind(emo_value v, uintptr_t kind) {
  if (emo_cell_kind(v) != kind) emo_fatal(emo_wrong_type);
  return v;
}

int64_t emo_unbox_i64(emo_value v) {
  return (int64_t)*emo_payload(emo_expect_kind(v, EMO_INT64));
}

int64_t emo_unbox_tcp_conn(emo_value v) {
  return (int64_t)*emo_payload(emo_expect_kind(v, EMO_TCP_CONN));
}

int64_t emo_unbox_tcp_listener(emo_value v) {
  return (int64_t)*emo_payload(emo_expect_kind(v, EMO_TCP_LISTENER));
}

int64_t emo_unbox_udp_socket(emo_value v) {
  return (int64_t)*emo_payload(emo_expect_kind(v, EMO_UDP_SOCKET));
}

static int64_t emo_unbox_handle(emo_value v) {
  switch (emo_cell_kind(v)) {
    case EMO_TCP_CONN: return emo_unbox_tcp_conn(v);
    case EMO_TCP_LISTENER: return emo_unbox_tcp_listener(v);
    case EMO_UDP_SOCKET: return emo_unbox_udp_socket(v);
    default: emo_fatal(emo_wrong_type);
  }
}

double emo_unbox_f64(emo_value v) {
  int64_t bits = (int64_t)*emo_payload(emo_expect_kind(v, EMO_FLOAT64));
  double d;
  memcpy(&d, &bits, sizeof d);
  return d;
}

emo_str emo_str_of(emo_value v) {
  v = emo_expect_kind(v, EMO_STRING);
  uintptr_t *p = emo_payload(v);
  emo_str s = {(int64_t)p[0], (const char *)(p + 1)};
  return s;
}

bool emo_bool_of(emo_value v) {
  if ((v & 7) != 0b001) emo_fatal(emo_wrong_type);
  return (v >> 3) != 0;
}

int32_t emo_char_of(emo_value v) {
  if ((v & 7) != 0b011) emo_fatal(emo_wrong_type);
  return (int32_t)(uint32_t)(v >> 3);
}

uint8_t emo_byte_of(emo_value v) {
  if ((v & 7) != 0b101) emo_fatal(emo_wrong_type);
  return (uint8_t)(v >> 3);
}

emo_value emo_tuple_new(int64_t arity, emo_value *elems) {
  /* [header][arity][elements...] */
  emo_value v = emo_cell_new(EMO_TUPLE, arity + 1);
  uintptr_t *p = emo_payload(v);
  p[0] = (uintptr_t)arity;
  for (int64_t i = 0; i < arity; i++) {
    p[i + 1] = (uintptr_t)elems[i];
    emo_retain(elems[i]); /* the arena cell holds its identities */
  }
  return v;
}

emo_value emo_array_new(int64_t len, emo_value *elems) {
  /* [header][len][elements...] */
  emo_value v = emo_cell_new(EMO_ARRAY, len + 1);
  uintptr_t *p = emo_payload(v);
  p[0] = (uintptr_t)len;
  for (int64_t i = 0; i < len; i++) {
    p[i + 1] = (uintptr_t)elems[i];
    emo_retain(elems[i]);
  }
  return v;
}

emo_value emo_array_append(emo_value arr, emo_value v) {
  int64_t n = emo_length(arr);
  emo_value out = emo_cell_new(EMO_ARRAY, n + 2);
  uintptr_t *p = emo_payload(out);
  p[0] = (uintptr_t)(n + 1);
  for (int64_t i = 0; i < n; i++) {
    p[i + 1] = emo_payload(arr)[i + 1];
    emo_retain((emo_value)p[i + 1]);
  }
  p[n + 1] = (uintptr_t)v;
  emo_retain(v);
  return out;
}

/* The sort's compare modes, handed in by the emitter from the array's
   static element type (the dynamic table infers the mode from the
   first element). Floats answer `<` twice, then the NaN rule — a NaN
   sorts after every number, two NaNs equal, a total order every
   target agrees on. A Byte is the 0b101 immediate, its own mode. */
static int64_t emo_sort_cmp(uintptr_t a, uintptr_t b, int64_t mode) {
  switch (mode) {
  case 1: {
    double x = emo_unbox_f64(a), y = emo_unbox_f64(b);
    if (x < y) return -1;
    if (y < x) return 1;
    if (x != x) return y != y ? 0 : 1;
    if (y != y) return -1;
    return 0;
  }
  case 2: {
    emo_str sa = emo_str_of(a), sb = emo_str_of(b);
    int64_t n = sa.len < sb.len ? sa.len : sb.len;
    int r = memcmp(sa.bytes, sb.bytes, (size_t)n);
    if (r != 0) return r < 0 ? -1 : 1;
    return sa.len < sb.len ? -1 : sb.len < sa.len ? 1 : 0;
  }
  case 4: /* Char: the 0b011 immediate, its code in the top bits */
  case 5: { /* Bool: the 0b001 immediate, 0/1 in the top bits */
    uintptr_t x = a >> 3, y = b >> 3;
    return x < y ? -1 : y < x ? 1 : 0;
  }
  case 3: { /* Byte: the 0b101 immediate, its eight bits in the top */
    uintptr_t x = a >> 3, y = b >> 3;
    return x < y ? -1 : y < x ? 1 : 0;
  }
  default: { /* Int64 */
    int64_t x = emo_unbox_i64(a), y = emo_unbox_i64(b);
    return x < y ? -1 : y < x ? 1 : 0;
  }
  }
}

/* Bottom-up merge sort: stable, two arena scratches of n words each
   (the input array is only ever read — `sort` answers a new Array the
   way `append` does, every holder of the original seeing it
   untouched), the elements retained once into the fresh result
   cell. */
emo_value emo_array_sort(emo_value arr, int64_t mode) {
  if (emo_cell_kind(arr) != EMO_ARRAY)
    emo_fatal("`sort` sorts an Array");
  int64_t n = emo_length(arr);
  emo_value out = emo_cell_new(EMO_ARRAY, n + 1);
  uintptr_t *dst = emo_payload(out) + 1;
  emo_payload(out)[0] = (uintptr_t)n; /* the length, emo_array_new's own */
  uintptr_t *buf1 = (uintptr_t *)emo_alloc(n * sizeof(uintptr_t));
  uintptr_t *buf2 = (uintptr_t *)emo_alloc(n * sizeof(uintptr_t));
  for (int64_t i = 0; i < n; i++) buf1[i] = emo_payload(arr)[i + 1];
  uintptr_t *from = buf1;
  uintptr_t *to = buf2;
  for (int64_t width = 1; width < n; width *= 2) {
    for (int64_t i = 0; i < n; i += 2 * width) {
      int64_t mid = i + width < n ? i + width : n;
      int64_t end = i + 2 * width < n ? i + 2 * width : n;
      int64_t l = i, r = mid, k = i;
      while (l < mid && r < end) {
        if (emo_sort_cmp(from[r], from[l], mode) < 0)
          to[k++] = from[r++]; /* the right run loses; a tie takes the
                                  left run's element, which is the
                                  stability */
        else to[k++] = from[l++];
      }
      while (l < mid) to[k++] = from[l++];
      while (r < end) to[k++] = from[r++];
    }
    uintptr_t *swap = from;
    from = to;
    to = swap;
  }
  for (int64_t i = 0; i < n; i++) {
    dst[i] = from[i];
    emo_retain((emo_value)from[i]);
  }
  return out;
}

/* The element store behind `arr[i] = v`: the array mutates in place,
   every holder of the value seeing the write. The bounds rule is the
   read's own (emo_index's text); the write barrier keeps the old
   word's release after the new word's retain, emo_set_field's order. */
void emo_array_set(emo_value arr, int64_t i, emo_value v) {
  if (emo_cell_kind(arr) != EMO_ARRAY)
    emo_fatal("`a[i] = v` assigns into an Array");
  int64_t n = emo_length(arr);
  if (i < 0 || i >= n) {
    fprintf(stderr,
            "runtime error: index %lld is out of bounds for a length-%lld "
            "array\n",
            (long long)i, (long long)n);
    exit(70);
  }
  uintptr_t *p = emo_payload(arr);
  uintptr_t old = p[i + 1];
  p[i + 1] = (uintptr_t)v;
  emo_retain(v);
  emo_release((emo_value)old);
}

emo_value emo_box_new(emo_value v) {
  emo_value box = emo_cell_new(EMO_BOX, 1);
  *emo_payload(box) = (uintptr_t)v;
  emo_retain(v); /* the box owns its contents */
  return box;
}

emo_value emo_box_read(emo_value box) {
  box = emo_expect_kind(box, EMO_BOX);
  emo_value v = (emo_value)*emo_payload(box);
  return emo_retain(v); /* the read hands the caller its own claim */
}

emo_value emo_box_replace(emo_value box, emo_value v) {
  box = emo_expect_kind(box, EMO_BOX);
  uintptr_t *p = emo_payload(box);
  /* the write barrier: the box owns the new value and drops the old */
  emo_retain(v);
  emo_value old = (emo_value)*p;
  *p = (uintptr_t)v;
  emo_release(old);
  return emo_retain(v); /* replace answers the new value, like every target */
}

/* ---- The Atomic cell ----

   Box's synchronized sibling (CHECK.md, the atomic memory model): the
   same one-payload cell shape, every access through the __atomic
   builtins at sequential consistency. The dynamic layer boxes Int64,
   so the read-modify-write family is a compare-exchange loop over the
   cell's word — decode, compute, re-box, retry — the shape the ocaml
   target's bitwise family takes. Copying an Atomic shares the cell:
   emo_deep_copy passes it through like a Pid. */

emo_value emo_atomic_new(emo_value v) {
  emo_value cell = emo_cell_new(EMO_ATOMIC, 1);
  emo_retain(v); /* the cell owns its contents */
  __atomic_store_n(emo_payload(cell), (uintptr_t)v, __ATOMIC_SEQ_CST);
  return cell;
}

emo_value emo_atomic_load(emo_value cell) {
  cell = emo_expect_kind(cell, EMO_ATOMIC);
  emo_value v =
      (emo_value)__atomic_load_n(emo_payload(cell), __ATOMIC_SEQ_CST);
  return emo_retain(v); /* the read hands the caller its own claim */
}

emo_value emo_atomic_store(emo_value cell, emo_value v) {
  cell = emo_expect_kind(cell, EMO_ATOMIC);
  emo_retain(v); /* the cell owns the new value and drops the old */
  uintptr_t old =
      __atomic_exchange_n(emo_payload(cell), (uintptr_t)v, __ATOMIC_SEQ_CST);
  emo_release((emo_value)old);
  return cell; /* `store` answers nothing; a value use refuses at emit */
}

emo_value emo_atomic_exchange(emo_value cell, emo_value v) {
  cell = emo_expect_kind(cell, EMO_ATOMIC);
  emo_retain(v); /* the cell owns the new value */
  uintptr_t old =
      __atomic_exchange_n(emo_payload(cell), (uintptr_t)v, __ATOMIC_SEQ_CST);
  /* the cell's claim on the old value rides to the caller: exchange
     answers the previous value, like every target */
  return (emo_value)old;
}

/* The one atomic compare-and-swap: the pair (Bool, previous) is the
   method's whole answer, and the previous value rides to the tuple with
   the claim emo_tuple_new takes for it. A mismatch is a value, not an
   error — the caller decides. */
emo_value emo_atomic_compare_exchange(emo_value cell, emo_value expected,
                                      emo_value fresh) {
  cell = emo_expect_kind(cell, EMO_ATOMIC);
  uintptr_t *p = emo_payload(cell);
  uintptr_t cur = __atomic_load_n(p, __ATOMIC_SEQ_CST);
  bool swapped = false;
  for (;;) {
    if (!emo_eq_dyn((emo_value)cur, expected)) break;
    emo_retain(fresh); /* on success the cell owns the new value */
    uintptr_t prev = cur;
    if (__atomic_compare_exchange_n(p, &prev, (uintptr_t)fresh, false,
                                    __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
      swapped = true;
      break; /* the cell's claim on the old value rides to the tuple
                below — the drop happens after the tuple's own retain */
    }
    emo_release(fresh); /* the cell moved under us; retry against it */
    cur = prev;
  }
  emo_value elems[2] = {emo_vbool(swapped), (emo_value)cur};
  emo_value out = emo_tuple_new(2, elems);
  if (swapped) emo_release((emo_value)cur); /* now the cell's claim drops */
  return out;
}

/* The read-modify-write family: decode the current value, compute in
   uint64_t (the Int64 wrap rule), re-box, retry the swap. The answer is
   the value the cell held before the operation, freshly boxed for the
   caller. */
enum { EMO_RMW_ADD, EMO_RMW_SUB, EMO_RMW_AND, EMO_RMW_OR, EMO_RMW_XOR };

static emo_value emo_atomic_rmw(emo_value cell, emo_value v, int op) {
  cell = emo_expect_kind(cell, EMO_ATOMIC);
  uintptr_t *p = emo_payload(cell);
  uintptr_t cur = __atomic_load_n(p, __ATOMIC_SEQ_CST);
  bool answer_is_bool = false;
  bool answer_bool = false;
  int64_t answer_i64 = 0;
  for (;;) {
    emo_value curv = (emo_value)cur;
    if (emo_cell_kind(curv) == EMO_INT64) {
      int64_t old = emo_unbox_i64(curv);
      int64_t operand = emo_unbox_i64(v);
      uint64_t wrapped = (uint64_t)old;
      switch (op) {
      case EMO_RMW_ADD:
        wrapped += (uint64_t)operand;
        break;
      case EMO_RMW_SUB:
        wrapped -= (uint64_t)operand;
        break;
      case EMO_RMW_AND:
        wrapped &= (uint64_t)operand;
        break;
      case EMO_RMW_OR:
        wrapped |= (uint64_t)operand;
        break;
      default:
        wrapped ^= (uint64_t)operand;
        break;
      }
      answer_is_bool = false;
      answer_i64 = old;
      emo_value fresh = emo_box_i64((int64_t)wrapped);
      emo_retain(fresh); /* on success the cell owns the new value */
      uintptr_t prev = cur;
      if (__atomic_compare_exchange_n(p, &prev, (uintptr_t)fresh, false,
                                      __ATOMIC_SEQ_CST, __ATOMIC_SEQ_CST)) {
        emo_release(curv); /* the cell drops the old */
        break;
      }
      emo_release(fresh);
      cur = prev;
    } else if ((cur & 7) == 0b001) { /* the Bool immediate */
      bool old = emo_bool_of(curv);
      bool operand = emo_bool_of(v);
      bool next = op == EMO_RMW_AND  ? (old && operand)
                  : op == EMO_RMW_OR ? (old || operand)
                                     : (old != operand);
      answer_is_bool = true;
      answer_bool = old;
      uintptr_t prev = cur;
      if (__atomic_compare_exchange_n(p, &prev, (uintptr_t)emo_vbool(next),
                                      false, __ATOMIC_SEQ_CST,
                                      __ATOMIC_SEQ_CST))
        break;
      cur = prev;
    } else {
      emo_fatal(emo_wrong_type);
    }
  }
  return answer_is_bool ? emo_vbool(answer_bool) : emo_box_i64(answer_i64);
}

emo_value emo_atomic_fetch_add(emo_value cell, emo_value v) {
  return emo_atomic_rmw(cell, v, EMO_RMW_ADD);
}

emo_value emo_atomic_fetch_sub(emo_value cell, emo_value v) {
  return emo_atomic_rmw(cell, v, EMO_RMW_SUB);
}

emo_value emo_atomic_fetch_and(emo_value cell, emo_value v) {
  return emo_atomic_rmw(cell, v, EMO_RMW_AND);
}

emo_value emo_atomic_fetch_or(emo_value cell, emo_value v) {
  return emo_atomic_rmw(cell, v, EMO_RMW_OR);
}

emo_value emo_atomic_fetch_xor(emo_value cell, emo_value v) {
  return emo_atomic_rmw(cell, v, EMO_RMW_XOR);
}

void emo_atomic_fence(void) { __atomic_thread_fence(__ATOMIC_SEQ_CST); }

/* ---- The List deque ----

   A List is an identity, like a Box: [header][emo_list *], the struct
   owning a doubly-linked node chain — O(1) push and pop at both ends.
   The struct and the nodes are the list cell's own memory: release
   frees the chain element by element and the struct with it. */

typedef struct emo_list_node {
  emo_value v;
  struct emo_list_node *prev;
  struct emo_list_node *next;
} emo_list_node;

typedef struct {
  emo_list_node *head;
  emo_list_node *tail;
  int64_t size;
} emo_list;

static emo_list *emo_list_of(emo_value l) {
  return (emo_list *)*emo_payload(emo_expect_kind(l, EMO_LIST));
}

emo_value emo_list_new(emo_value arr) {
  if (emo_cell_kind(arr) != EMO_ARRAY)
    emo_fatal("`List.new` expects an Array");
  emo_list *l = emo_owned_alloc(sizeof(emo_list));
  l->head = NULL;
  l->tail = NULL;
  l->size = 0;
  int64_t n = (int64_t)emo_payload(arr)[0];
  for (int64_t i = 0; i < n; i++) {
    emo_list_node *node = emo_owned_alloc(sizeof(emo_list_node));
    node->v = (emo_value)emo_payload(arr)[i + 1];
    emo_retain(node->v); /* the list holds its elements */
    node->prev = l->tail;
    node->next = NULL;
    if (l->tail != NULL)
      l->tail->next = node;
    else
      l->head = node;
    l->tail = node;
    l->size++;
  }
  return emo_box_kind(EMO_LIST, (int64_t)(uintptr_t)l);
}

emo_value emo_list_push_front(emo_value l, emo_value v) {
  emo_list *list = emo_list_of(l);
  emo_list_node *node = emo_owned_alloc(sizeof(emo_list_node));
  node->v = v;
  emo_retain(v);
  node->prev = NULL;
  node->next = list->head;
  if (list->head != NULL)
    list->head->prev = node;
  else
    list->tail = node;
  list->head = node;
  list->size++;
  return emo_retain(l); /* the chained call hands the caller its own claim */
}

emo_value emo_list_push_back(emo_value l, emo_value v) {
  emo_list *list = emo_list_of(l);
  emo_list_node *node = emo_owned_alloc(sizeof(emo_list_node));
  node->v = v;
  emo_retain(v);
  node->prev = list->tail;
  node->next = NULL;
  if (list->tail != NULL)
    list->tail->next = node;
  else
    list->head = node;
  list->tail = node;
  list->size++;
  return emo_retain(l);
}

emo_value emo_list_pop_front(emo_value l) {
  emo_list *list = emo_list_of(l);
  if (list->size == 0) emo_fatal("`pop_front` on an empty List");
  emo_list_node *node = list->head;
  list->head = node->next;
  if (list->head != NULL)
    list->head->prev = NULL;
  else
    list->tail = NULL;
  list->size--;
  return node->v; /* the element's claim transfers */
}

emo_value emo_list_pop_back(emo_value l) {
  emo_list *list = emo_list_of(l);
  if (list->size == 0) emo_fatal("`pop_back` on an empty List");
  emo_list_node *node = list->tail;
  list->tail = node->prev;
  if (list->tail != NULL)
    list->tail->next = NULL;
  else
    list->head = NULL;
  list->size--;
  return node->v;
}

emo_value emo_list_to_array(emo_value l) {
  /* A fresh Array of the elements front to back — a copy, so the list
     stays intact and the caller holds its own claim. */
  emo_list *list = emo_list_of(l);
  int64_t n = list->size;
  emo_value out = emo_cell_new(EMO_ARRAY, n + 1);
  uintptr_t *p = emo_payload(out);
  p[0] = (uintptr_t)n;
  int64_t i = 0;
  for (emo_list_node *node = list->head; node != NULL; node = node->next) {
    p[i + 1] = (uintptr_t)node->v;
    emo_retain(node->v);
    i++;
  }
  return out;
}

int64_t emo_list_length(emo_value l) { return emo_list_of(l)->size; }

/* ---- The ArrayBuilder ----

   A growable array under construction. The cell payload is
   [size][cap][items]: a push past the capacity allocates a doubled
   items buffer, copies, and repoints — the same amortized doubling the
   Map below uses, and for the same reason (a k-element build must not
   be quadratic). The builder is an identity, like a List, and the
   items buffer is the builder cell's own memory: growth frees the
   superseded buffer, and release frees the last one with its
   elements. */

static uintptr_t *emo_builder_words(emo_value b) {
  return emo_payload(emo_expect_kind(b, EMO_BUILDER));
}

emo_value emo_builder_new(void) {
  emo_value v = emo_cell_new(EMO_BUILDER, 3);
  uintptr_t *p = emo_payload(v);
  p[0] = 0;               /* size */
  p[1] = 0;               /* cap */
  p[2] = (uintptr_t)NULL; /* items */
  return v;
}

/* The store behind `push`, shared with the deep copy: the element's
   claim transfers (no retain), growth reuses the doubled buffer, and
   nothing is handed out. */
static void emo_builder_store(emo_value b, emo_value v) {
  uintptr_t *p = emo_builder_words(b);
  int64_t size = (int64_t)p[0];
  int64_t cap = (int64_t)p[1];
  if (size == cap) {
    int64_t ncap = cap < 8 ? 8 : cap * 2;
    emo_value *items =
        realloc((void *)p[2], (size_t)ncap * sizeof(emo_value));
    if (items == NULL) abort();
    p[1] = (uintptr_t)ncap;
    p[2] = (uintptr_t)items;
  }
  ((emo_value *)p[2])[size] = v;
  p[0] = (uintptr_t)(size + 1);
}

emo_value emo_builder_push(emo_value b, emo_value v) {
  emo_builder_store(b, v);
  emo_retain(v); /* the builder holds its elements */
  return emo_retain(b); /* the chained call hands the caller its own claim */
}

int64_t emo_builder_length(emo_value b) {
  return (int64_t)emo_builder_words(b)[0];
}

emo_value emo_builder_get(emo_value b, int64_t i) {
  uintptr_t *p = emo_builder_words(b);
  int64_t size = (int64_t)p[0];
  if (i < 0 || i >= size) {
    fprintf(stderr,
            "runtime error: index %lld is out of bounds for a length-%lld "
            "ArrayBuilder\n",
            (long long)i, (long long)size);
    exit(70);
  }
  /* the read hands the caller its own claim, like get on a Map */
  return emo_retain(((emo_value *)p[2])[i]);
}

emo_value emo_builder_to_array(emo_value b) {
  /* A fresh Array of exactly the builder's contents — a copy, so the
     builder stays free to grow without touching what it handed out. */
  uintptr_t *p = emo_builder_words(b);
  return emo_array_new((int64_t)p[0], (emo_value *)p[2]);
}

/* ---- The Map ----

   A mutable, insertion-ordered hash table. The cell payload:
   [count][cap][entries][bucket_mask][buckets]. Entries live in an
   append-only array (indices never move, so array order is insertion
   order; a removed entry's key becomes 0), chained through `next`
   into an open bucket array rehashed at a 0.5 load factor. Keys are
   the primitive kinds only — the same rule the checker enforces when
   it can prove one — validated at every insertion. The entry and
   bucket arrays are the map cell's own memory: growth frees the
   superseded array, and release frees both with the entries' keys and
   values. */

typedef struct {
  emo_value key; /* 0 marks a removed entry */
  emo_value value;
  int64_t next; /* the chain's next entry index, -1 ends */
} emo_map_entry;

static void emo_debug_dyn(emo_value v, FILE *out);

static const char *emo_map_key_rule =
    "a map key must be a String, Int64, Byte, Bool, Char, or Float64";

static bool emo_map_key_ok(emo_value k) {
  if ((k & 7) == 0b001 || (k & 7) == 0b011 || (k & 7) == 0b101)
    return true; /* Bool, Char, Byte */
  switch (emo_cell_kind(k)) {
  case EMO_INT64:
  case EMO_FLOAT64:
  case EMO_STRING: return true;
  default: return false;
  }
}

static uint64_t emo_hash_mix(uint64_t x) {
  x += 0x9E3779B97F4A7C15ULL;
  x = (x ^ (x >> 30)) * 0xBF58476D1CE4E5B9ULL;
  x = (x ^ (x >> 27)) * 0x94D049BB133111EBULL;
  return x ^ (x >> 31);
}

static uint64_t emo_hash_key(emo_value k) {
  if ((k & 7) == 0b001) return emo_hash_mix(0x1000ULL + (k >> 3));
  if ((k & 7) == 0b011)
    return emo_hash_mix(0x2000ULL + (uint64_t)(uint32_t)(k >> 3));
  if ((k & 7) == 0b101) return emo_hash_mix(0x4000ULL + (k >> 3));
  switch (emo_cell_kind(k)) {
  case EMO_INT64:
    return emo_hash_mix((uint64_t)emo_unbox_i64(k) ^ 0x3000ULL);
  case EMO_FLOAT64: {
    double d = emo_unbox_f64(k);
    uint64_t bits;
    memcpy(&bits, &d, sizeof bits);
    if (d == 0.0) bits = 0; /* -0.0 and 0.0 are one key; emo_eq_dyn settles them */
    return emo_hash_mix(bits ^ 0x4000ULL);
  }
  case EMO_STRING: {
    emo_str s = emo_str_of(k);
    uint64_t h = 0xCBF29CE484222325ULL;
    for (int64_t i = 0; i < s.len; i++) {
      h ^= (uint64_t)(uint8_t)s.bytes[i];
      h *= 0x100000001B3ULL;
    }
    return h;
  }
  default:
    emo_fatal(emo_map_key_rule);
  }
}

/* The entry index for the key, or -1. */
static int64_t emo_map_find(emo_value m, emo_value key) {
  uintptr_t *p = emo_payload(m);
  if (p[4] == (uintptr_t)NULL) return -1;
  emo_map_entry *entries = (emo_map_entry *)p[2];
  int64_t *buckets = (int64_t *)p[4];
  uintptr_t mask = p[3];
  for (int64_t i = buckets[emo_hash_key(key) & mask]; i >= 0;
       i = entries[i].next)
    if (entries[i].key != 0 && emo_eq_dyn(entries[i].key, key)) return i;
  return -1;
}

/* Rehashes every live entry into a bucket array sized for the load. */
static void emo_map_rehash(emo_value m);

emo_value emo_map_set(emo_value m, emo_value key, emo_value value);

/* The fresh-insert behind `Map.new` (defined with set): the map takes
   its own claims, nothing is handed out. */
static void emo_map_insert(emo_value m, emo_value key, emo_value value);

emo_value emo_map_new(int64_t npairs, emo_value *pairs) {
  emo_value m = emo_cell_new(EMO_MAP, 5);
  uintptr_t *p = emo_payload(m);
  p[0] = 0;
  p[1] = 0;
  p[2] = (uintptr_t)NULL;
  p[3] = 0;
  p[4] = (uintptr_t)NULL;
  for (int64_t i = 0; i < npairs; i++) {
    emo_value pair = pairs[i];
    if (emo_cell_kind(pair) != EMO_TUPLE || emo_length(pair) != 2)
      emo_fatal("`Map.new` takes (key, value) pairs of two elements");
    emo_map_insert(m, (emo_value)emo_payload(pair)[1],
                   (emo_value)emo_payload(pair)[2]);
  }
  return m;
}

emo_value emo_map_get(emo_value m, emo_value key) {
  emo_expect_kind(m, EMO_MAP);
  if (!emo_map_key_ok(key)) emo_fatal(emo_map_key_rule);
  int64_t i = emo_map_find(m, key);
  if (i < 0) {
    char *buf = NULL;
    size_t len = 0;
    FILE *f = open_memstream(&buf, &len);
    if (f == NULL) abort();
    emo_debug_dyn(key, f);
    fclose(f);
    fprintf(stderr, "runtime error: no key %.*s in this Map\n", (int)len, buf);
    exit(70);
  }
  return emo_retain(((emo_map_entry *)emo_payload(m)[2])[i].value);
}

/* The store behind `set` and the deep copy: a fresh insert takes the
   map's own claims on the key and the value; a replacement keeps the
   old entries alive until the new ones are in when [replace_barrier]
   is set (self-assignment survives). Nothing is handed out. */
static void emo_map_store(emo_value m, emo_value key, emo_value value,
                          bool replace_barrier) {
  emo_expect_kind(m, EMO_MAP);
  int64_t i = emo_map_find(m, key);
  uintptr_t *p = emo_payload(m);
  if (i >= 0) {
    /* the write barrier: the map owns its entries */
    emo_map_entry *slot = (emo_map_entry *)p[2];
    if (replace_barrier) {
      emo_retain(key);
      emo_retain(value);
    }
    emo_release(slot[i].key);
    emo_release(slot[i].value);
    slot[i].key = key;
    slot[i].value = value;
    return;
  }
  int64_t cap = (int64_t)p[1];
  int64_t count = (int64_t)p[0];
  if (cap == count) {
    int64_t ncap = cap < 8 ? 8 : cap * 2;
    emo_map_entry *entries =
        realloc((void *)p[2], (size_t)ncap * sizeof(emo_map_entry));
    if (entries == NULL) abort();
    memset(entries + cap, 0, (size_t)(ncap - cap) * sizeof(emo_map_entry));
    p[1] = (uintptr_t)ncap;
    p[2] = (uintptr_t)entries;
  }
  emo_map_entry *entries = (emo_map_entry *)p[2];
  entries[count].key = key;
  entries[count].value = value;
  emo_retain(key); /* the map owns its entries */
  emo_retain(value);
  entries[count].next = -1;
  p[0] = (uintptr_t)(count + 1);
  uintptr_t mask = p[3];
  if (p[4] == (uintptr_t)NULL ||
      (uint64_t)(count + 1) * 2 > (uint64_t)(mask + 1))
    emo_map_rehash(m);
  else {
    int64_t *buckets = (int64_t *)p[4];
    uint64_t h = emo_hash_key(key);
    entries[count].next = buckets[h & mask];
    buckets[h & mask] = count;
  }
}

/* The insert `Map.new` and the deep copy use: fresh inserts only, so
   the map takes its own claims, and no result is handed out. */
static void emo_map_insert(emo_value m, emo_value key, emo_value value) {
  emo_map_store(m, key, value, false);
}

emo_value emo_map_set(emo_value m, emo_value key, emo_value value) {
  emo_expect_kind(m, EMO_MAP);
  if (!emo_map_key_ok(key)) emo_fatal(emo_map_key_rule);
  emo_map_store(m, key, value, true);
  return emo_retain(m); /* the chained call hands the caller its own claim */
}

/* Rehashes every live entry into a bucket array sized for the load. */
static void emo_map_rehash(emo_value m) {
  uintptr_t *p = emo_payload(m);
  int64_t cap = (int64_t)p[1];
  int64_t nbuckets = 8;
  while ((uint64_t)cap * 2 > (uint64_t)nbuckets) nbuckets <<= 1;
  int64_t *buckets = emo_owned_alloc((size_t)nbuckets * sizeof(int64_t));
  for (int64_t i = 0; i < nbuckets; i++) buckets[i] = -1;
  emo_map_entry *entries = (emo_map_entry *)p[2];
  uintptr_t mask = (uintptr_t)(nbuckets - 1);
  for (int64_t i = 0; i < cap; i++) {
    if (entries[i].key == 0) continue;
    uint64_t h = emo_hash_key(entries[i].key);
    entries[i].next = buckets[h & mask];
    buckets[h & mask] = i;
  }
  free((void *)p[4]); /* the superseded bucket array */
  p[3] = mask;
  p[4] = (uintptr_t)buckets;
}

bool emo_map_has(emo_value m, emo_value key) {
  emo_expect_kind(m, EMO_MAP);
  if (!emo_map_key_ok(key)) return false; /* never storable, so never present */
  return emo_map_find(m, key) >= 0;
}

emo_value emo_map_remove(emo_value m, emo_value key) {
  emo_expect_kind(m, EMO_MAP);
  if (!emo_map_key_ok(key)) return emo_retain(m);
  uintptr_t *p = emo_payload(m);
  if (p[4] == (uintptr_t)NULL) return emo_retain(m);
  emo_map_entry *entries = (emo_map_entry *)p[2];
  int64_t *buckets = (int64_t *)p[4];
  uintptr_t mask = p[3];
  int64_t *link = &buckets[emo_hash_key(key) & mask];
  while (*link >= 0) {
    emo_map_entry *e = &entries[*link];
    if (e->key != 0 && emo_eq_dyn(e->key, key)) {
      int64_t i = *link;
      int64_t count = (int64_t)p[0];
      emo_release(e->key); /* the map drops the removed entry */
      emo_release(e->value);
      *link = e->next;
      /* compaction keeps the array the insertion order — the entries
         after the removed slot shift left, so the array index stays
         the append position and a later insert cannot land on a live
         entry */
      memmove(&entries[i], &entries[i + 1],
              (size_t)(count - i - 1) * sizeof(emo_map_entry));
      memset(&entries[count - 1], 0, sizeof(emo_map_entry));
      p[0] = (uintptr_t)(count - 1);
      emo_map_rehash(m); /* every index after the slot shifted */
      return emo_retain(m);
    }
    link = &e->next;
  }
  return emo_retain(m);
}

int64_t emo_map_length(emo_value m) {
  emo_expect_kind(m, EMO_MAP);
  return (int64_t)emo_payload(m)[0];
}

/* The keys or values as an Array, in insertion order. */
static emo_value emo_map_collect(emo_value m, bool values) {
  uintptr_t *p = emo_payload(m);
  int64_t count = (int64_t)p[0];
  int64_t cap = (int64_t)p[1];
  emo_map_entry *entries = (emo_map_entry *)p[2];
  emo_value *out = emo_alloc((size_t)(count > 0 ? count : 1) * sizeof(emo_value));
  int64_t n = 0;
  for (int64_t i = 0; i < cap; i++) {
    if (entries[i].key == 0) continue;
    out[n++] = values ? entries[i].value : entries[i].key;
  }
  return emo_array_new(n, out);
}

emo_value emo_map_keys(emo_value m) {
  emo_expect_kind(m, EMO_MAP);
  return emo_map_collect(m, false);
}

emo_value emo_map_values(emo_value m) {
  emo_expect_kind(m, EMO_MAP);
  return emo_map_collect(m, true);
}

/* ---- Reclamation, the release half (step 49) ----

   Every cell frees its holdings at zero: a tuple or array its
   elements, a List its struct and nodes, a Map its entries and
   buckets, an ArrayBuilder its items and buffer, an instance its
   fields, a closure its captures, a Box its contents. The remaining
   kinds — String, Bytes, Enum, Int64, Float64, Pid — hold no cell
   words, so their release is the free alone. */

void emo_gc_root_unlink(emo_value ref);

void emo_release(emo_value v) {
  if (v == 0 || (v & 7) != 0) return;
  if (--*emo_rc_of(v) > 0) return;
  emo_identity_live--;
  uintptr_t *p = emo_payload(v);
  switch (emo_cell_kind(v)) {
  case EMO_TUPLE:
  case EMO_ARRAY: {
    /* [header][len][elements...] */
    int64_t n = (int64_t)p[0];
    for (int64_t i = 0; i < n; i++) emo_release((emo_value)p[i + 1]);
    break;
  }
  case EMO_INSTANCE: {
    /* [header][vtable][fields...] */
    const emo_vtable *vt = (const emo_vtable *)p[0];
    for (int64_t i = 0; i < vt->field_count; i++)
      emo_release((emo_value)p[i + 1]);
    break;
  }
  case EMO_CLOSURE: {
    /* [header][fn][ncaps][captured...] */
    int64_t ncaps = (int64_t)p[1];
    for (int64_t i = 0; i < ncaps; i++) emo_release((emo_value)p[i + 2]);
    break;
  }
  case EMO_LIST: {
    /* [header][emo_list *] — the struct and every node */
    emo_list *l = (emo_list *)*p;
    for (emo_list_node *n = l->head; n != NULL;) {
      emo_list_node *next = n->next;
      emo_release(n->v);
      free(n);
      n = next;
    }
    free(l);
    break;
  }
  case EMO_MAP: {
    /* [header][count][cap][entries][bucket_mask][buckets] */
    emo_map_entry *entries = (emo_map_entry *)p[2];
    int64_t cap = (int64_t)p[1];
    for (int64_t i = 0; i < cap; i++)
      if (entries[i].key != 0) {
        emo_release(entries[i].key);
        emo_release(entries[i].value);
      }
    free(entries);
    free((void *)p[4]);
    break;
  }
  case EMO_BUILDER: {
    /* [header][size][cap][items] */
    int64_t size = (int64_t)p[0];
    for (int64_t i = 0; i < size; i++) emo_release(((emo_value *)p[2])[i]);
    free((void *)p[2]);
    break;
  }
  case EMO_BOX:
    /* [header][payload] */
    emo_release((emo_value)p[0]);
    break;
  case EMO_ATOMIC:
    /* [header][payload] — the cell owns its contents, as a Box does */
    emo_release(
        (emo_value)__atomic_load_n(p, __ATOMIC_SEQ_CST));
    break;
  case EMO_REF:
    /* [header][the root's word] — dying leaves the registry */
    emo_gc_root_unlink((emo_value)v);
    break;
  default:
    break; /* String, Bytes, Enum, Int64, Float64, Pid, socket handles */
  }
  free((emo_cell *)v);
}

/* ---- Instances (T23.5) ---- */

emo_value emo_instance_new(const emo_vtable *vt, int64_t nfields) {
  /* [header][vtable][fields...] */
  emo_value v = emo_cell_new(EMO_INSTANCE, nfields + 1);
  *emo_payload(v) = (uintptr_t)vt;
  return v;
}

const emo_vtable *emo_vtable_of(emo_value instance) {
  instance = emo_expect_kind(instance, EMO_INSTANCE);
  return (const emo_vtable *)*emo_payload(instance);
}

/* The dynamic send's fork: an instance answers through its vtable, a
   non-instance takes the builtin helper that owns the method name. */
int emo_is_instance(emo_value v) { return emo_cell_kind(v) == EMO_INSTANCE; }

emo_value emo_instance_field(emo_value instance, int64_t i) {
  instance = emo_expect_kind(instance, EMO_INSTANCE);
  if (i < 0 || i >= (int64_t)((const emo_vtable *)*emo_payload(instance))->field_count)
    emo_fatal("a field index is out of range for its struct");
  return (emo_value)emo_payload(instance)[i + 1];
}

void emo_set_field(emo_value instance, int64_t i, emo_value v) {
  instance = emo_expect_kind(instance, EMO_INSTANCE);
  if (i < 0 || i >= (int64_t)((const emo_vtable *)*emo_payload(instance))->field_count)
    emo_fatal("a field index is out of range for its struct");
  /* the write barrier (CHECK.md): the instance owns its field, so the
     store retains the new value and releases the overwritten one */
  emo_retain(v);
  uintptr_t old = emo_payload(instance)[i + 1];
  emo_payload(instance)[i + 1] = (uintptr_t)v;
  emo_release((emo_value)old);
}

bool emo_is_struct(emo_value instance, const emo_vtable *vt) {
  if (emo_cell_kind(instance) != EMO_INSTANCE) return false;
  return (const emo_vtable *)*emo_payload(instance) == vt;
}

/* The name-to-slot map is immutable per vtable, and interpreted code
   reads the same few fields of the same few structs over and over — a
   direct-mapped memo answers the repeats without the strcmp scan; any
   miss falls back to it. */
typedef struct {
  const emo_vtable *vt;
  const char *name;
  int64_t index;
} emo_field_slot;

emo_value emo_field_by_name(emo_value instance, const char *name) {
  const emo_vtable *vt = emo_vtable_of(instance);
  static emo_field_slot memo[1024];
  uint64_t h = (uint64_t)(uintptr_t)vt;
  for (const unsigned char *p = (const unsigned char *)name; *p; p++)
    h = (h * 131) + *p;
  emo_field_slot *e = &memo[h & 1023];
  if (e->vt == vt && e->name == name)
    return (emo_value)emo_payload(instance)[e->index + 1];
  for (int64_t i = 0; i < vt->field_count; i++)
    if (strcmp(vt->field_names[i], name) == 0) {
      e->vt = vt;
      e->name = name;
      e->index = i;
      return (emo_value)emo_payload(instance)[i + 1];
    }
  fprintf(stderr, "runtime error: no field `%s` on #%s\n", name,
          vt->struct_name);
  exit(70);
}

void emo_set_field_by_name(emo_value instance, const char *name, emo_value v) {
  const emo_vtable *vt = emo_vtable_of(instance);
  for (int64_t i = 0; i < vt->field_count; i++) {
    if (strcmp(vt->field_names[i], name) == 0) {
      emo_set_field(instance, i, v);
      return;
    }
  }
  fprintf(stderr, "runtime error: no field `%s` on #%s\n", name,
          vt->struct_name);
  exit(70);
}

bool emo_is_iface(emo_value instance, const emo_iface *ifc) {
  if (emo_cell_kind(instance) != EMO_INSTANCE) return false;
  const emo_vtable *vt = (const emo_vtable *)*emo_payload(instance);
  for (int64_t i = 0; i < ifc->method_count; i++) {
    bool found = false;
    for (int64_t j = 0; j < vt->method_count; j++) {
      if (strcmp(vt->methods[j].method_name, ifc->methods[i].method_name) == 0 &&
          vt->methods[j].method_arity == ifc->methods[i].method_arity) {
        found = true;
        break;
      }
    }
    if (!found) return false;
  }
  return true;
}

/* ---- Enums (T23.5) ---- */

emo_value emo_enum_new(const char *enum_name, const char *member) {
  size_t elen = strlen(enum_name), mlen = strlen(member);
  /* [header][elen][ebytes...][mlen][mbytes...] — one byte per char in
     words, len words each */
  emo_value v = emo_cell_new(EMO_ENUM, 2 + (int64_t)((elen + 7) / 8) +
                                       1 + (int64_t)((mlen + 7) / 8));
  uintptr_t *p = emo_payload(v);
  *p++ = elen;
  memcpy(p, enum_name, elen);
  p += (elen + 7) / 8;
  *p++ = mlen;
  memcpy(p, member, mlen);
  return v;
}

static bool emo_enum_words_equal(uintptr_t *p, const char *s) {
  uintptr_t len = *p;
  if (len != strlen(s)) return false;
  return memcmp(p + 1, s, len) == 0;
}

bool emo_enum_is(emo_value v, const char *enum_name, const char *member) {
  if (emo_cell_kind(v) != EMO_ENUM) return false;
  uintptr_t *p = emo_payload(v);
  if (!emo_enum_words_equal(p, enum_name)) return false;
  p += 1 + (*p + 7) / 8;
  return emo_enum_words_equal(p, member);
}

/* ---- Closures (T23.5) ---- */

emo_value emo_closure_new(emo_closure_fn fn, int64_t ncaps,
                          const emo_value *caps) {
  /* [header][fn][ncaps][captured...] — the capture count rides in the
     cell so release can free the captures */
  emo_value v = emo_cell_new(EMO_CLOSURE, ncaps + 2);
  uintptr_t *p = emo_payload(v);
  *p++ = (uintptr_t)fn;
  *p++ = (uintptr_t)ncaps;
  for (int64_t i = 0; i < ncaps; i++) {
    *p++ = (uintptr_t)caps[i];
    emo_retain(caps[i]);
  }
  return v;
}

emo_closure_fn emo_closure_fn_of(emo_value closure) {
  closure = emo_expect_kind(closure, EMO_CLOSURE);
  return (emo_closure_fn)*emo_payload(closure);
}

emo_value emo_closure_get(emo_value closure, int64_t i) {
  closure = emo_expect_kind(closure, EMO_CLOSURE);
  return (emo_value)emo_payload(closure)[i + 2];
}

emo_value emo_closure_call0(emo_value f) {
  emo_closure_fn fn = emo_closure_fn_of(f);
  return fn(f, NULL); /* the body's __ret claim */
}

emo_value emo_closure_call1(emo_value f, emo_value a) {
  emo_closure_fn fn = emo_closure_fn_of(f);
  emo_value args[1] = {(uintptr_t)a};
  return fn(f, args);
}

emo_value emo_closure_call2(emo_value f, emo_value a, emo_value b) {
  emo_closure_fn fn = emo_closure_fn_of(f);
  emo_value args[2] = {(uintptr_t)a, (uintptr_t)b};
  return fn(f, args);
}

emo_value emo_closure_call3(emo_value f, emo_value a, emo_value b, emo_value c) {
  emo_closure_fn fn = emo_closure_fn_of(f);
  emo_value args[3] = {(uintptr_t)a, (uintptr_t)b, (uintptr_t)c};
  return fn(f, args);
}

emo_value emo_closure_call4(emo_value f, emo_value a, emo_value b, emo_value c,
                            emo_value d) {
  emo_closure_fn fn = emo_closure_fn_of(f);
  emo_value args[4] = {(uintptr_t)a, (uintptr_t)b, (uintptr_t)c, (uintptr_t)d};
  return fn(f, args);
}

/* A tuple and an array index and measure alike: both keep their
   length in the first payload word. */

static bool emo_is_sequence(emo_value v) {
  uintptr_t k = emo_cell_kind(v);
  return k == EMO_TUPLE || k == EMO_ARRAY;
}

emo_value emo_index(emo_value v, int64_t i) {
  if (!emo_is_sequence(v)) emo_fatal("only tuples and arrays are indexable");
  int64_t n = emo_length(v);
  if (i < 0 || i >= n) {
    fprintf(stderr,
            "runtime error: index %lld is out of bounds for a length-%lld "
            "%s\n",
            (long long)i, (long long)n,
            emo_cell_kind(v) == EMO_TUPLE ? "tuple" : "array");
    exit(70);
  }
  return (emo_value)emo_payload(v)[i + 1];
}

int64_t emo_length(emo_value v) {
  uintptr_t k = emo_cell_kind(v);
  if (k == EMO_LIST) return emo_list_length(v);
  if (k == EMO_BUILDER) return emo_builder_length(v);
  if (k == EMO_MAP) return emo_map_length(v);
  if (k != EMO_TUPLE && k != EMO_ARRAY && k != EMO_BYTES && k != EMO_STRING)
    emo_fatal(
        "only strings, Bytes, tuples, arrays, Lists, ArrayBuilders, and Maps "
        "have a length");
  return (int64_t)*emo_payload(v);
}

bool emo_is_tuple(emo_value v) { return emo_cell_kind(v) == EMO_TUPLE; }

/* ---- printf ----

   The C target anchors on libc: every numeric conversion builds its C
   format string and goes through snprintf, so flags, width, precision,
   and rounding are the platform printf's own — which is the contract.
   `%s` and `%c` render by hand (Emo strings are (len, bytes) and may
   hold NULs), with byte-measured width and precision; the `0` flag is
   ignored there, space padding applies. Argument mismatches are the
   interpreter's E3001 as a fatal runtime error. */

typedef struct {
  char *bytes;
  size_t len;
  size_t cap;
} emo_printf_buf;

static void emo_printf_reserve(emo_printf_buf *b, size_t extra) {
  if (b->len + extra <= b->cap) return;
  size_t cap = b->cap ? b->cap : 128;
  while (cap < b->len + extra) cap *= 2;
  char *nb = realloc(b->bytes, cap);
  if (nb == NULL) abort();
  b->bytes = nb;
  b->cap = cap;
}

static void emo_printf_addn(emo_printf_buf *b, const char *bytes, size_t n) {
  emo_printf_reserve(b, n);
  memcpy(b->bytes + b->len, bytes, n);
  b->len += n;
}

static void emo_printf_addc(emo_printf_buf *b, char c) {
  emo_printf_reserve(b, 1);
  b->bytes[b->len++] = c;
}

static void emo_printf_addspaces(emo_printf_buf *b, int64_t n) {
  while (n-- > 0) emo_printf_addc(b, ' ');
}

/* One snprintf conversion into the buffer, growing as snprintf
   reports the needed size. */
static void emo_printf_addf(emo_printf_buf *b, const char *spec, ...) {
  va_list ap, ap2;
  va_start(ap, spec);
  va_copy(ap2, ap);
  int n = vsnprintf(NULL, 0, spec, ap);
  va_end(ap);
  if (n >= 0) {
    emo_printf_reserve(b, (size_t)n + 1);
    vsnprintf(b->bytes + b->len, (size_t)n + 1, spec, ap2);
    b->len += (size_t)n;
  }
  va_end(ap2);
}

/* C's %F is %f with INF and NAN spelled uppercase. */
static void emo_printf_addf_upper(emo_printf_buf *b, const char *spec,
                                  double v) {
  size_t start = b->len;
  emo_printf_addf(b, spec, v);
  size_t i = start;
  while (i + 3 <= b->len) {
    if ((b->bytes[i] == 'i' && b->bytes[i + 1] == 'n' &&
         b->bytes[i + 2] == 'f') ||
        (b->bytes[i] == 'n' && b->bytes[i + 1] == 'a' &&
         b->bytes[i + 2] == 'n')) {
      b->bytes[i] = (char)(b->bytes[i] - 'a' + 'A');
      b->bytes[i + 1] = (char)(b->bytes[i + 1] - 'a' + 'A');
      b->bytes[i + 2] = (char)(b->bytes[i + 2] - 'a' + 'A');
      i += 3;
    } else {
      i++;
    }
  }
}

/* Assemble "%" flags width ".prec" conv into out. */
static void emo_printf_spec(char *out, const char *flags, const char *width,
                            const char *prec, const char *conv) {
  size_t n = 0;
  out[n++] = '%';
  for (const char *p = flags; *p != 0;) out[n++] = *p++;
  for (const char *p = width; *p != 0;) out[n++] = *p++;
  for (const char *p = prec; *p != 0;) out[n++] = *p++;
  for (const char *p = conv; *p != 0;) out[n++] = *p++;
  out[n] = 0;
}

static const char *emo_printf_kind_name(emo_value v) {
  if ((v & 7) == 0b001) return "Bool";
  if ((v & 7) == 0b011) return "Char";
  if ((v & 7) == 0b101) return "Byte";
  if ((v & 7) == 0b111) return "Void";
  switch (emo_cell_kind(v)) {
    case EMO_INT64: return "Int64";
    case EMO_FLOAT64: return "Float64";
    case EMO_STRING: return "String";
    case EMO_TUPLE: return "Tuple";
    case EMO_ARRAY: return "Array";
    case EMO_BOX: return "Box";
    case EMO_ATOMIC: return "Atomic";
    case EMO_BYTES: return "Bytes";
    case EMO_LIST: return "List";
    case EMO_PID: return "Pid";
    case EMO_TCP_CONN: return "TcpConn";
    case EMO_TCP_LISTENER: return "TcpListener";
    case EMO_UDP_SOCKET: return "UdpSocket";
    case EMO_MAP: return "Map";
    case EMO_BUILDER: return "ArrayBuilder";
    default: return "value";
  }
}

static const char *emo_printf_slot_expects(char conv) {
  switch (conv) {
    case 'c': return "a Char, Byte, or Int64";
    case 's': return "a String";
    case 'f':
    case 'F':
    case 'e':
    case 'E':
    case 'g':
    case 'G': return "a Float64";
    default: return "an Int64";
  }
}

static void emo_printf_wrong(char conv, emo_value v) {
  char message[128];
  snprintf(message, sizeof message, "printf: `%%%c` expects %s, got %s", conv,
           emo_printf_slot_expects(conv), emo_printf_kind_name(v));
  emo_fatal(message);
}

static emo_value emo_printf_next(emo_value args, int64_t *next, int64_t nargs) {
  if (*next >= nargs)
    emo_fatal("printf: the format consumes more arguments than the array "
              "has elements");
  return emo_index(args, (*next)++);
}

static int64_t emo_printf_pull_i64(emo_value args, int64_t *next,
                                   int64_t nargs, char conv) {
  emo_value v = emo_printf_next(args, next, nargs);
  if (emo_cell_kind(v) != EMO_INT64) emo_printf_wrong(conv, v);
  return emo_unbox_i64(v);
}

void emo_printf(emo_str fmt, emo_value args) {
  if (emo_cell_kind(args) != EMO_TUPLE)
    emo_fatal("printf: data must be a Tuple");
  int64_t nargs = emo_length(args);
  /* Count the consumed slots before rendering anything: the
     interpreter fails upfront, so a mismatched format never emits a
     partial line there — match that here. */
  int64_t slots = 0;
  for (size_t k = 0; k < (size_t)fmt.len; k++) {
    if (fmt.bytes[k] != '%') continue;
    k++;
    if (k >= (size_t)fmt.len) break;
    if (fmt.bytes[k] == '%') continue;
    while (k < (size_t)fmt.len && (fmt.bytes[k] == '-' || fmt.bytes[k] == '+' ||
                                   fmt.bytes[k] == ' ' || fmt.bytes[k] == '#' ||
                                   fmt.bytes[k] == '0'))
      k++;
    if (k < (size_t)fmt.len && fmt.bytes[k] == '*') {
      slots++;
      k++;
    } else {
      while (k < (size_t)fmt.len && fmt.bytes[k] >= '0' && fmt.bytes[k] <= '9')
        k++;
    }
    if (k < (size_t)fmt.len && fmt.bytes[k] == '.') {
      k++;
      if (k < (size_t)fmt.len && fmt.bytes[k] == '*') {
        slots++;
        k++;
      } else {
        while (k < (size_t)fmt.len && fmt.bytes[k] >= '0' &&
               fmt.bytes[k] <= '9')
          k++;
      }
    }
    if (k >= (size_t)fmt.len) break;
    if (fmt.bytes[k] != '%') slots++;
  }
  if (slots != nargs) {
    char message[128];
    snprintf(message, sizeof message,
             "printf: the format consumes %lld argument(s), the tuple has %lld "
             "element(s)",
             (long long)slots, (long long)nargs);
    emo_fatal(message);
  }
  int64_t next = 0;
  emo_printf_buf b = {NULL, 0, 0};
  char flags[8], wbuf[24], pbuf[24], spec[72], message[128];
  size_t i = 0;
  const size_t len = (size_t)fmt.len;
  while (i < len) {
    char c = fmt.bytes[i];
    if (c != '%') {
      emo_printf_addc(&b, c);
      i++;
      continue;
    }
    i++;
    if (i >= len) emo_fatal("printf: the format ends with a lone `%`");
    if (fmt.bytes[i] == '%') {
      emo_printf_addc(&b, '%');
      i++;
      continue;
    }
    int minus = 0, plus = 0, space = 0, hash = 0, zero = 0;
    for (;;) {
      if (i >= len) break;
      char f = fmt.bytes[i];
      if (f == '-') {
        minus = 1;
        i++;
      } else if (f == '+') {
        plus = 1;
        i++;
      } else if (f == ' ') {
        space = 1;
        i++;
      } else if (f == '#') {
        hash = 1;
        i++;
      } else if (f == '0') {
        zero = 1;
        i++;
      } else {
        break;
      }
    }
    int has_width = 0;
    int64_t width = 0;
    if (i < len && fmt.bytes[i] == '*') {
      has_width = 1;
      i++;
      width = emo_printf_pull_i64(args, &next, nargs, '*');
      if (width < 0) {
        minus = 1;
        width = -width;
      }
    } else if (i < len && fmt.bytes[i] >= '0' && fmt.bytes[i] <= '9') {
      has_width = 1;
      while (i < len && fmt.bytes[i] >= '0' && fmt.bytes[i] <= '9') {
        width = width * 10 + (fmt.bytes[i] - '0');
        if (width > 999999999) width = 999999999;
        i++;
      }
    }
    int has_prec = 0;
    int64_t prec = 0;
    if (i < len && fmt.bytes[i] == '.') {
      i++;
      has_prec = 1;
      if (i < len && fmt.bytes[i] == '*') {
        i++;
        prec = emo_printf_pull_i64(args, &next, nargs, '*');
        if (prec < 0) has_prec = 0; /* C17: negative precision is omitted */
      } else {
        while (i < len && fmt.bytes[i] >= '0' && fmt.bytes[i] <= '9') {
          prec = prec * 10 + (fmt.bytes[i] - '0');
          if (prec > 999999999) prec = 999999999;
          i++;
        }
      }
    }
    if (i < len && (fmt.bytes[i] == 'h' || fmt.bytes[i] == 'l' ||
                    fmt.bytes[i] == 'L' || fmt.bytes[i] == 'z' ||
                    fmt.bytes[i] == 'j' || fmt.bytes[i] == 't'))
      emo_fatal("printf: length modifiers (`h`, `l`, `ll`, `z`, ...) have no "
                "meaning in Emo");
    if (i >= len) emo_fatal("printf: the format ends with a bare `%`");
    char conv = fmt.bytes[i++];
    int nflags = 0;
    if (minus) flags[nflags++] = '-';
    if (plus) flags[nflags++] = '+';
    if (space) flags[nflags++] = ' ';
    if (hash) flags[nflags++] = '#';
    if (zero && !minus) flags[nflags++] = '0';
    flags[nflags] = 0;
    wbuf[0] = 0;
    if (has_width) snprintf(wbuf, sizeof wbuf, "%lld", (long long)width);
    pbuf[0] = 0;
    if (has_prec) snprintf(pbuf, sizeof pbuf, ".%lld", (long long)prec);
    switch (conv) {
      case 'd':
      case 'i':
      case 'u':
      case 'o':
      case 'x':
      case 'X': {
        emo_value v = emo_printf_next(args, &next, nargs);
        if (emo_cell_kind(v) != EMO_INT64) emo_printf_wrong(conv, v);
        int64_t n = emo_unbox_i64(v);
        char convstr[4] = {'l', 'l',
                           (char)((conv == 'd' || conv == 'i') ? 'd' : conv), 0};
        emo_printf_spec(spec, flags, wbuf, pbuf, convstr);
        emo_printf_addf(&b, spec, n);
        break;
      }
      case 'c': {
        emo_value v = emo_printf_next(args, &next, nargs);
        char chbuf[4];
        int chlen;
        if ((v & 7) == 0b011) {
          /* a Char is one code point: all of its UTF-8 bytes */
          chlen = emo_utf8_put(chbuf, emo_char_of(v));
        } else if (emo_cell_kind(v) == EMO_INT64) {
          chbuf[0] = (char)(unsigned char)(emo_unbox_i64(v) & 0xFF);
          chlen = 1;
        } else {
          emo_printf_wrong(conv, v);
          chlen = 0;
        }
        if (width > chlen && !minus) emo_printf_addspaces(&b, width - chlen);
        for (int k = 0; k < chlen; k++) emo_printf_addc(&b, chbuf[k]);
        if (width > chlen && minus) emo_printf_addspaces(&b, width - chlen);
        break;
      }
      case 's': {
        emo_value v = emo_printf_next(args, &next, nargs);
        if (emo_cell_kind(v) != EMO_STRING) emo_printf_wrong(conv, v);
        emo_str s = emo_str_of(v);
        int64_t n = s.len;
        if (has_prec && prec < n) n = prec;
        int64_t missing = width - n;
        if (missing > 0 && !minus) emo_printf_addspaces(&b, missing);
        emo_printf_addn(&b, s.bytes, (size_t)n);
        if (missing > 0 && minus) emo_printf_addspaces(&b, missing);
        break;
      }
      case 'f':
      case 'F':
      case 'e':
      case 'E':
      case 'g':
      case 'G': {
        emo_value v = emo_printf_next(args, &next, nargs);
        if (emo_cell_kind(v) != EMO_FLOAT64) emo_printf_wrong(conv, v);
        double d = emo_unbox_f64(v);
        char convstr[2] = {(char)(conv == 'F' ? 'f' : conv), 0};
        emo_printf_spec(spec, flags, wbuf, pbuf, convstr);
        if (conv == 'F') emo_printf_addf_upper(&b, spec, d);
        else emo_printf_addf(&b, spec, d);
        break;
      }
      case 'a':
      case 'A':
        snprintf(message, sizeof message,
                 "printf: hex-float conversion `%%%c` is not supported", conv);
        emo_fatal(message);
      case 'n':
        emo_fatal("printf: `%n` is not supported (it writes through pointers)");
      case 'p':
        emo_fatal("printf: `%p` is not supported (Emo has no pointers)");
      default:
        snprintf(message, sizeof message, "printf: unknown conversion `%%%c`",
                 conv);
        emo_fatal(message);
    }
  }
  if (next != nargs) {
    snprintf(message, sizeof message,
             "printf: the format consumes %lld argument(s), the tuple has %lld "
             "element(s)",
             (long long)next, (long long)nargs);
    emo_fatal(message);
  }
  fwrite(b.bytes, 1, b.len, stdout);
  free(b.bytes); /* the render buffer dies with the call */
}

static int64_t emo_length_bytes(emo_value v) {
  return (int64_t)*emo_payload(v);
}

void emo_no_match(void) {
  emo_fatal("no pattern matched the case scrutinee");
}

emo_value emo_send(emo_value recv, const char *name, int64_t arity,
                   const emo_value *args) {
  const emo_vtable *vt = emo_vtable_of(recv);
  for (int64_t i = 0; i < vt->method_count; i++) {
    if (strcmp(vt->methods[i].method_name, name) == 0 &&
        vt->methods[i].method_arity == arity) {
      if (vt->methods[i].thunk == NULL)
        emo_fatal("message not understood");
      return vt->methods[i].thunk(recv, args); /* the body's __ret claim */
    }
  }
  fprintf(stderr, "runtime error: message not understood: %s/%lld\n", name,
          (long long)arity);
  exit(70);
}

/* ---- Dynamic operations ----
   The interpreter's runtime rules: arithmetic and comparisons need the
   same kind on both sides (int64 with int64, float64 with float64,
   string with string for `+`), equality is structural. A gradual
   operator on two values of different kinds refuses with the
   interpreter's own sentence (E3001): the operator, the rule, and both
   kinds. */

/* The kind a dynamic value wears, by the interpreter's own name. */
static const char *emo_type_name(emo_value v) {
  if ((v & 7) == 0b001) return "Bool";
  if ((v & 7) == 0b011) return "Char";
  if ((v & 7) == 0b101) return "Byte";
  if ((v & 7) == 0b111) return "Void";
  switch (emo_cell_kind(v)) {
    case EMO_INT64: return "Int64";
    case EMO_FLOAT64: return "Float64";
    case EMO_STRING: return "String";
    case EMO_BYTES: return "Bytes";
    case EMO_TUPLE: return "Tuple";
    case EMO_ARRAY: return "Array";
    case EMO_LIST: return "List";
    case EMO_BUILDER: return "ArrayBuilder";
    case EMO_MAP: return "Map";
    case EMO_BOX: return "Box";
    case EMO_ATOMIC: return "Atomic";
    case EMO_REF: return "Ref";
    case EMO_PID: return "Pid";
    case EMO_TCP_CONN: return "TcpConn";
    case EMO_TCP_LISTENER: return "TcpListener";
    case EMO_UDP_SOCKET: return "UdpSocket";
    case EMO_INSTANCE: return "an instance";
    case EMO_ENUM: return "an enum member";
    case EMO_CLOSURE: return "an arrow block";
    default: return "value";
  }
}

/* `x.is(Name)` over the builtin kind names: the value's own kind
   decides, the same rule the interpreter's runtime_is rides. The
   compound words (an instance, an enum member, a closure, a tuple)
   never compare equal, so those receivers answer no. A socket handle
   boxes under its own socket kind, so its name matches here like any
   other cell's; Void a result type is the one kind with no cell, folded
   to the static answer by the emitter. */
bool emo_is_builtin(emo_value v, const char *name) {
  return strcmp(emo_type_name(v), name) == 0;
}

/* The bind-time half of a signature's promise, checked on the dynamic
   word before any unboxing or body statement runs: [arity] >= 0 asks for
   a tuple of that many elements (and ignores [kind]); [arity] == -1
   asks for the builtin kind named by [kind]. Returns [v] unchanged so
   the caller's claim on it is untouched. */
emo_value emo_check_param(emo_value v, const char *pname, const char *expected,
                          const char *kind, int64_t arity) {
  if (arity >= 0) {
    if (emo_is_tuple(v)) {
      int64_t n = emo_length(v);
      if (n == arity) return v;
      char message[512];
      snprintf(message, sizeof message,
               "argument `%s` expects %s, got a tuple of %lld elements",
               pname, expected, (long long)n);
      emo_fatal(message);
    }
  } else if (emo_is_builtin(v, kind)) {
    return v;
  }
  char message[512];
  snprintf(message, sizeof message, "argument `%s` expects %s, got %s", pname,
           expected, emo_type_name(v));
  emo_fatal(message);
}

static EMO_NORETURN void emo_type_mismatch(const char *op, const char *expects,
                                           emo_value a, emo_value b) {
  char message[160];
  snprintf(message, sizeof message,
           "operator `%s` expects %s, got %s and %s", op, expects,
           emo_type_name(a), emo_type_name(b));
  emo_fatal(message);
}

emo_value emo_add_dyn(emo_value a, emo_value b) {
  if ((a & 7) == 0b101 && (b & 7) == 0b101)
    return emo_vbyte((uint8_t)(emo_byte_of(a) + emo_byte_of(b)));
  uintptr_t ka = emo_cell_kind(a), kb = emo_cell_kind(b);
  if (ka == EMO_STRING && kb == EMO_STRING)
    return emo_cell_concat_raw(a, b);
  if (ka == EMO_INT64 && kb == EMO_INT64) {
    int64_t r = (int64_t)((uint64_t)emo_unbox_i64(a) +
                          (uint64_t)emo_unbox_i64(b));
    return emo_box_i64(r);
  }
  if (ka == EMO_FLOAT64 && kb == EMO_FLOAT64)
    return emo_box_f64(
        emo_add_f64(emo_unbox_f64(a), emo_unbox_f64(b)));
  emo_type_mismatch("+", "two numbers or two strings", a, b);
}

static emo_value emo_arith_dyn(emo_value a, emo_value b, char op) {
  if ((a & 7) == 0b101 && (b & 7) == 0b101) {
    int x = emo_byte_of(a), y = emo_byte_of(b);
    if ((op == '/' || op == '%') && y == 0) emo_fatal("division by zero");
    switch (op) {
    case '-': return emo_vbyte((uint8_t)(x - y));
    case '*': return emo_vbyte((uint8_t)(x * y));
    case '/': return emo_vbyte((uint8_t)(x / y));
    default: return emo_vbyte((uint8_t)(x % y));
    }
  }
  uintptr_t ka = emo_cell_kind(a), kb = emo_cell_kind(b);
  if (ka == EMO_INT64 && kb == EMO_INT64) {
    int64_t x = emo_unbox_i64(a), y = emo_unbox_i64(b), r;
    switch (op) {
    case '-': r = (int64_t)((uint64_t)x - (uint64_t)y); break;
    case '*': r = (int64_t)((uint64_t)x * (uint64_t)y); break;
    case '/': r = emo_div_i64(x, y); break;
    default: r = emo_mod_i64(x, y); break;
    }
    return emo_box_i64(r);
  }
  if (ka == EMO_FLOAT64 && kb == EMO_FLOAT64) {
    double x = emo_unbox_f64(a), y = emo_unbox_f64(b);
    switch (op) {
    case '-': return emo_box_f64(emo_sub_f64(x, y));
    case '*': return emo_box_f64(emo_mul_f64(x, y));
    case '/': return emo_box_f64(emo_div_f64(x, y));
    /* the remainder the evaluator answers: fmod, sign of the left */
    default: return emo_box_f64(emo_fmod_f64(x, y));
    }
  }
  char op_name[2] = {op, 0};
  emo_type_mismatch(op_name, "two numbers", a, b);
}

emo_value emo_sub_dyn(emo_value a, emo_value b) {
  return emo_arith_dyn(a, b, '-');
}

emo_value emo_mul_dyn(emo_value a, emo_value b) {
  return emo_arith_dyn(a, b, '*');
}

emo_value emo_div_dyn(emo_value a, emo_value b) {
  return emo_arith_dyn(a, b, '/');
}

/* The logical operators' checked operand: the interpreter's own
   sentence for anything that is not a Bool, naming the operator and
   the kind it met. `&&`/`||` check each side the run actually
   evaluates, so the short-circuit keeps its shortness. */
bool emo_bool_dyn(emo_value v, const char *op) {
  if ((v & 7) == 0b001) return (v >> 3) != 0;
  char message[96];
  snprintf(message, sizeof message,
           "operator `%s` expects two Bools, got %s", op, emo_type_name(v));
  emo_fatal(message);
}

bool emo_not_dyn(emo_value v) {
  if ((v & 7) == 0b001) return (v >> 3) == 0;
  char message[96];
  snprintf(message, sizeof message, "operator `!` expects a Bool, got %s",
           emo_type_name(v));
  emo_fatal(message);
}

emo_value emo_mod_dyn(emo_value a, emo_value b) {
  return emo_arith_dyn(a, b, '%');
}

/* The bitwise and shift doors: two Int64s or two Bytes, the
   evaluator's count rules on the shifts (a negative count refuses,
   a count at or past the width answers zero — the shift helpers the
   static lanes share carry the same rules). */
static emo_value emo_bit_pair_dyn(emo_value a, emo_value b, char op) {
  if ((a & 7) == 0b101 && (b & 7) == 0b101) {
    int x = emo_byte_of(a), y = emo_byte_of(b), r;
    switch (op) {
    case '&': r = x & y; break;
    case '|': r = x | y; break;
    case '^': r = x ^ y; break;
    default: r = x;
    }
    return emo_vbyte((uint8_t)r);
  }
  uintptr_t ka = emo_cell_kind(a), kb = emo_cell_kind(b);
  if (ka == EMO_INT64 && kb == EMO_INT64) {
    int64_t x = emo_unbox_i64(a), y = emo_unbox_i64(b), r;
    switch (op) {
    case '&': r = (int64_t)((uint64_t)x & (uint64_t)y); break;
    case '|': r = (int64_t)((uint64_t)x | (uint64_t)y); break;
    case '^': r = (int64_t)((uint64_t)x ^ (uint64_t)y); break;
    default: r = x;
    }
    return emo_box_i64(r);
  }
  char op_name[2] = {op, 0};
  emo_type_mismatch(op_name, "two Int64s or two Bytes", a, b);
}

emo_value emo_bit_and_dyn(emo_value a, emo_value b) {
  return emo_bit_pair_dyn(a, b, '&');
}

emo_value emo_bit_or_dyn(emo_value a, emo_value b) {
  return emo_bit_pair_dyn(a, b, '|');
}

emo_value emo_bit_xor_dyn(emo_value a, emo_value b) {
  return emo_bit_pair_dyn(a, b, '^');
}

emo_value emo_shl_dyn(emo_value a, emo_value b) {
  if ((a & 7) == 0b101 && (b & 7) == 0b101)
    return emo_vbyte(
        (uint8_t)emo_shl_i64(emo_byte_of(a), (int64_t)emo_byte_of(b)));
  uintptr_t ka = emo_cell_kind(a), kb = emo_cell_kind(b);
  if (ka == EMO_INT64 && kb == EMO_INT64)
    return emo_box_i64(emo_shl_i64(emo_unbox_i64(a), emo_unbox_i64(b)));
  emo_type_mismatch("<<", "two Int64s or two Bytes", a, b);
}

emo_value emo_shr_dyn(emo_value a, emo_value b) {
  if ((a & 7) == 0b101 && (b & 7) == 0b101)
    return emo_vbyte(
        (uint8_t)emo_shr_i64(emo_byte_of(a), (int64_t)emo_byte_of(b)));
  uintptr_t ka = emo_cell_kind(a), kb = emo_cell_kind(b);
  if (ka == EMO_INT64 && kb == EMO_INT64)
    return emo_box_i64(emo_shr_i64(emo_unbox_i64(a), emo_unbox_i64(b)));
  emo_type_mismatch(">>", "two Int64s or two Bytes", a, b);
}

emo_value emo_bnot_dyn(emo_value v) {
  if ((v & 7) == 0b101) return emo_vbyte((uint8_t)~emo_byte_of(v));
  if (emo_cell_kind(v) == EMO_INT64)
    return emo_box_i64((int64_t)~(uint64_t)emo_unbox_i64(v));
  char message[96];
  snprintf(message, sizeof message, "operator `~` expects an Int64, got %s",
           emo_type_name(v));
  emo_fatal(message);
}

emo_value emo_neg_dyn(emo_value v) {
  if (emo_cell_kind(v) == EMO_INT64)
    return emo_box_i64((int64_t)(0ULL - (uint64_t)emo_unbox_i64(v)));
  if (emo_cell_kind(v) == EMO_FLOAT64) return emo_box_f64(-emo_unbox_f64(v));
  char message[96];
  snprintf(message, sizeof message, "operator `-` expects a number, got %s",
           emo_type_name(v));
  emo_fatal(message);
}

bool emo_eq_dyn(emo_value a, emo_value b) {
  if (a == b) return true;
  bool ap = (a & 7) == 0, bp = (b & 7) == 0;
  if (ap != bp) return false;
  if (!ap) return false; /* distinct immediates differ */
  emo_cell *ca = (emo_cell *)a, *cb = (emo_cell *)b;
  if (ca->header != cb->header) return false;
  switch (ca->header) {
  case EMO_INT64: return emo_unbox_i64(a) == emo_unbox_i64(b);
  case EMO_FLOAT64: return emo_unbox_f64(a) == emo_unbox_f64(b);
  case EMO_STRING: return emo_str_eq(emo_str_of(a), emo_str_of(b));
  case EMO_TUPLE:
  case EMO_ARRAY: {
    int64_t na = emo_length(a), nb = emo_length(b);
    if (na != nb) return false;
    for (int64_t i = 0; i < na; i++)
      if (!emo_eq_dyn((emo_value)emo_payload(a)[i + 1],
                      (emo_value)emo_payload(b)[i + 1]))
        return false;
    return true;
  }
  case EMO_BOX: {
    /* the contents borrow their owners' claims; no handout here */
    return emo_eq_dyn((emo_value)*emo_payload(a), (emo_value)*emo_payload(b));
  }
  case EMO_ATOMIC: {
    /* `==` compares the values the cells hold now, each operand an
       atomic load; the loads' claims end here */
    emo_value av = emo_atomic_load(a);
    emo_value bv = emo_atomic_load(b);
    bool eq = emo_eq_dyn(av, bv);
    emo_release(av);
    emo_release(bv);
    return eq;
  }
  case EMO_LIST: {
    /* element-wise, front to back — the Box rule generalized */
    emo_list *la = (emo_list *)*emo_payload(a);
    emo_list *lb = (emo_list *)*emo_payload(b);
    if (la->size != lb->size) return false;
    emo_list_node *na = la->head, *nb = lb->head;
    while (na != NULL && nb != NULL) {
      if (!emo_eq_dyn(na->v, nb->v)) return false;
      na = na->next;
      nb = nb->next;
    }
    return true;
  }
  case EMO_BUILDER: {
    /* element-wise in push order — the List rule over a flat buffer */
    uintptr_t *pa = emo_payload(a), *pb = emo_payload(b);
    if (pa[0] != pb[0]) return false;
    for (int64_t i = 0; i < (int64_t)pa[0]; i++)
      if (!emo_eq_dyn(((emo_value *)pa[2])[i], ((emo_value *)pb[2])[i]))
        return false;
    return true;
  }
  case EMO_INSTANCE: {
    /* Same struct (vtable identity) and equal fields; class references
       compare by identity (a != b was settled above). */
    if (*emo_payload(a) != *emo_payload(b)) return false;
    if (((const emo_vtable *)*emo_payload(a))->is_class) return false;
    int64_t n = ((const emo_vtable *)*emo_payload(a))->field_count;
    for (int64_t i = 0; i < n; i++)
      if (!emo_eq_dyn((emo_value)emo_payload(a)[i + 1],
                      (emo_value)emo_payload(b)[i + 1]))
        return false;
    return true;
  }
  case EMO_ENUM: {
    /* [elen][ebytes...][mlen][mbytes...] compared by name */
    uintptr_t *pa = emo_payload(a), *pb = emo_payload(b);
    uintptr_t elen = *pa, elen_b = *pb;
    if (elen != elen_b) return false;
    uintptr_t skip = 1 + (elen + 7) / 8;
    uintptr_t mlen = pa[skip], mlen_b = pb[skip];
    if (mlen != mlen_b) return false;
    if (memcmp(pa + 1, pb + 1, elen) != 0) return false;
    if (memcmp(pa + skip + 1, pb + skip + 1, mlen) != 0) return false;
    return true;
  }
  case EMO_BYTES: {
    emo_str sa = emo_str_of_bytes(a), sb = emo_str_of_bytes(b);
    return sa.len == sb.len && memcmp(sa.bytes, sb.bytes, (size_t)sa.len) == 0;
  }
  case EMO_PID: return emo_unbox_pid(a) == emo_unbox_pid(b);
  case EMO_TCP_CONN: return emo_unbox_tcp_conn(a) == emo_unbox_tcp_conn(b);
  case EMO_TCP_LISTENER:
    return emo_unbox_tcp_listener(a) == emo_unbox_tcp_listener(b);
  case EMO_UDP_SOCKET:
    return emo_unbox_udp_socket(a) == emo_unbox_udp_socket(b);
  case EMO_MAP: {
    /* Same live keys with equal values — order is presentation. */
    if (emo_payload(a)[0] != emo_payload(b)[0]) return false;
    emo_map_entry *ea = (emo_map_entry *)emo_payload(a)[2];
    int64_t cap = (int64_t)emo_payload(a)[1];
    for (int64_t i = 0; i < cap; i++) {
      if (ea[i].key == 0) continue;
      int64_t j = emo_map_find(b, ea[i].key);
      if (j < 0) return false;
      if (!emo_eq_dyn(ea[i].value,
                      ((emo_map_entry *)emo_payload(b)[2])[j].value))
        return false;
    }
    return true;
  }
  case EMO_CLOSURE: return false; /* identity: distinct creations differ */
  default: return false;
  }
}

/* The strings' three-way compare: byte order, the shorter length
   settling a matched prefix — the compare `sort` answers and the
   ordering operators share. */
int64_t emo_str_cmp(emo_value a, emo_value b) {
  emo_str sa = emo_str_of(a), sb = emo_str_of(b);
  int64_t n = sa.len < sb.len ? sa.len : sb.len;
  int r = memcmp(sa.bytes, sb.bytes, (size_t)n);
  if (r != 0) return r < 0 ? -1 : 1;
  return sa.len < sb.len ? -1 : (sa.len > sb.len ? 1 : 0);
}

/* [op] names the operator the program wrote, so a refusal reads right
   for `>` and `>=` too — they compare in their own order here rather
   than through a swapped `<`. */
static int emo_cmp_dyn(emo_value a, emo_value b, const char *op) {
  if ((a & 7) == 0b101 && (b & 7) == 0b101) {
    int x = emo_byte_of(a), y = emo_byte_of(b);
    return x < y ? -1 : (x > y ? 1 : 0);
  }
  uintptr_t ka = emo_cell_kind(a), kb = emo_cell_kind(b);
  if (ka == EMO_STRING && kb == EMO_STRING) return emo_str_cmp(a, b);
  if (ka == EMO_INT64 && kb == EMO_INT64) {
    int64_t x = emo_unbox_i64(a), y = emo_unbox_i64(b);
    return x < y ? -1 : (x > y ? 1 : 0);
  }
  if (ka == EMO_FLOAT64 && kb == EMO_FLOAT64) {
    double x = emo_unbox_f64(a), y = emo_unbox_f64(b);
    return x < y ? -1 : (x > y ? 1 : 0);
  }
  emo_type_mismatch(op, "two numbers", a, b);
}

bool emo_lt_dyn(emo_value a, emo_value b) { return emo_cmp_dyn(a, b, "<") < 0; }

bool emo_le_dyn(emo_value a, emo_value b) {
  return emo_cmp_dyn(a, b, "<=") <= 0;
}

bool emo_gt_dyn(emo_value a, emo_value b) { return emo_cmp_dyn(a, b, ">") > 0; }

bool emo_ge_dyn(emo_value a, emo_value b) {
  return emo_cmp_dyn(a, b, ">=") >= 0;
}

/* ---- The one stringification rule over dynamic values ---- */

/* Inside an instance's default rendering, strings show quoted and
   tuples/arrays recurse in debug form — the interpreter's
   debug_value. */
static void emo_debug_dyn(emo_value v, FILE *out);

/* The entry module renders bare — the interpreter names the entry
   file's module nothing, so `main.Local` renders as `#Local(...)`; a
   struct in a `main/` subdirectory keeps its full path. */
static const char *emo_struct_display(const emo_vtable *vt) {
  const char *n = vt->struct_name;
  if (strncmp(n, "main.", 5) == 0 && strchr(n + 5, '.') == NULL) return n + 5;
  return n;
}

static void emo_render_dyn(emo_value v, FILE *out) {
  static emo_value render_cycle[256];
  static int render_depth = 0;
  if ((v & 7) == 0b001) {
    fputs((v >> 3) ? "true" : "false", out);
    return;
  }
  if ((v & 7) == 0b011) {
    char buf[4];
    int32_t n = emo_utf8_put(buf, emo_char_of(v));
    fwrite(buf, 1, (size_t)n, out);
    return;
  }
  if ((v & 7) == 0b101) {
    fprintf(out, "%u", (unsigned)emo_byte_of(v));
    return;
  }
  if ((v & 7) == 0b111) {
    fputs("void", out);
    return;
  }
  switch (emo_cell_kind(v)) {
  case EMO_INT64:
    fprintf(out, "%" PRId64, emo_unbox_i64(v));
    return;
  case EMO_FLOAT64: {
    double d = emo_unbox_f64(v);
    fprintf(out, emo_f64_format(d, false), d);
    return;
  }
  case EMO_STRING: {
    emo_str s = emo_str_of(v);
    fwrite(s.bytes, 1, (size_t)s.len, out);
    return;
  }
  case EMO_TUPLE:
  case EMO_ARRAY: {
    bool tuple = emo_cell_kind(v) == EMO_TUPLE;
    fputc(tuple ? '(' : '[', out);
    int64_t n = emo_length(v);
    for (int64_t i = 0; i < n; i++) {
      if (i > 0) fputs(", ", out);
      emo_render_dyn((emo_value)emo_payload(v)[i + 1], out);
    }
    fputc(tuple ? ')' : ']', out);
    return;
  }
  case EMO_BOX:
    fputs("<box>", out);
    return;
  case EMO_REF:
    fputs("<ref>", out);
    return;
  case EMO_ATOMIC:
    fputs("<atomic>", out);
    return;
  case EMO_LIST: {
    emo_list *list = (emo_list *)*emo_payload(v);
    fputs("List[", out);
    bool first = true;
    for (emo_list_node *n = list->head; n != NULL; n = n->next) {
      if (!first) fputs(", ", out);
      first = false;
      emo_render_dyn(n->v, out);
    }
    fputc(']', out);
    return;
  }
  case EMO_BUILDER: {
    uintptr_t *p = emo_payload(v);
    fputs("ArrayBuilder[", out);
    for (int64_t i = 0; i < (int64_t)p[0]; i++) {
      if (i > 0) fputs(", ", out);
      emo_render_dyn(((emo_value *)p[2])[i], out);
    }
    fputc(']', out);
    return;
  }
  case EMO_ENUM: {
    /* the member name only — the interpreter's EnumMember rendering */
    uintptr_t *p = emo_payload(v);
    uintptr_t skip = 1 + (*p + 7) / 8;
    fwrite(p + skip + 1, 1, p[skip], out);
    return;
  }
  case EMO_INSTANCE: {
    const emo_vtable *vt = (const emo_vtable *)*emo_payload(v);
    for (int i = 0; i < render_depth; i++) {
      if (render_cycle[i] == v) {
        fputs("<cycle>", out);
        return;
      }
    }
    if (render_depth < 256) render_cycle[render_depth] = v;
    render_depth++;
    /* Structural rendering, byte-identical with the interpreter: a
       class renders bare `Name(...)`; a struct keeps its `#Name(...)`;
       the class or struct's own `to_string` answers only an explicit call. */
    fprintf(out, vt->is_class ? "%s(" : "#%s(", emo_struct_display(vt));
    for (int64_t i = 0; i < vt->field_count; i++) {
      if (i > 0) fputs(", ", out);
      fprintf(out, "%s: ", vt->field_names[i]);
      emo_debug_dyn((emo_value)emo_payload(v)[i + 1], out);
    }
    fputc(')', out);
    render_depth--;
    return;
  }
  case EMO_CLOSURE:
    fputs("<block>", out);
    return;
  case EMO_BYTES:
    fprintf(out, "Bytes[%lld]", (long long)emo_length_bytes(v));
    return;
  case EMO_MAP: {
    /* The literal's shape, keys and values in debug form — the
       interpreter's to_string for a Map. */
    fputc('{', out);
    uintptr_t *p = emo_payload(v);
    emo_map_entry *entries = (emo_map_entry *)p[2];
    int64_t cap = (int64_t)p[1];
    bool first = true;
    for (int64_t i = 0; i < cap; i++) {
      if (entries[i].key == 0) continue;
      if (!first) fputs(", ", out);
      first = false;
      emo_debug_dyn(entries[i].key, out);
      fputs(": ", out);
      emo_debug_dyn(entries[i].value, out);
    }
    fputc('}', out);
    return;
  }
  case EMO_PID:
    fprintf(out, "<pid %lld>", (long long)emo_unbox_pid(v));
    return;
  case EMO_TCP_CONN:
  case EMO_TCP_LISTENER:
  case EMO_UDP_SOCKET: {
    int64_t fd = (int64_t)*emo_payload(v);
    fprintf(out, "<%s %s>", emo_handle_label(emo_cell_kind(v)),
            emo_net_meta_desc_or(fd, "the socket"));
    return;
  }
  default:
    fputs("<value>", out);
    return;
  }
}

static void emo_debug_dyn(emo_value v, FILE *out) {
  if ((v & 7) == 0 && emo_cell_kind(v) == EMO_STRING) {
    /* quoted, control characters escaped; UTF-8 bytes stay raw */
    emo_str s = emo_str_of(v);
    fputc('"', out);
    for (int64_t i = 0; i < s.len; i++) {
      unsigned char c = (unsigned char)s.bytes[i];
      if (c == '"' || c == '\\') fprintf(out, "\\%c", c);
      else if (c == '\n') fputs("\\n", out);
      else if (c == '\t') fputs("\\t", out);
      else if (c == '\r') fputs("\\r", out);
      else if (c < 0x20) fprintf(out, "\\%03o", c);
      else fputc((char)c, out);
    }
    fputc('"', out);
    return;
  }
  if ((v & 7) == 0 && emo_cell_kind(v) == EMO_TUPLE) {
    fputc('(', out);
    int64_t n = emo_length(v);
    for (int64_t i = 0; i < n; i++) {
      if (i > 0) fputs(", ", out);
      emo_debug_dyn((emo_value)emo_payload(v)[i + 1], out);
    }
    fputc(')', out);
    return;
  }
  if ((v & 7) == 0 && emo_cell_kind(v) == EMO_ARRAY) {
    fputc('[', out);
    int64_t n = emo_length(v);
    for (int64_t i = 0; i < n; i++) {
      if (i > 0) fputs(", ", out);
      emo_debug_dyn((emo_value)emo_payload(v)[i + 1], out);
    }
    fputc(']', out);
    return;
  }
  if ((v & 7) == 0 && emo_cell_kind(v) == EMO_LIST) {
    emo_list *list = (emo_list *)*emo_payload(v);
    fputs("List[", out);
    bool first = true;
    for (emo_list_node *n = list->head; n != NULL; n = n->next) {
      if (!first) fputs(", ", out);
      first = false;
      emo_debug_dyn(n->v, out);
    }
    fputc(']', out);
    return;
  }
  if ((v & 7) == 0 && emo_cell_kind(v) == EMO_BUILDER) {
    uintptr_t *p = emo_payload(v);
    fputs("ArrayBuilder[", out);
    for (int64_t i = 0; i < (int64_t)p[0]; i++) {
      if (i > 0) fputs(", ", out);
      emo_debug_dyn(((emo_value *)p[2])[i], out);
    }
    fputc(']', out);
    return;
  }
  emo_render_dyn(v, out);
}

/* ---- A destructured binding that missed: show the value ---- */

/* The bounded rendering the interpreter's binding-mismatch hint uses: a
   String past 40 bytes is cut (on a UTF-8 scalar boundary), a container
   past four elements collapses to its size, and an enum member shows its
   qualified `Enum.member` spelling. */
static void emo_brief_string(emo_str s, FILE *out) {
  fputc('"', out);
  for (int64_t i = 0; i < s.len; i++) {
    unsigned char c = (unsigned char)s.bytes[i];
    if (c == '"' || c == '\\') fprintf(out, "\\%c", c);
    else if (c == '\n') fputs("\\n", out);
    else if (c == '\t') fputs("\\t", out);
    else if (c == '\r') fputs("\\r", out);
    else if (c < 0x20) fprintf(out, "\\%03o", c);
    else fputc((char)c, out);
  }
  fputc('"', out);
}

static void emo_brief_dyn(emo_value v, FILE *out) {
  if ((v & 7) == 0) {
    uintptr_t k = emo_cell_kind(v);
    if (k == EMO_STRING) {
      emo_brief_string(emo_str_of(v), out);
      return;
    }
    if (k == EMO_TUPLE || k == EMO_ARRAY) {
      bool tuple = k == EMO_TUPLE;
      int64_t n = emo_length(v);
      if (n > 4) {
        fprintf(out, "a %lld-element %s", (long long)n,
                tuple ? "Tuple" : "Array");
        return;
      }
      fputc(tuple ? '(' : '[', out);
      for (int64_t i = 0; i < n; i++) {
        if (i > 0) fputs(", ", out);
        emo_brief_dyn((emo_value)emo_payload(v)[i + 1], out);
      }
      fputc(tuple ? ')' : ']', out);
      return;
    }
    if (k == EMO_LIST) {
      int64_t n = emo_length(v);
      if (n > 4) {
        fprintf(out, "a %lld-element List", (long long)n);
        return;
      }
      emo_list *list = (emo_list *)*emo_payload(v);
      fputs("List[", out);
      bool first = true;
      for (emo_list_node *node = list->head; node != NULL; node = node->next) {
        if (!first) fputs(", ", out);
        first = false;
        emo_brief_dyn(node->v, out);
      }
      fputc(']', out);
      return;
    }
    if (k == EMO_BUILDER) {
      uintptr_t *p = emo_payload(v);
      int64_t n = (int64_t)p[0];
      if (n > 4) {
        fprintf(out, "a %lld-element ArrayBuilder", (long long)n);
        return;
      }
      fputs("ArrayBuilder[", out);
      for (int64_t i = 0; i < n; i++) {
        if (i > 0) fputs(", ", out);
        emo_brief_dyn(((emo_value *)p[2])[i], out);
      }
      fputc(']', out);
      return;
    }
    if (k == EMO_ENUM) {
      uintptr_t *p = emo_payload(v);
      uintptr_t elen = *p;
      fwrite(p + 1, 1, elen, out);
      fputc('.', out);
      p += 1 + (elen + 7) / 8;
      uintptr_t mlen = *p;
      fwrite(p + 1, 1, mlen, out);
      return;
    }
    if (k == EMO_INT64 || k == EMO_FLOAT64) {
      emo_debug_dyn(v, out);
      return;
    }
  } else {
    emo_debug_dyn(v, out);
    return;
  }
  fputs(emo_type_name(v), out);
}

void emo_binding_mismatch(const char *message, emo_value v) {
  char *buf = NULL;
  size_t len = 0;
  FILE *f = open_memstream(&buf, &len);
  if (f == NULL) abort();
  fputs(message, f);
  fputs(": the value is ", f);
  emo_brief_dyn(v, f);
  fclose(f);
  emo_fatal(buf);
}

emo_str emo_to_string_dyn(emo_value v) {
  char *buf = NULL;
  size_t len = 0;
  FILE *f = open_memstream(&buf, &len);
  if (f == NULL) abort();
  emo_render_dyn(v, f);
  fclose(f);
  emo_str s = {(int64_t)len, buf};
  return s;
}

void emo_println_dyn(emo_value v) {
  emo_render_dyn(v, stdout);
  fputc('\n', stdout);
}

void emo_println_pid(int64_t pid) {
  fprintf(stdout, "<pid %lld>\n", (long long)pid);
}

/* ---- Processes and the cooperative scheduler ---- */

typedef struct emo_msg {
  struct emo_msg *next;
  emo_value v;
} emo_msg;

/* The autorelease pool: dynamic words handed out inside one statement
   wait here and release together at the statement boundary (the
   generated `emo_drain`). The ObjC shape — it lets every call site
   pass borrowed words without ownership analysis. */
typedef struct emo_pool {
  emo_value *items;
  int64_t count;
  int64_t cap;
} emo_pool;

static void emo_pool_push(emo_pool *p, emo_value v) {
  if (p->count == p->cap) {
    int64_t ncap = p->cap < 16 ? 16 : p->cap * 2;
    emo_value *items = realloc(p->items, (size_t)ncap * sizeof(emo_value));
    if (items == NULL) abort();
    p->items = items;
    p->cap = ncap;
  }
  p->items[p->count++] = v;
}



typedef struct emo_process {
  int64_t pid;
  ucontext_t ctx;
  struct emo_process *next_run;   /* the run queue's linkage */
  struct emo_process *next_table; /* the live-process table's linkage */
  emo_msg *inbox_head, *inbox_tail;
  int blocked;     /* parked on receive, io, or sleep */
  int finished;    /* body returned or halted */
  int64_t wait_fd; /* -1: parked on a mailbox; >= 0: parked on io */
  int wait_write;  /* 0: wait for readability; 1: writability (the TLS
                      handshake's WANT_WRITE park) */
  int64_t wait_until; /* 0: not sleeping; else the monotonic ms deadline
                         the time package's sleep park wakes at */
  emo_value *spawn_args;
  int64_t spawn_nargs;
  void *top_frame; /* the fiber's autorelease-pool frame stack (emo_frame) */
  void (*entry)(void);
  void *stack; /* the fiber's malloc'd stack — ctx.uc_stack is clobbered
                  by swapcontext on save */
} emo_process;

static emo_process *emo_runq_head = NULL, *emo_runq_tail = NULL;
static emo_process *emo_process_table = NULL;
static emo_process **emo_process_table_tail = &emo_process_table;
static emo_process *emo_current = NULL;

/* The autorelease pool is FRAME-scoped (the ObjC @autoreleasepool
   shape): a generated function enters a pool at its first line and
   exits it at every return, so the words it pools release together —
   and never the caller's. A statement boundary drains the current
   frame's pool, which is exactly the borrow window of the expressions
   in it. The frame stack rides the fiber (the process holds its top),
   so fibers never see each other's pools. */

typedef struct emo_frame {
  emo_pool pool;
  struct emo_frame *parent;
} emo_frame;

static emo_frame *emo_frame_free = NULL;

static emo_frame *emo_frame_alloc(void) {
  emo_frame *f = emo_frame_free;
  if (f != NULL)
    emo_frame_free = f->parent;
  else {
    f = malloc(sizeof(emo_frame));
    if (f == NULL) abort();
  }
  f->pool.items = NULL;
  f->pool.count = 0;
  f->pool.cap = 0;
  return f;
}

static emo_frame *emo_cur_frame(void) {
  if (emo_current == NULL) return NULL; /* nothing runs outside a fiber */
  return emo_current->top_frame;
}

void emo_pool_enter(void) {
  if (emo_current == NULL) return;
  emo_frame *f = emo_frame_alloc();
  f->parent = emo_current->top_frame;
  emo_current->top_frame = f;
}

void emo_pool_exit(void) {
  if (emo_current == NULL) return;
  emo_frame *f = emo_current->top_frame;
  if (f == NULL) return;
  for (int64_t i = 0; i < f->pool.count; i++) emo_release(f->pool.items[i]);
  free(f->pool.items);
  emo_current->top_frame = f->parent;
  f->parent = emo_frame_free;
  emo_frame_free = f;
}

emo_value emo_autorelease(emo_value v) {
  if (v == 0 || (v & 7) != 0) return v;
  emo_frame *pf = emo_cur_frame();
  /* EMO_TRACE is read once: this runs per heap value, and a getenv
     scans the whole environment under a lock every call. */
  static int trace_on = -1;
  if (trace_on < 0) trace_on = getenv("EMO_TRACE") != NULL;
  if (trace_on)
    fprintf(stderr, "[trace] autorelease v=%p frame=%p pid=%lld\n", (void *)v,
            (void *)pf, (long long)(emo_current ? emo_current->pid : -1));
  emo_pool_push(&pf->pool, v);
  return v;
}

void emo_drain(void) {
  emo_frame *f = emo_cur_frame();
  if (f == NULL) return;
  for (int64_t i = 0; i < f->pool.count; i++) emo_release(f->pool.items[i]);
  f->pool.count = 0;
}

/* Releases every frame of the running fiber's chain. A statement
   boundary drains one frame; a fiber that ends mid-stack — a raise, a
   halt — never reaches its own `emo_pool_exit`, and the frames it
   abandons are the last holders of its pooled identities. The chain is
   walked instead of unwinding the C stack, which nothing does: the
   frames are heap-resident and the fiber is simply discarded. */
static void emo_fiber_release_frames(void) {
  if (emo_current == NULL) return;
  emo_frame *f = emo_current->top_frame;
  while (f != NULL) {
    emo_frame *parent = f->parent;
    for (int64_t i = 0; i < f->pool.count; i++) emo_release(f->pool.items[i]);
    free(f->pool.items);
    f->parent = emo_frame_free;
    emo_frame_free = f;
    f = parent;
  }
  emo_current->top_frame = NULL;
}

int64_t emo_identity_live_count(void) { return emo_identity_live; }

static int64_t emo_next_pid = 1;
static int64_t emo_root_pid = -1; /* the entry process: its finish ends
                                     the program */
static ucontext_t emo_sched_ctx;

#define EMO_PROC_STACK_SIZE (8 * 1024 * 1024)

static void *emo_proc_stack_alloc(size_t n) {
  /* mmap'd page-aligned with a guard page below the stack base: a
     ucontext fiber's stack grows down from ss_sp + ss_size toward
     ss_sp, and a stack carved from a plain malloc chunk shares the
     bytes below ss_sp with libmalloc's own bookkeeping — the deepest
     leaf's red-zone write (and any real overflow) lands in the heap's
     metadata, and the program dies later, somewhere unrelated and
     arbitrarily sensitive to the allocation history (the
     c-child-raise shape's SIGBUS that flipped with the executable's
     file-name length, 2026-12-07). The guard page turns the same
     overflow into a fault at the faulting frame. */
  long page_l = sysconf(_SC_PAGESIZE);
  size_t page = page_l > 0 ? (size_t)page_l : 4096;
  size_t bytes = ((n + page - 1) / page) * page + page;
  void *mem = mmap(NULL, bytes, PROT_READ | PROT_WRITE,
                   MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
  if (mem == MAP_FAILED) {
    fputs("emo: out of memory for a process stack\n", stderr);
    abort();
  }
  if (mprotect(mem, page, PROT_NONE) != 0) abort();
  return (char *)mem + page;
}

static void emo_proc_stack_free(void *stack, size_t n) {
  long page_l = sysconf(_SC_PAGESIZE);
  size_t page = page_l > 0 ? (size_t)page_l : 4096;
  size_t bytes = ((n + page - 1) / page) * page + page;
  munmap((char *)stack - page, bytes);
}

static void emo_runq_push(emo_process *p) {
  p->next_run = NULL;
  if (emo_runq_tail == NULL) {
    emo_runq_head = emo_runq_tail = p;
  } else {
    emo_runq_tail->next_run = p;
    emo_runq_tail = p;
  }
}

static emo_process *emo_runq_pop(void) {
  emo_process *p = emo_runq_head;
  if (p == NULL) return NULL;
  emo_runq_head = p->next_run;
  if (emo_runq_head == NULL) emo_runq_tail = NULL;
  p->next_run = NULL;
  return p;
}

/* Every fiber enters here: the site wrapper, then the finish
   transition. (Table registration happens at spawn time — a message
   may arrive before the fiber's first dispatch.) */
static void emo_process_trampoline(void) {
  emo_process *self = emo_current;
  self->entry();
  /* the body's frames closed themselves; the spawn-time references
     drop here */
  self->top_frame = NULL;
  for (int64_t i = 0; i < self->spawn_nargs; i++)
    emo_release(self->spawn_args[i]); /* drop the spawn-time references */
  free(self->spawn_args);
  self->spawn_args = NULL;
  if (getenv("EMO_TRACE"))
    fprintf(stderr, "[trace] exit %lld\n", (long long)self->pid);
  self->finished = 1;
  swapcontext(&self->ctx, &emo_sched_ctx);
  abort(); /* unreachable */
}

int64_t emo_spawn_process(void (*entry)(void), int64_t nargs,
                          const emo_value *args) {
  emo_process *p = calloc(1, sizeof(emo_process));
  if (p == NULL) abort();
  p->pid = emo_next_pid++;
  p->wait_fd = -1;
  p->wait_write = 0;
  p->wait_until = 0;
  p->entry = entry;
  if (nargs > 0) {
    p->spawn_args = malloc((size_t)nargs * sizeof(emo_value));
    if (p->spawn_args == NULL) abort();
    memcpy(p->spawn_args, args, (size_t)nargs * sizeof(emo_value));
    for (int64_t i = 0; i < nargs; i++)
      emo_retain(p->spawn_args[i]); /* the child owns its arguments */
    p->spawn_nargs = nargs;
  }
  /* Every process, the root one included, runs on one of these, so the size
     is what bounds recursion. Match the OS default for a main thread: a
     smaller stack overflows into the neighbouring heap silently instead of
     faulting, which corrupts live cells rather than reporting anything. */
  p->stack = emo_proc_stack_alloc(EMO_PROC_STACK_SIZE);
  getcontext(&p->ctx);
  p->ctx.uc_stack.ss_sp = p->stack;
  p->ctx.uc_stack.ss_size = EMO_PROC_STACK_SIZE;
  p->ctx.uc_link = &emo_sched_ctx;
  makecontext(&p->ctx, emo_process_trampoline, 0);
  if (emo_current == NULL && emo_root_pid == -1) emo_root_pid = p->pid;
  *emo_process_table_tail = p;
  emo_process_table_tail = &p->next_table;
  emo_runq_push(p);
  if (getenv("EMO_TRACE"))
    fprintf(stderr, "[trace] spawn %lld (from %lld)\n", (long long)p->pid,
            (long long)(emo_current ? emo_current->pid : 0));
  return p->pid;
}

emo_value *emo_process_spawn_args(void) { return emo_current->spawn_args; }

int64_t emo_process_self_pid(void) { return emo_current->pid; }

/* The current fiber leaves the CPU for the scheduler. */
static void emo_yield_to_sched(void) {
  emo_process *self = emo_current;
  swapcontext(&self->ctx, &emo_sched_ctx);
}

void emo_process_halt_current(void) {
  emo_fiber_release_frames();
  emo_current->finished = 1;
  swapcontext(&emo_current->ctx, &emo_sched_ctx);
  abort(); /* unreachable */
}

static int emo_fatal_is_child(void) {
  return emo_current != NULL && emo_current->pid != emo_root_pid;
}

/* An uncaught raise. The root's is the program's outcome (T23.6): render
   the interpreter's E3010 message and exit 1. A spawned process's ends
   only that process, the interpreter's `Exit_raised` — the scheduler
   reaps the fiber and the program runs on, so a bad event cannot kill a
   whole UI. Nothing unwinds the C stack either way, which is why the
   `setjmp`/`longjmp` the error-handling decision priced in is not
   needed: a dead fiber's pooled identities are released from its frame
   chain (emo_fiber_release_frames), and its stack is discarded whole. */
void emo_raise(emo_value v) {
  if (emo_current == NULL || emo_current->pid == emo_root_pid) {
    emo_str s = emo_to_string_dyn(v);
    fprintf(stderr, "uncaught exception: %.*s\n", (int)s.len, s.bytes);
    exit(1);
  }
  emo_process_halt_current();
}

/* ---- The send snapshot (T12.4) ----

   A message crosses a process boundary by copy, never by reference: the
   receiver must not observe a write the sender makes after the send.
   The rule is the interpreter's `snapshot` (emo_eval.ml), over the kinds
   this runtime has — immutable data and identity-bearing values pass
   through, everything mutable is rebuilt. An aggregate's constructor
   retains what it stores, so a copy releases its own claim on a child
   once the child is stored; a cell built here directly needs no such
   step, the child's claim simply becomes the cell's. */

typedef struct emo_copy_memo {
  emo_value orig;
  emo_value copy;
  struct emo_copy_memo *next;
} emo_copy_memo;

static emo_value emo_deep_copy_rec(emo_value v, emo_copy_memo **memo) {
  if (v == 0) return v; /* the absent word, which every helper lets by */
  if (emo_cell_kind(v) == EMO_INSTANCE) {
    for (emo_copy_memo *m = *memo; m != NULL; m = m->next)
      if (m->orig == v) return emo_retain(m->copy);
  }
  switch (emo_cell_kind(v)) {
  case EMO_BOX: {
    emo_value inner = emo_deep_copy_rec((emo_value)*emo_payload(v), memo);
    emo_value copy = emo_box_new(inner);
    emo_release(inner);
    return copy;
  }
  case EMO_ATOMIC:
    /* the one declared exception (CHECK.md, the atomic memory model):
       the copy is the handle to the same cell */
    return emo_retain(v);
  case EMO_BYTES: {
    /* [header][len][bytes...] */
    int64_t len = (int64_t)emo_payload(v)[0];
    emo_value copy = emo_bytes_new(len);
    memcpy(emo_payload(copy) + 1, emo_payload(v) + 1, (size_t)len);
    return copy;
  }
  case EMO_TUPLE: {
    /* [header][arity][elements...] */
    uintptr_t *p = emo_payload(v);
    int64_t arity = (int64_t)p[0];
    emo_value copy = emo_cell_new(EMO_TUPLE, arity + 1);
    uintptr_t *q = emo_payload(copy);
    q[0] = (uintptr_t)arity;
    for (int64_t i = 0; i < arity; i++)
      q[i + 1] = emo_deep_copy_rec((emo_value)p[i + 1], memo);
    return copy;
  }
  case EMO_ARRAY: {
    /* [header][len][elements...] */
    uintptr_t *p = emo_payload(v);
    int64_t len = (int64_t)p[0];
    emo_value copy = emo_cell_new(EMO_ARRAY, len + 1);
    uintptr_t *q = emo_payload(copy);
    q[0] = (uintptr_t)len;
    for (int64_t i = 0; i < len; i++)
      q[i + 1] = emo_deep_copy_rec((emo_value)p[i + 1], memo);
    return copy;
  }
  case EMO_LIST: {
    emo_list *src = emo_list_of(v);
    emo_list *l = emo_owned_alloc(sizeof(emo_list));
    l->head = NULL;
    l->tail = NULL;
    l->size = 0;
    for (emo_list_node *n = src->head; n != NULL; n = n->next) {
      emo_list_node *node = emo_owned_alloc(sizeof(emo_list_node));
      node->v = emo_deep_copy_rec(n->v, memo); /* the node holds the copy's claim */
      node->prev = l->tail;
      node->next = NULL;
      if (l->tail != NULL)
        l->tail->next = node;
      else
        l->head = node;
      l->tail = node;
      l->size++;
    }
    return emo_box_kind(EMO_LIST, (int64_t)(uintptr_t)l);
  }
  case EMO_BUILDER: {
    emo_value copy = emo_builder_new();
    uintptr_t *p = emo_builder_words(v);
    for (int64_t i = 0; i < (int64_t)p[0]; i++) {
      /* the store takes the copy's own claim */
      emo_builder_store(copy, emo_deep_copy_rec(((emo_value *)p[2])[i], memo));
    }
    return copy;
  }
  case EMO_MAP: {
    /* Entries never move in the append-only entry array, so index order
       is insertion order — copying in that order preserves it. */
    emo_value copy = emo_map_new(0, NULL);
    uintptr_t *p = emo_payload(v);
    emo_map_entry *entries = (emo_map_entry *)p[2];
    for (int64_t i = 0; i < (int64_t)p[1]; i++) {
      if (entries[i].key == 0) continue; /* a removed entry */
      emo_value value = emo_deep_copy_rec(entries[i].value, memo);
      emo_map_insert(copy, entries[i].key, value);
      emo_release(value);
    }
    return copy;
  }
  case EMO_INSTANCE: {
    /* the struct or class is rebuilt, the fields are copied; the memo
       keeps class identity sharing and closes cycles (the interpreter's
       snapshot rule) */
    const emo_vtable *vt = (const emo_vtable *)*emo_payload(v);
    emo_value copy = emo_instance_new(vt, vt->field_count);
    emo_copy_memo *entry = (emo_copy_memo *)malloc(sizeof *entry);
    entry->orig = v;
    entry->copy = copy;
    entry->next = *memo;
    *memo = entry;
    for (int64_t i = 0; i < vt->field_count; i++)
      /* a fresh instance cell is zeroed, so its fields read as 0 and the
         store takes the child's own claim without a barrier */
      emo_payload(copy)[i + 1] =
          emo_deep_copy_rec((emo_value)emo_payload(v)[i + 1], memo);
    return copy;
  }
  default:
    /* Int64, Float64, String, Enum, Closure, Pid, socket handles:
       immutable data, or an identity the boundary deliberately shares
       (the interpreter's `| v -> v`). Since the value families refcount, sharing takes a
       claim — the copy's parent owns this word's shared reference and
       releases it when the copy dies; a bare pass-through would leave
       the mailbox holding the sender's claim, freed when the send
       statement drains. */
    return emo_retain(v);
  }
}

static emo_value emo_deep_copy(emo_value v) {
  emo_copy_memo *memo = NULL;
  emo_value copy = emo_deep_copy_rec(v, &memo);
  while (memo != NULL) {
    emo_copy_memo *next = memo->next;
    free(memo);
    memo = next;
  }
  return copy;
}

void emo_process_send(int64_t pid, emo_value message) {
  emo_process *target = NULL;
  for (emo_process *p = emo_process_table; p; p = p->next_table) {
    if (p->pid == pid) {
      target = p;
      break;
    }
  }
  if (target == NULL || target->finished) {
    fprintf(stderr,
            "runtime error: <- to a pid that has exited (%lld, from %lld)\n",
            (long long)pid, (long long)emo_current->pid);
    exit(70);
  }
  emo_msg *m = malloc(sizeof(emo_msg));
  if (m == NULL) abort();
  m->next = NULL;
  m->v = emo_deep_copy(message); /* the mailbox owns the snapshot (T12.4) */
  if (target->inbox_tail == NULL) target->inbox_head = m;
  else target->inbox_tail->next = m;
  target->inbox_tail = m;
  if (getenv("EMO_TRACE"))
    fprintf(stderr, "[trace] send %lld -> %lld\n",
            (long long)emo_current->pid, (long long)pid);
  if (target->blocked) {
    /* A sleeper stays parked: the deadline is the sleep's contract, and
       a message queues in the mailbox for the wake. A process parked on
       its mailbox (or, historically, on an fd) wakes on the send. */
    if (target->wait_until == 0) {
      target->blocked = 0;
      emo_runq_push(target);
    }
  }
  /* Sending yields the sender's slice: the sender re-joins the run
     queue at the tail (emo_sched_det's Continue policy), so a
     process firing a million sends never starves its peers. */
  emo_runq_push(emo_current);
  emo_yield_to_sched();
}

void emo_process_park_current(void) {
  if (getenv("EMO_TRACE"))
    fprintf(stderr, "[trace] park %lld\n", (long long)emo_current->pid);
  emo_current->wait_fd = -1;
  emo_current->blocked = 1;
  swapcontext(&emo_current->ctx, &emo_sched_ctx);
}

bool emo_mailbox_empty(void) { return emo_current->inbox_head == NULL; }

void *emo_mailbox_first(void) { return emo_current->inbox_head; }

void *emo_mailbox_next(void *m) { return ((emo_msg *)m)->next; }

emo_value emo_msg_value(void *m) { return ((emo_msg *)m)->v; }

void emo_mailbox_take_current(void *m) {
  emo_msg *dead = (emo_msg *)m;
  emo_msg **p = &emo_current->inbox_head;
  while (*p != NULL && *p != dead) p = &(*p)->next;
  if (*p == NULL) return;
  *p = dead->next;
  if (emo_current->inbox_tail == dead) {
    emo_msg *n = emo_current->inbox_head;
    if (n == NULL) emo_current->inbox_tail = NULL;
    else {
      while (n->next != NULL) n = n->next;
      emo_current->inbox_tail = n;
    }
  }
  emo_release(dead->v); /* the mailbox drops its claim on the snapshot */
  free(dead);
}

/* ---- the time package: the clock doors and the sleep park ---- */

int64_t emo_time_now_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_REALTIME, &ts);
  return (int64_t)ts.tv_sec * 1000 + (int64_t)ts.tv_nsec / 1000000;
}

int64_t emo_time_mono_ns(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000000000 + (int64_t)ts.tv_nsec;
}

static int64_t emo_time_mono_ms(void) { return emo_time_mono_ns() / 1000000; }

/* ---- the scheduler ---- */

void emo_scheduler_run(void) {
  for (;;) {
    emo_process *p = emo_runq_pop();
    if (p == NULL) {
      /* No runnable work: wake the sleepers whose deadline has passed,
         then poll the io-waiters toward the nearest sleep deadline;
         mailbox-parked fibers can only be woken by a send, so with no
         io-waiter ready, no sleeper due, and nothing runnable, any
         remainder is deadlocked. */
      int64_t now = emo_time_mono_ms();
      int64_t nearest = 0;
      int woke_sleeper = 0;
      for (emo_process *q = emo_process_table; q; q = q->next_table)
        if (!q->finished && q->blocked && q->wait_until > 0) {
          if (q->wait_until <= now) {
            q->wait_until = 0;
            q->blocked = 0;
            emo_runq_push(q);
            woke_sleeper = 1;
          } else if (nearest == 0 || q->wait_until < nearest) {
            nearest = q->wait_until;
          }
        }
      if (woke_sleeper) continue;
      struct pollfd fds[64];
      emo_process *waiters[64];
      int n = 0;
      for (emo_process *q = emo_process_table; q && n < 64; q = q->next_table)
        if (!q->finished && q->blocked && q->wait_fd >= 0) {
          fds[n].fd = (int)q->wait_fd;
          fds[n].events = q->wait_write ? POLLOUT : POLLIN;
          fds[n].revents = 0;
          waiters[n] = q;
          n++;
        }
      if (n > 0) {
        poll(fds, (nfds_t)n, 100);
        int woke = 0;
        for (int i = 0; i < n; i++) {
          int want = waiters[i]->wait_write
                         ? (POLLOUT | POLLERR | POLLHUP)
                         : (POLLIN | POLLERR | POLLHUP);
          if (fds[i].revents & want) {
            waiters[i]->blocked = 0;
            waiters[i]->wait_fd = -1;
            emo_runq_push(waiters[i]);
            woke = 1;
          }
        }
        if (woke) continue;
        /* io-waiters exist: keep polling (their readiness can still
           arrive from outside the process) */
        continue;
      }
      if (nearest > 0) {
        /* Sleepers only: wait toward the nearest deadline; the next
           iteration fires what is due. */
        int64_t remaining = nearest - emo_time_mono_ms();
        if (remaining > 1000) remaining = 1000;
        poll(NULL, 0, (int)(remaining < 0 ? 0 : remaining));
        continue;
      }
      int deadlocked = 0;
      for (emo_process *q = emo_process_table; q; q = q->next_table)
        if (!q->finished) deadlocked++;
      if (deadlocked > 0) {
        fprintf(stderr,
                "runtime error: all %d waiting processes are blocked; no "
                "message will ever arrive\n",
                deadlocked);
        exit(70);
      }
      return;
    }
    emo_current = p;
    if (getenv("EMO_TRACE"))
      fprintf(stderr, "[trace] dispatch %lld\n", (long long)p->pid);
    if (swapcontext(&emo_sched_ctx, &p->ctx) != 0) {
      /* The platform has no context switch (the EmoOS C library's
         ucontext is a stub): the root runs on the stack the C entry was
         handed. Its body exits the program; a return here is the end. */
      p->entry();
      p->finished = 1;
      emo_current = NULL;
      return;
    }
    emo_current = NULL;
    if (p->finished && p->pid == emo_root_pid) {
      /* the entry process ended: the program is over (a long-running
         server spawned from it does not keep it alive) */
      return;
    }
    if (p->finished && p->stack != NULL) {
      if (getenv("EMO_TRACE"))
        fprintf(stderr, "[trace] reap %lld\n", (long long)p->pid);
      emo_proc_stack_free(p->stack, EMO_PROC_STACK_SIZE);
      p->stack = NULL;
    }
  }
}

/* Pids in the dynamic world. */
emo_value emo_box_pid(int64_t pid) {
  emo_value v = emo_cell_new(EMO_PID, 1);
  *emo_payload(v) = (uintptr_t)pid;
  return v;
}

int64_t emo_unbox_pid(emo_value v) {
  v = emo_expect_kind(v, EMO_PID);
  return (int64_t)*emo_payload(v);
}

/* ---- Hosted IO ---- */

static emo_str emo_str_from_parts(const char *p, int64_t n) {
  char *buf = emo_alloc(n);
  memcpy(buf, p, (size_t)n);
  emo_str s = {n, buf};
  return s;
}

/* The data-driven os failures are values: the call answers
   (R.ok, value) or (R.error, reason) — the reason the same text the
   raise carried. */
static emo_value emo_os_pair(const char *member, emo_value v) {
  emo_value elems[2];
  elems[0] = emo_enum_new("R", member);
  elems[1] = v;
  return emo_tuple_new(2, elems);
}

static emo_value emo_os_ok(emo_value v) { return emo_os_pair("ok", v); }

static emo_value emo_os_fail(const char *what, const char *arg) {
  char buf[512];
  if (arg[0] == 0)
    snprintf(buf, sizeof buf, "os: %s: %s", what, strerror(errno));
  else
    snprintf(buf, sizeof buf, "os: %s %s: %s", what, arg, strerror(errno));
  return emo_os_pair("error", emo_box_str(emo_str_from_cstr(buf)));
}

/* The rand package's entropy source: getentropy — the portable door on
   macOS and glibc/musl alike, at most 256 bytes a call, so the loop
   fills any count. A failed source is the (R.error, reason) value
   under the package's prefix; the Bytes cell carries the answer,
   because a String cannot hold raw bytes on every target. */
static emo_value emo_rand_fail(void) {
  char buf[512];
  snprintf(buf, sizeof buf, "rand: getentropy: %s", strerror(errno));
  return emo_os_pair("error", emo_box_str(emo_str_from_cstr(buf)));
}

emo_value emo_rand_bytes(int64_t n) {
  if (n < 0) n = 0;
  emo_value v = emo_bytes_new(n);
  uintptr_t *p = emo_payload(v);
  unsigned char *buf = (unsigned char *)(p + 1);
  size_t got = 0;
  while (got < (size_t)n) {
    size_t want = (size_t)n - got;
    if (want > 256) want = 256;
    if (getentropy(buf + got, want) != 0) return emo_rand_fail();
    got += want;
  }
  return emo_os_ok(v);
}

emo_value emo_file_read(emo_str path) {
  char *clean = emo_cstr_owned(path);
  FILE *f = fopen(clean, "rb");
  if (f == NULL) {
    char why[512];
    snprintf(why, sizeof why, "file: cannot read %s: %s", clean,
             strerror(errno));
    free(clean);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  }
  fseek(f, 0, SEEK_END);
  long n = ftell(f);
  fseek(f, 0, SEEK_SET);
  char *buf = malloc(n > 0 ? (size_t)n : 1);
  if (buf == NULL) abort();
  size_t got = fread(buf, 1, (size_t)n, f);
  fclose(f);
  free(clean);
  if ((long)got != n) {
    free(buf);
    return emo_os_pair(
        "error",
        emo_box_str(emo_str_concat(
            emo_str_from_cstr("file: cannot read "),
            emo_str_concat(path, emo_str_from_cstr(": short read")))));
  }
  emo_value out = emo_box_str((emo_str){(int64_t)n, buf});
  free(buf);
  return emo_os_pair("ok", out);
}

emo_value emo_file_write(emo_str path, emo_str contents) {
  char *clean = emo_cstr_owned(path);
  FILE *f = fopen(clean, "wb");
  if (f == NULL) {
    char why[512];
    snprintf(why, sizeof why, "file: cannot write %s: %s", clean,
             strerror(errno));
    free(clean);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  }
  size_t put = fwrite(contents.bytes, 1, (size_t)contents.len, f);
  fclose(f);
  free(clean);
  if ((int64_t)put != contents.len)
    return emo_os_pair(
        "error",
        emo_box_str(emo_str_concat(
            emo_str_from_cstr("file: cannot write "),
            emo_str_concat(path, emo_str_from_cstr(": short write")))));
  return emo_os_pair("ok", emo_box_i64((int64_t)contents.len));
}

/* ---- TCP ---- */

static void emo_net_fatal(const char *what, const char *detail) {
  fprintf(stderr, "uncaught exception: %s (%s)\n", what, detail);
  exit(70);
}

/* The cooperative scheduler needs EAGAIN on would-block reads, so
   every socket is non-blocking; fibers park on readability and the
   scheduler polls. */
static void emo_net_nonblock(int fd) {
  int flags = fcntl(fd, F_GETFL, 0);
  if (flags >= 0) fcntl(fd, F_SETFL, flags | O_NONBLOCK);
}

/* Wait until fd is readable: park the current fiber; the scheduler
   polls parked descriptors while the run queue is empty. */
void emo_net_wait_readable(int64_t fd) {
  emo_current->wait_fd = fd;
  emo_current->wait_write = 0;
  emo_current->blocked = 1;
  emo_current->wait_until = 0;
  swapcontext(&emo_current->ctx, &emo_sched_ctx);
}

/* Wait until fd is writable: the TLS handshake's WANT_WRITE park; the
   scheduler polls writability the same way. */
void emo_net_wait_writable(int64_t fd) {
  emo_current->wait_fd = fd;
  emo_current->wait_write = 1;
  emo_current->blocked = 1;
  emo_current->wait_until = 0;
  swapcontext(&emo_current->ctx, &emo_sched_ctx);
}

/* The deadline-aware parks: the process carries the deadline in
   [wait_until], the field the sleeper scan already fires — a readiness
   wake re-runs the read (data wins), a deadline wake resumes into the
   caller's own recheck (still not ready, deadline past → the refusal),
   and re-parking re-arms it. 0 means no deadline. */
void emo_net_wait_readable_until(int64_t fd, int64_t deadline_ms) {
  emo_current->wait_fd = fd;
  emo_current->wait_write = 0;
  emo_current->blocked = 1;
  emo_current->wait_until = deadline_ms;
  swapcontext(&emo_current->ctx, &emo_sched_ctx);
}

void emo_net_wait_writable_until(int64_t fd, int64_t deadline_ms) {
  emo_current->wait_fd = fd;
  emo_current->wait_write = 1;
  emo_current->blocked = 1;
  emo_current->wait_until = deadline_ms;
  swapcontext(&emo_current->ctx, &emo_sched_ctx);
}

/* Park the current fiber until an absolute monotonic deadline, with no
   fd readiness involved: the short retry sleep a pending unix connect
   uses while the listener's queue is full (Linux reports an unconnected
   AF_UNIX socket writable, so writability is no readiness signal). */
static void emo_net_park_until(int64_t wait_until_ms) {
  emo_current->wait_fd = -1;
  emo_current->wait_write = 0;
  emo_current->blocked = 1;
  emo_current->wait_until = wait_until_ms;
  swapcontext(&emo_current->ctx, &emo_sched_ctx);
}

/* ---- the connection metadata ----

   The timeout each conn or listener rides (seconds, 0.0 waits
   indefinitely) and the peer text its refusals name. `set_timeout`
   records them here: every socket is non-blocking — the scheduler
   parks on EAGAIN — so the socket option SO_RCVTIMEO this used to set
   never fired once; the deadline lives where the parking is. The desc
   is the interpreter's own conn text — the connect's host:port as
   written, the accepted client's sockaddr, the listener's bound name —
   so a c timeout refusal is byte-identical with the interpreter's. */

struct emo_net_meta {
  int64_t fd;
  double timeout;
  int unix_listener;
  char *desc;
  /* The bytes a timed-out read consumed before the deadline answered:
     the interpreter's connection buffer keeps them for the next read on
     the same conn, and so does this. Appended at the timeout, drained
     first by every read. */
  char *pending;
  int64_t pending_len;
  struct emo_net_meta *next;
};
static struct emo_net_meta *emo_net_meta_slots;

static int64_t emo_net_monotonic_ms(void);

static struct emo_net_meta *emo_net_meta_of(int64_t fd) {
  for (struct emo_net_meta *m = emo_net_meta_slots; m != NULL; m = m->next)
    if (m->fd == fd) return m;
  return NULL;
}

/* Appends [len] bytes to the conn's pending buffer. */
static void emo_net_pending_store(int64_t fd, const char *src, int64_t len) {
  if (len <= 0) return;
  struct emo_net_meta *m = emo_net_meta_of(fd);
  if (m == NULL) return;
  char *grown = realloc(m->pending, (size_t)(m->pending_len + len));
  if (grown == NULL) abort();
  m->pending = grown;
  memcpy(m->pending + m->pending_len, src, (size_t)len);
  m->pending_len += len;
}

/* Drains the whole pending buffer into [*buf], growing [*cap] as
   needed; answers the byte count (0 when nothing is pending). */
static int64_t emo_net_pending_take_all(int64_t fd, char **buf, size_t *cap) {
  struct emo_net_meta *m = emo_net_meta_of(fd);
  if (m == NULL || m->pending_len == 0) return 0;
  int64_t taken = m->pending_len;
  if ((size_t)taken > *cap) {
    while ((size_t)taken > *cap) *cap *= 2;
    char *bigger = realloc(*buf, *cap);
    if (bigger == NULL) abort();
    *buf = bigger;
  }
  memcpy(*buf, m->pending, (size_t)taken);
  free(m->pending);
  m->pending = NULL;
  m->pending_len = 0;
  return taken;
}

/* Copies up to [want] bytes out of the pending buffer; the remainder
   stays pending. Answers the byte count taken. */
static int64_t emo_net_pending_take_exact(int64_t fd, char *dst,
                                          int64_t want) {
  struct emo_net_meta *m = emo_net_meta_of(fd);
  if (m == NULL || m->pending_len == 0 || want <= 0) return 0;
  int64_t taken = want < m->pending_len ? want : m->pending_len;
  memcpy(dst, m->pending, (size_t)taken);
  m->pending_len -= taken;
  if (m->pending_len == 0) {
    free(m->pending);
    m->pending = NULL;
  } else {
    memmove(m->pending, m->pending + taken, (size_t)m->pending_len);
  }
  return taken;
}

static void emo_net_meta_register(int64_t fd, double timeout,
                                  const char *desc) {
  struct emo_net_meta *m = emo_net_meta_of(fd);
  if (m != NULL) {
    m->timeout = timeout;
    m->unix_listener = 0;
    if (desc != NULL) {
      free(m->desc);
      m->desc = strdup(desc);
      if (m->desc == NULL) abort();
    }
    /* The fd number was reused by a new connection: anything a timed-out
       read on the previous connection stashed must not leak into this
       one's reads. */
    free(m->pending);
    m->pending = NULL;
    m->pending_len = 0;
    return;
  }
  m = malloc(sizeof *m);
  if (m == NULL) abort();
  m->fd = fd;
  m->timeout = timeout;
  m->unix_listener = 0;
  if (desc != NULL) {
    m->desc = strdup(desc);
    if (m->desc == NULL) abort();
  } else {
    m->desc = NULL;
  }
  /* malloc hands back recycled bytes: start zero-length, never the
     previous chunk's. An uninitialized pending_len reads as garbage, and
     the connection's first read_line grows its buffer to that size —
     glibc's tcache makes this fatal on Linux, while macOS's allocator
     happened to answer zeroed pages. */
  m->pending = NULL;
  m->pending_len = 0;
  m->next = emo_net_meta_slots;
  emo_net_meta_slots = m;
}

static void emo_net_meta_mark_unix_listener(int64_t fd) {
  struct emo_net_meta *m = emo_net_meta_of(fd);
  if (m != NULL) m->unix_listener = 1;
}

/* The handle's desc for the read/write refusals, the interpreter's own
   text ("cannot read on <desc>: ..."). The meta entries outlive their
   fd's close on purpose — a fiber parked on the fd when another process
   closes it wakes and names its peer from here — and the register
   replaces them by fd, so the table is bounded by the fd pool's size,
   never by the conns the process churned. */
static const char *emo_net_meta_desc_or(int64_t fd, const char *fallback) {
  struct emo_net_meta *m = emo_net_meta_of(fd);
  return (m != NULL && m->desc != NULL) ? m->desc : fallback;
}

/* The deadline this handle's reads park toward: 0 waits indefinitely,
   else the absolute monotonic ms the operation started against. */
static int64_t emo_net_deadline_ms(int64_t fd, int64_t started_ms) {
  struct emo_net_meta *m = emo_net_meta_of(fd);
  double t = m != NULL ? m->timeout : 0.0;
  return t > 0.0 ? started_ms + (int64_t)(t * 1000.0) : 0;
}

/* The timeout refusal, the interpreter's own text. */
static emo_value emo_net_timeout_error(const char *what, int64_t fd) {
  struct emo_net_meta *m = emo_net_meta_of(fd);
  const char *desc =
      (m != NULL && m->desc != NULL) ? m->desc : "the connection";
  char text[512];
  snprintf(text, sizeof text, "timed out %s %s", what, desc);
  return emo_os_pair("error", emo_box_str(emo_str_from_cstr(text)));
}

/* The data-driven net failures are values, like the os ones above: the
   call answers (R.ok, fd) or (R.error, reason) — the reason the same
   text the fatal print carried. */

/* The IPv4 address list getaddrinfo answers, or NULL with [why] set:
   the one place the runtime touches the resolver, so a name means the
   same thing to connect and listen. */
static struct addrinfo *emo_net_resolve(const char *h, int64_t port,
                                        int flags, char *why, size_t whyn) {
  char service[16];
  snprintf(service, sizeof service, "%d", (int)port);
  struct addrinfo hints;
  memset(&hints, 0, sizeof hints);
  hints.ai_family = AF_INET;
  hints.ai_socktype = SOCK_STREAM;
  hints.ai_flags = flags;
  struct addrinfo *res = NULL;
  if (getaddrinfo(h, service, &hints, &res) != 0 || res == NULL) {
    snprintf(why, whyn, "cannot resolve host `%s`", h);
    if (res != NULL) freeaddrinfo(res);
    return NULL;
  }
  return res;
}

/* The TCP listen shared by the plain and TLS listeners: resolve,
   socket, bind, listen, nonblocking. Returns the fd or -1 with the
   refusal in [why] — the text the plain listen has always printed. */
static int emo_net_listen_fd(emo_str host, int64_t port, char *why,
                             size_t whyn) {
  char *h = emo_cstr_owned(host);
  struct addrinfo *res = emo_net_resolve(h, port, AI_PASSIVE, why, whyn);
  if (res == NULL) {
    free(h);
    return -1;
  }
  int fd = socket(res->ai_family, res->ai_socktype, res->ai_protocol);
  if (fd < 0) {
    snprintf(why, whyn, "listen failed");
    freeaddrinfo(res);
    free(h);
    return -1;
  }
  int one = 1;
  setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &one, sizeof one);
  if (bind(fd, res->ai_addr, res->ai_addrlen) < 0 || listen(fd, 16) < 0) {
    snprintf(why, whyn, "cannot listen on %s:%d: %s", h, (int)port,
             strerror(errno));
    close(fd);
    freeaddrinfo(res);
    free(h);
    return -1;
  }
  freeaddrinfo(res);
  free(h);
  emo_net_nonblock(fd);
  return fd;
}

static void emo_net_register_listener_desc(int64_t fd, emo_str host,
                                           int64_t port) {
  /* The listener's desc is the interpreter's: the host as written, the
     bound port answering — port 0 resolves through getsockname. */
  struct sockaddr_in addr;
  socklen_t len = sizeof addr;
  char desc[128];
  if (getsockname((int)fd, (struct sockaddr *)&addr, &len) == 0)
    snprintf(desc, sizeof desc, "%s:%d", emo_str_cstr(host),
             (int)ntohs(addr.sin_port));
  else
    snprintf(desc, sizeof desc, "%s:%d", emo_str_cstr(host), (int)port);
  emo_net_meta_register(fd, 0.0, desc);
}

emo_value emo_net_listen(emo_str host, int64_t port) {
  char why[512];
  int fd = emo_net_listen_fd(host, port, why, sizeof why);
  if (fd < 0) return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  emo_net_register_listener_desc(fd, host, port);
  return emo_os_pair("ok", emo_box_tcp_listener(fd));
}

int64_t emo_net_port(int64_t listener) {
  struct emo_net_meta *m = emo_net_meta_of(listener);
  if (m != NULL && m->unix_listener) {
    char message[512];
    snprintf(message, sizeof message,
             "a unix-domain listener (%s) has no port",
             m->desc != NULL ? m->desc : "unix socket");
    emo_fatal(message);
  }
  struct sockaddr_in addr;
  socklen_t len = sizeof addr;
  if (getsockname((int)listener, (struct sockaddr *)&addr, &len) < 0)
    emo_net_fatal("port failed", strerror(errno));
  return ntohs(addr.sin_port);
}

/* The raw accept shared by both planes: parks on readability toward
   the listener's own deadline (0 waits indefinitely) until a connection
   arrives, and hands the client's sockaddr back for the desc table.
   Returns the fd or -1 with the refusal in [why]. */
static int emo_net_accept_fd(int64_t listener, char *why, size_t whyn,
                             struct sockaddr_storage *client,
                             socklen_t *client_len) {
  int64_t started_ms = emo_net_monotonic_ms();
  int64_t deadline_ms = emo_net_deadline_ms(listener, started_ms);
  for (;;) {
    int fd = accept((int)listener, (struct sockaddr *)client, client_len);
    if (fd >= 0) {
      emo_net_nonblock(fd);
      return fd;
    }
    if (errno == EAGAIN || errno == EWOULDBLOCK) {
      if (deadline_ms > 0 && emo_net_monotonic_ms() >= deadline_ms) {
        /* The interpreter's own accept text, against the listener's
           bound name. */
        struct emo_net_meta *m = emo_net_meta_of(listener);
        const char *desc =
            (m != NULL && m->desc != NULL) ? m->desc : "the listener";
        snprintf(why, whyn, "timed out waiting to accept on %s", desc);
        return -1;
      }
      emo_net_wait_readable_until(listener, deadline_ms);
      continue;
    }
    snprintf(why, whyn, "cannot accept: %s", strerror(errno));
    return -1;
  }
}

/* The accepted client's desc, the interpreter's describe_sockaddr: the
   dotted quad and port, or the unix socket's bound path whole. */
static void emo_net_client_desc(const struct sockaddr_storage *client,
                                socklen_t len, char *desc, size_t descn) {
  if (client->ss_family == AF_UNIX) {
    const struct sockaddr_un *u = (const struct sockaddr_un *)client;
    size_t pathlen = len > offsetof(struct sockaddr_un, sun_path)
                         ? len - offsetof(struct sockaddr_un, sun_path)
                         : 0;
    if (pathlen >= descn) pathlen = descn - 1;
    snprintf(desc, descn, "unix socket %.*s", (int)pathlen, u->sun_path);
    return;
  }
  char host[64];
  if (getnameinfo((const struct sockaddr *)client, len, host, sizeof host,
                  NULL, 0, NI_NUMERICHOST) == 0) {
    int port = 0;
    if (client->ss_family == AF_INET) {
      const struct sockaddr_in *in4 = (const struct sockaddr_in *)client;
      port = (int)ntohs(in4->sin_port);
    } else {
      const struct sockaddr_in6 *in6 = (const struct sockaddr_in6 *)client;
      port = (int)ntohs(in6->sin6_port);
    }
    snprintf(desc, descn, "%s:%d", host, port);
    return;
  }
  snprintf(desc, descn, "the client");
}

/* The TLS listeners' hooks, defined with the fence below: the
   listener's registered context, and the accepting handshake. */
#ifdef EMO_HAS_TLS
typedef struct ssl_ctx_st SSL_CTX;
static SSL_CTX *emo_tls_listener_ctx(int64_t listener);
static emo_value emo_net_accept_tls(int64_t listener, SSL_CTX *lctx);
#endif

emo_value emo_net_accept(int64_t listener) {
#ifdef EMO_HAS_TLS
  SSL_CTX *lctx = emo_tls_listener_ctx(listener);
  if (lctx != NULL) return emo_net_accept_tls(listener, lctx);
#endif
  char why[512];
  struct sockaddr_storage client;
  socklen_t client_len = sizeof client;
  int fd = emo_net_accept_fd(listener, why, sizeof why,
                             (struct sockaddr_storage *)&client, &client_len);
  if (fd < 0) return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  char desc[128];
  emo_net_client_desc(&client, client_len, desc, sizeof desc);
  emo_net_meta_register(fd, 0.0, desc);
  return emo_os_pair("ok", emo_box_tcp_conn(fd));
}

static int64_t emo_net_monotonic_ms(void) {
  struct timespec ts;
  clock_gettime(CLOCK_MONOTONIC, &ts);
  return (int64_t)ts.tv_sec * 1000 + (int64_t)ts.tv_nsec / 1000000;
}

/* The TCP leg shared by the plain and TLS connects: resolve, then race
   the candidate addresses — the first starts at once, the next every
   250ms while nothing has connected, and a refused attempt starts the
   next immediately (RFC 8305's happy eyeballs; the resolver here is
   IPv4-only, so the candidates share a family). The first socket to
   connect wins; the rest close. The timeout bounds the whole race and
   is set on the winning fd for the reads that follow. Returns the fd,
   or -1 with the refusal in [why] — the same text the plain connect has
   always printed. */
static int emo_net_connect_fd(emo_str host, int64_t port, double timeout,
                              char *why, size_t whyn) {
  char *h = emo_cstr_owned(host);
  struct addrinfo *res = emo_net_resolve(h, port, 0, why, whyn);
  if (res == NULL) {
    free(h);
    return -1;
  }
  struct addrinfo *cand[16];
  int ncand = 0;
  for (struct addrinfo *ai = res; ai != NULL && ncand < 16; ai = ai->ai_next)
    cand[ncand++] = ai;
  int fds[16];
  for (int i = 0; i < ncand; i++) fds[i] = -1;
  int started = 0;
  int active = 0;
  int last_err = 0;
  int winner = -1;
  int64_t start_next_at = emo_net_monotonic_ms();
  int64_t deadline_ms =
      timeout > 0.0 ? start_next_at + (int64_t)(timeout * 1000.0) : 0;
  while (winner < 0) {
    int64_t now = emo_net_monotonic_ms();
    if (started < ncand && now >= start_next_at) {
      int i = started++;
      int fd = socket(cand[i]->ai_family, cand[i]->ai_socktype,
                      cand[i]->ai_protocol);
      if (fd < 0) {
        last_err = errno;
      } else {
        int flags = fcntl(fd, F_GETFL, 0);
        fcntl(fd, F_SETFL, flags | O_NONBLOCK);
        if (connect(fd, cand[i]->ai_addr, cand[i]->ai_addrlen) == 0) {
          fds[i] = fd;
          winner = i;
        } else if (errno == EINPROGRESS || errno == EWOULDBLOCK) {
          fds[i] = fd;
          active++;
        } else {
          last_err = errno;
          close(fd);
        }
      }
      start_next_at = now + 250;
      if (winner >= 0) break;
      continue;
    }
    if (active == 0 && started >= ncand) break;
    int wait_ms = 250;
    if (started < ncand) {
      int64_t left = start_next_at - now;
      if (left < wait_ms) wait_ms = (int)left;
    }
    if (wait_ms < 0) wait_ms = 0;
    if (deadline_ms > 0) {
      int64_t left = deadline_ms - now;
      if (left < 0) left = 0;
      if (left < wait_ms) wait_ms = (int)left;
    }
    struct pollfd pfds[16];
    int idx[16];
    int n = 0;
    for (int i = 0; i < ncand; i++)
      if (fds[i] >= 0) {
        pfds[n].fd = fds[i];
        pfds[n].events = POLLOUT;
        pfds[n].revents = 0;
        idx[n] = i;
        n++;
      }
    if (n > 0) {
      int pr = poll(pfds, (nfds_t)n, wait_ms);
      if (pr < 0) {
        if (errno == EINTR) continue;
        break;
      }
      for (int k = 0; k < n && winner < 0; k++) {
        if (!(pfds[k].revents & (POLLOUT | POLLERR | POLLHUP))) continue;
        int i = idx[k];
        int err = 0;
        socklen_t elen = sizeof err;
        getsockopt(fds[i], SOL_SOCKET, SO_ERROR, &err, &elen);
        if (err == 0) {
          winner = i;
        } else {
          last_err = err;
          close(fds[i]);
          fds[i] = -1;
          active--;
          /* A refusal opens the next candidate at once. */
          start_next_at = emo_net_monotonic_ms();
        }
      }
    } else if (wait_ms > 0) {
      struct timespec pause;
      pause.tv_sec = wait_ms / 1000;
      pause.tv_nsec = (long)(wait_ms % 1000) * 1000000L;
      nanosleep(&pause, NULL);
    }
    if (winner < 0 && deadline_ms > 0 &&
        emo_net_monotonic_ms() >= deadline_ms) {
      for (int i = 0; i < ncand; i++)
        if (fds[i] >= 0) {
          close(fds[i]);
          fds[i] = -1;
        }
      snprintf(why, whyn, "timed out after %gs connecting to %s:%d", timeout, h,
               (int)port);
      freeaddrinfo(res);
      free(h);
      return -1;
    }
  }
  for (int i = 0; i < ncand; i++)
    if (fds[i] >= 0 && i != winner) close(fds[i]);
  int fd = winner >= 0 ? fds[winner] : -1;
  freeaddrinfo(res);
  if (fd < 0) {
    if (last_err == ECONNREFUSED)
      snprintf(why, whyn, "connection refused to %s:%d", h, (int)port);
    else if (last_err != 0)
      snprintf(why, whyn, "cannot connect to %s:%d: %s", h, (int)port,
               strerror(last_err));
    else
      snprintf(why, whyn, "cannot connect to %s:%d", h, (int)port);
    free(h);
    return -1;
  }
  /* The conn's desc is the interpreter's own: the host as written and
     the port. The connect's timeout bounds the connect only — reads
     wait indefinitely until `set_timeout` says otherwise. */
  char desc[128];
  snprintf(desc, sizeof desc, "%s:%d", h, (int)port);
  free(h);
  emo_net_meta_register(fd, 0.0, desc);
  return fd;
}

emo_value emo_net_env(emo_str name) {
  char *n = emo_cstr_owned(name);
  const char *v = getenv(n);
  if (v == NULL) {
    char buf[512];
    snprintf(buf, sizeof buf, "net: env %s: is not set", n);
    free(n);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(buf)));
  }
  free(n);
  return emo_os_ok(emo_box_str(emo_str_from_cstr(v)));
}

emo_value emo_net_connect(emo_str host, int64_t port, double timeout) {
  char why[512];
  int fd = emo_net_connect_fd(host, port, timeout, why, sizeof why);
  if (fd < 0) return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  return emo_os_pair("ok", emo_box_tcp_conn(fd));
}

/* ---- the Unix-socket tier ----

   The same boxed-fd shape as TCP: the listener and the connection
   are plain fds, the cooperative parking (wait readable/writable)
   and the read/write/close tier work unchanged. Only the address
   family is new; the refusals carry the interpreter's text. */

static int emo_net_listen_unix_fd(emo_str path, char *why, size_t whyn) {
  char *p = emo_cstr_owned(path);
  struct sockaddr_un addr;
  memset(&addr, 0, sizeof addr);
  addr.sun_family = AF_UNIX;
  if (strlen(p) >= sizeof addr.sun_path) {
    snprintf(why, whyn, "cannot listen on unix socket %s: %s", p,
             strerror(ENAMETOOLONG));
    free(p);
    return -1;
  }
  strncpy(addr.sun_path, p, sizeof addr.sun_path - 1);
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) {
    snprintf(why, whyn, "cannot listen on unix socket %s: %s", p,
             strerror(errno));
    free(p);
    return -1;
  }
  if (bind(fd, (struct sockaddr *)&addr, sizeof addr) < 0) {
    snprintf(why, whyn, "cannot listen on unix socket %s: %s", p,
             strerror(errno));
    close(fd);
    free(p);
    return -1;
  }
  if (listen(fd, 128) < 0) {
    snprintf(why, whyn, "cannot listen on unix socket %s: %s", p,
             strerror(errno));
    close(fd);
    free(p);
    return -1;
  }
  free(p);
  emo_net_nonblock(fd);
  return fd;
}

emo_value emo_net_listen_unix(emo_str path) {
  char why[512];
  int fd = emo_net_listen_unix_fd(path, why, sizeof why);
  if (fd < 0) return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  char desc[512];
  snprintf(desc, sizeof desc, "unix socket %s", emo_str_cstr(path));
  emo_net_meta_register(fd, 0.0, desc);
  emo_net_meta_mark_unix_listener(fd);
  return emo_os_pair("ok", emo_box_tcp_listener(fd));
}

static void emo_net_connect_unix_reason(int err, const char *p, char *why,
                                        size_t whyn) {
  if (err == ECONNREFUSED)
    snprintf(why, whyn, "connection refused to unix socket %s", p);
  else
    snprintf(why, whyn, "cannot connect to unix socket %s: %s", p,
             strerror(err));
}

emo_value emo_net_connect_unix(emo_str path, double timeout) {
  char why[512];
  char *p = emo_cstr_owned(path);
  struct sockaddr_un addr;
  memset(&addr, 0, sizeof addr);
  addr.sun_family = AF_UNIX;
  if (strlen(p) >= sizeof addr.sun_path) {
    emo_net_connect_unix_reason(ENAMETOOLONG, p, why, sizeof why);
    free(p);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  }
  strncpy(addr.sun_path, p, sizeof addr.sun_path - 1);
  int fd = socket(AF_UNIX, SOCK_STREAM, 0);
  if (fd < 0) {
    int err = errno;
    emo_net_connect_unix_reason(err, p, why, sizeof why);
    free(p);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  }
  emo_net_nonblock(fd);
  int64_t deadline_ms =
      timeout > 0.0
          ? emo_net_monotonic_ms() + (int64_t)(timeout * 1000.0)
          : 0;
  int rc = connect(fd, (struct sockaddr *)&addr, sizeof addr);
  int err = rc < 0 ? errno : 0;
  for (;;) {
    if (rc == 0 || err == EISCONN) break;
    if (err != EINPROGRESS && err != EALREADY && err != EWOULDBLOCK &&
        err != EAGAIN) {
      close(fd);
      emo_net_connect_unix_reason(err, p, why, sizeof why);
      free(p);
      return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
    }
    if (deadline_ms > 0 && emo_net_monotonic_ms() >= deadline_ms) {
      close(fd);
      snprintf(why, sizeof why,
               "timed out after %gs connecting to unix socket %s", timeout, p);
      free(p);
      return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
    }
    int64_t wake = emo_net_monotonic_ms() + 20;
    if (deadline_ms > 0 && deadline_ms < wake) wake = deadline_ms;
    emo_net_park_until(wake);
    int se = 0;
    socklen_t slen = sizeof se;
    if (getsockopt(fd, SOL_SOCKET, SO_ERROR, &se, &slen) < 0) se = errno;
    if (se != 0 && se != EINPROGRESS && se != EALREADY && se != EWOULDBLOCK &&
        se != EAGAIN) {
      close(fd);
      emo_net_connect_unix_reason(se, p, why, sizeof why);
      free(p);
      return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
    }
    struct sockaddr_storage peer;
    socklen_t plen = sizeof peer;
    if (getpeername(fd, (struct sockaddr *)&peer, &plen) == 0) break;
    rc = connect(fd, (struct sockaddr *)&addr, sizeof addr);
    err = rc < 0 ? errno : 0;
  }
  /* The conn's desc is the interpreter's ("unix socket <path>"), and
     the connect's own timeout bounds the connect only — reads wait
     indefinitely until `set_timeout` says otherwise. */
  char desc[512];
  snprintf(desc, sizeof desc, "unix socket %s", p);
  free(p);
  emo_net_meta_register(fd, 0.0, desc);
  return emo_os_pair("ok", emo_box_tcp_conn(fd));
}

/* ---- the fd passage and the shm tier (the wayland package's road,
   A18.7) ----

   The wire's fd arguments ride the socket out of band: sendmsg with
   SCM_RIGHTS out, recvmsg with the ancillary data back in. One fd a
   call — the protocols this package speaks carry exactly one — and
   the receiver answers (R, data, fd) with −1 when the read carried
   no name. The shm trio (open, size, write-at) is the pool's whole
   client-side life: create, size, paint — no mmap at the Emo
   surface, the bytes go through pwrite and the compositor reads
   them there. */

emo_value emo_net_sendmsg_fd(int64_t fd, emo_str data, int64_t fd_to_pass) {
  char why[512];
  struct msghdr msg;
  struct iovec iov;
  union {
    struct cmsghdr align;
    unsigned char buf[CMSG_SPACE(sizeof(int))];
  } control;
  memset(&msg, 0, sizeof msg);
  iov.iov_base = (void *)data.bytes;
  iov.iov_len = (size_t)data.len;
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  msg.msg_control = control.buf;
  msg.msg_controllen = sizeof control.buf;
  struct cmsghdr *cmsg = CMSG_FIRSTHDR(&msg);
  cmsg->cmsg_level = SOL_SOCKET;
  cmsg->cmsg_type = SCM_RIGHTS;
  cmsg->cmsg_len = CMSG_LEN(sizeof(int));
  *(int *)CMSG_DATA(cmsg) = (int)fd_to_pass;
  msg.msg_controllen = CMSG_SPACE(sizeof(int));
  for (;;) {
    ssize_t put = sendmsg((int)fd, &msg, 0);
    if (put >= 0) return emo_os_ok(emo_box_i64((int64_t)put));
    if (errno == EAGAIN || errno == EWOULDBLOCK) {
      emo_net_wait_writable(fd);
      continue;
    }
    snprintf(why, sizeof why, "sendmsg failed: %s", strerror(errno));
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  }
}

emo_value emo_net_recvmsg_fd(int64_t fd, int64_t cap) {
  char why[512];
  if (cap <= 0) return emo_os_fail("recvmsg", "capacity");
  char *data_buf = malloc((size_t)cap);
  if (data_buf == NULL) abort();
  struct msghdr msg;
  struct iovec iov;
  union {
    struct cmsghdr align;
    unsigned char buf[CMSG_SPACE(sizeof(int))];
  } control;
  memset(&msg, 0, sizeof msg);
  iov.iov_base = data_buf;
  iov.iov_len = (size_t)cap;
  msg.msg_iov = &iov;
  msg.msg_iovlen = 1;
  msg.msg_control = control.buf;
  msg.msg_controllen = sizeof control.buf;
  int flags = 0;
#ifdef MSG_CMSG_CLOEXEC
  flags = MSG_CMSG_CLOEXEC;
#endif
  for (;;) {
    ssize_t got = recvmsg((int)fd, &msg, flags);
    if (got >= 0) {
      int passed = -1;
      for (struct cmsghdr *c = CMSG_FIRSTHDR(&msg); c != NULL;
           c = CMSG_NXTHDR(&msg, c)) {
        if (c->cmsg_level == SOL_SOCKET && c->cmsg_type == SCM_RIGHTS &&
            c->cmsg_len >= CMSG_LEN(sizeof(int))) {
          memcpy(&passed, CMSG_DATA(c), sizeof(int));
          break;
        }
      }
      emo_value elems[3];
      elems[0] = emo_enum_new("R", "ok");
      elems[1] = emo_box_str((emo_str){(int64_t)got, data_buf});
      elems[2] = emo_box_i64((int64_t)passed);
      free(data_buf);
      return emo_tuple_new(3, elems);
    }
    if (errno == EAGAIN || errno == EWOULDBLOCK) {
      emo_net_wait_readable(fd);
      continue;
    }
    snprintf(why, sizeof why, "recvmsg failed: %s", strerror(errno));
    free(data_buf);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  }
}

emo_value emo_os_shm_open(emo_str name) {
  /* The pool fd: a private regular file at `path`, unlinked at
     birth — seekable and mappable on both platforms, the shape the
     wl_shm pool accepts. POSIX shm_open was the first road and is
     not the portable one: macOS's shm objects refuse read and pwrite
     outright (mmap-only), while the client paints through pwrite and
     the compositor mmaps. The name's whole life is this call: a
     second open of it refuses instead of silently sharing. */
  char *p = emo_cstr_owned(name);
  int fd = open(p, O_CREAT | O_EXCL | O_RDWR, 0600);
  if (fd < 0) return emo_os_fail("shm_open", p);
  unlink(p);
  return emo_os_ok(emo_box_i64(fd));
}

emo_value emo_os_ftruncate(int64_t fd, int64_t size) {
  if (ftruncate((int)fd, (off_t)size) != 0) return emo_os_fail("ftruncate", "");
  return emo_os_ok(emo_box_i64(0));
}

emo_value emo_os_pwrite(int64_t fd, emo_str data, int64_t offset) {
  int64_t put_total = 0;
  while (put_total < data.len) {
    ssize_t put =
        pwrite((int)fd, data.bytes + put_total, (size_t)(data.len - put_total),
               (off_t)(offset + put_total));
    if (put <= 0) return emo_os_fail("pwrite", "");
    put_total += put;
  }
  return emo_os_ok(emo_box_i64(put_total));
}

emo_value emo_os_sleep_ms(int64_t ms) {
  struct timespec pause;
  pause.tv_sec = (time_t)(ms / 1000);
  pause.tv_nsec = (long)((ms % 1000) * 1000000L);
  nanosleep(&pause, NULL);
  return emo_os_ok(emo_box_i64(ms));
}

int64_t emo_net_set_timeout(int64_t fd, double seconds) {
  /* The sockets are all non-blocking, so the socket option this used
     to set (SO_RCVTIMEO) never fired once — the deadline lives in the
     parking, and both reads and writes carry it. */
  struct emo_net_meta *m = emo_net_meta_of(fd);
  if (m == NULL)
    emo_net_meta_register(fd, seconds, NULL);
  else
    m->timeout = seconds;
  return fd;
}

/* ---- TLS (step 51) ----

   The three net TLS builtins ride the same cooperative scheduler as
   the TCP tier below. Everything OpenSSL-shaped lives behind this
   gate:

   - No OpenSSL header is included anywhere, so no platform needs
     TLS headers: the subset of the frozen 1.1-era client/server core
     the handshakes walk is hand-declared below. The libraries are the
     machine's own — Linux links the distro OpenSSL through the dev
     package's -lssl/-lcrypto symlinks, while macOS has shipped no
     system TLS library for years (no headers since Xcode 10, and the
     /usr/lib dylibs are gone from current releases), so its OpenSSL
     comes from Homebrew or similar and rides --cclib=-L<dir>. The
     pre-flight probe (emo_cli) catches a machine without either and
     names the fix instead of surfacing raw linker output.

   - The constants are pinned with provenance: verified once against
     the OpenSSL 3.x headers (ssl.h, tls1.h, prov_ssl.h, x509_vfy.h)
     and held there by the TLS goldens on every CI platform.

   - The CLI defines EMO_HAS_TLS — with -lssl -lcrypto — only when the
     program's IR genuinely reaches one of the three builtins, so a
     program that never touches TLS neither links nor requires
     OpenSSL: the mirror image of the sqlite3 settle, which refused
     baking SQLite into the always-linked runtime; here the runtime is
     the native carrier, so the gate is a compile-time flag rather
     than a package.

   The supported floor is the API subset, not a pinned release:
   OpenSSL >= 1.1.1, LibreSSL >= 3.5.0 (SSL_set1_host completed its
   port there — libressl/portable issue 381). The first context
   creation reads OpenSSL_version_num and refuses below the floor with
   the library's own OpenSSL_version(OPENSSL_VERSION) string. */

/* A socket write to a peer that has already closed raises SIGPIPE,
   which would end the whole process (the runtime's green threads share
   one). Park SIGPIPE under SIG_IGN for the call and restore the
   program's own disposition after, so the call answers its error
   instead of killing the process. */
static int emo_sigpipe_guard(struct sigaction *old) {
  struct sigaction ign;
  memset(&ign, 0, sizeof ign);
  ign.sa_handler = SIG_IGN;
  sigemptyset(&ign.sa_mask);
  return sigaction(SIGPIPE, &ign, old) == 0;
}

static void emo_sigpipe_restore(const struct sigaction *old, int saved) {
  if (saved) sigaction(SIGPIPE, old, NULL);
}

#ifdef EMO_HAS_TLS

typedef struct ssl_method_st SSL_METHOD;
typedef struct ssl_ctx_st SSL_CTX;
typedef struct ssl_st SSL;
typedef struct x509_store_ctx_st X509_STORE_CTX;

/* The frozen 1.1-era client/server core, and the ERR_* drain. */
const SSL_METHOD *TLS_method(void);
SSL_CTX *SSL_CTX_new(const SSL_METHOD *meth);
void SSL_CTX_free(SSL_CTX *ctx);
long SSL_CTX_ctrl(SSL_CTX *ctx, int cmd, long larg, void *parg);
void SSL_CTX_set_verify(SSL_CTX *ctx, int mode,
                        int (*callback)(int, X509_STORE_CTX *));
int SSL_CTX_set_default_verify_paths(SSL_CTX *ctx);
int SSL_CTX_load_verify_locations(SSL_CTX *ctx, const char *cafile,
                                  const char *capath);
int SSL_CTX_use_certificate_file(SSL_CTX *ctx, const char *file, int type);
int SSL_CTX_use_certificate_chain_file(SSL_CTX *ctx, const char *file);
int SSL_CTX_use_PrivateKey_file(SSL_CTX *ctx, const char *file, int type);
SSL *SSL_new(SSL_CTX *ctx);
void SSL_free(SSL *ssl);
int SSL_set_fd(SSL *ssl, int fd);
long SSL_ctrl(SSL *ssl, int cmd, long larg, void *parg);
int SSL_set1_host(SSL *ssl, const char *host);
int SSL_connect(SSL *ssl);
int SSL_accept(SSL *ssl);
int SSL_read(SSL *ssl, void *buf, int num);
int SSL_write(SSL *ssl, const void *buf, int num);
int SSL_shutdown(SSL *ssl);
int SSL_get_error(const SSL *ssl, int ret_code);
long SSL_get_verify_result(const SSL *ssl);
unsigned long OpenSSL_version_num(void);
const char *OpenSSL_version(int type);
unsigned long ERR_get_error(void);
void ERR_error_string_n(unsigned long e, char *buf, size_t len);
void ERR_clear_error(void);

/* Verified against the OpenSSL 3.x headers; see the section comment. */
#define SSL_VERIFY_NONE 0x00
#define SSL_VERIFY_PEER 0x01
#define SSL_VERIFY_FAIL_IF_NO_PEER_CERT 0x02
#define SSL_ERROR_NONE 0
#define SSL_ERROR_SSL 1
#define SSL_ERROR_WANT_READ 2
#define SSL_ERROR_WANT_WRITE 3
#define SSL_ERROR_SYSCALL 5
#define SSL_ERROR_ZERO_RETURN 6
#define X509_V_OK 0
#define SSL_CTRL_SET_MIN_PROTO_VERSION 123
#define SSL_CTRL_SET_MAX_PROTO_VERSION 124
#define SSL_CTRL_SET_TLSEXT_HOSTNAME 55
#define TLSEXT_NAMETYPE_host_name 0
#define TLS1_2_VERSION 0x0303
#define TLS1_3_VERSION 0x0304
#define SSL_FILETYPE_PEM 1
#define OPENSSL_VERSION 0

static int emo_tls_accept(SSL *ssl) {
  struct sigaction old;
  int saved = emo_sigpipe_guard(&old);
  int r = SSL_accept(ssl);
  emo_sigpipe_restore(&old, saved);
  return r;
}

static int emo_tls_connect(SSL *ssl) {
  struct sigaction old;
  int saved = emo_sigpipe_guard(&old);
  int r = SSL_connect(ssl);
  emo_sigpipe_restore(&old, saved);
  return r;
}

static int emo_tls_read(SSL *ssl, void *buf, int num) {
  struct sigaction old;
  int saved = emo_sigpipe_guard(&old);
  int r = SSL_read(ssl, buf, num);
  emo_sigpipe_restore(&old, saved);
  return r;
}

static int emo_tls_write(SSL *ssl, const void *buf, int num) {
  struct sigaction old;
  int saved = emo_sigpipe_guard(&old);
  int r = SSL_write(ssl, buf, num);
  emo_sigpipe_restore(&old, saved);
  return r;
}

static void emo_tls_shutdown_best_effort(SSL *ssl) {
  struct sigaction old;
  int saved = emo_sigpipe_guard(&old);
  SSL_shutdown(ssl);
  emo_sigpipe_restore(&old, saved);
}

/* The side table: fd → SSL* (plus the context the handshake borrowed),
   standing where the ocaml conn's `ltls : Ssl.socket option` stands,
   so the data plane routes a TLS fd through SSL_read/SSL_write while
   every other fd stays raw. */
typedef struct emo_tls_slot {
  int fd;
  SSL *ssl;
  SSL_CTX *ctx;
  struct emo_tls_slot *next;
} emo_tls_slot;

static emo_tls_slot *emo_tls_slots = NULL;

static void emo_tls_attach(int fd, SSL *ssl, SSL_CTX *ctx) {
  emo_tls_slot *s = emo_alloc(sizeof *s);
  s->fd = fd;
  s->ssl = ssl;
  s->ctx = ctx; /* NULL for an accepted conn: the context belongs to
                   the listener and outlives it */
  s->next = emo_tls_slots;
  emo_tls_slots = s;
}

static SSL *emo_tls_lookup(int64_t fd) {
  for (emo_tls_slot *s = emo_tls_slots; s != NULL; s = s->next)
    if (s->fd == (int)fd) return s->ssl;
  return NULL;
}

/* Unlinks the slot, handing back the SSL and its context for the
   caller's shutdown-and-free (the slot cell itself stays in the
   arena, like everything else). */
static SSL *emo_tls_detach(int64_t fd, SSL_CTX **ctx_out) {
  for (emo_tls_slot **p = &emo_tls_slots; *p != NULL; p = &(*p)->next)
    if ((*p)->fd == (int)fd) {
      emo_tls_slot *dead = *p;
      *p = dead->next;
      *ctx_out = dead->ctx;
      return dead->ssl;
    }
  return NULL;
}

/* The version floor: OpenSSL >= 1.1.1 (0x1010100f), LibreSSL >= 3.5.0
   (0x3050000f, the release that completed SSL_set1_host —
   libressl/portable issue 381). Each library's encoding is monotone
   within its own scheme; the banner's first word names the scheme. */
static int emo_tls_floor_ok(void) {
  const char *banner = OpenSSL_version(OPENSSL_VERSION);
  if (strncmp(banner, "LibreSSL", 8) == 0)
    return OpenSSL_version_num() >= 0x3050000fUL;
  return OpenSSL_version_num() >= 0x1010100fUL;
}

/* The ERR_* drain: the first queue entry rendered, the rest dropped —
   an empty queue means the failure carried no library detail. */
static void emo_tls_drain(char *buf, size_t n) {
  unsigned long e = ERR_get_error();
  if (e == 0) {
    snprintf(buf, n, "the library reported no further detail");
    return;
  }
  ERR_error_string_n(e, buf, n);
  while (ERR_get_error() != 0) {}
}

/* The ocaml scheduler's client_tls_ctx: one negotiate-all profile (TLS
   1.2 up to 1.3). The trust store is the configured CA file, or the
   system's when it is empty; a client certificate turns the connect
   into mTLS. Verification is off entirely only for the insecure
   variant, its set_verify [] shape. */
static SSL_CTX *emo_tls_client_ctx(int insecure, const char *ca_file,
                                   const char *cert_file, const char *key_file,
                                   char *why, size_t whyn) {
  SSL_CTX *ctx = SSL_CTX_new(TLS_method());
  if (ctx == NULL) {
    emo_tls_drain(why, whyn);
    return NULL;
  }
  SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_2_VERSION, NULL);
  SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MAX_PROTO_VERSION, TLS1_3_VERSION, NULL);
  /* A peer that closes without close_notify is end of stream for a read:
     OpenSSL 3 reports it as SSL_R_UNEXPECTED_EOF_WHILE_READING, and a
     close-delimited HTTP body depends on that close reading as EOF. */
#ifdef SSL_OP_IGNORE_UNEXPECTED_EOF
  SSL_CTX_set_options(ctx, SSL_OP_IGNORE_UNEXPECTED_EOF);
#endif
  if (insecure) {
    SSL_CTX_set_verify(ctx, SSL_VERIFY_NONE, NULL);
    return ctx;
  }
  if (ca_file[0] == '\0') {
    SSL_CTX_set_default_verify_paths(ctx);
  } else if (SSL_CTX_load_verify_locations(ctx, ca_file, NULL) != 1) {
    char drained[256];
    emo_tls_drain(drained, sizeof drained);
    snprintf(why, whyn, "cannot load the TLS CA file `%s`: %s", ca_file,
             drained);
    SSL_CTX_free(ctx);
    return NULL;
  }
  if (cert_file[0] != '\0' &&
      (SSL_CTX_use_certificate_chain_file(ctx, cert_file) != 1 ||
       SSL_CTX_use_PrivateKey_file(ctx, key_file, SSL_FILETYPE_PEM) != 1)) {
    char drained[256];
    emo_tls_drain(drained, sizeof drained);
    snprintf(why, whyn, "cannot load the TLS client certificate `%s`: %s",
             cert_file, drained);
    SSL_CTX_free(ctx);
    return NULL;
  }
  SSL_CTX_set_verify(ctx, SSL_VERIFY_PEER | SSL_VERIFY_FAIL_IF_NO_PEER_CERT,
                     NULL);
  return ctx;
}

/* The second table: listener fd → context, standing where the ocaml
   scheduler's tls_listener record stands. */
typedef struct emo_tls_listener_slot {
  int fd;
  SSL_CTX *ctx;
  struct emo_tls_listener_slot *next;
} emo_tls_listener_slot;

static emo_tls_listener_slot *emo_tls_listeners = NULL;

static void emo_tls_listener_attach(int fd, SSL_CTX *ctx) {
  emo_tls_listener_slot *s = emo_alloc(sizeof *s);
  s->fd = fd;
  s->ctx = ctx;
  s->next = emo_tls_listeners;
  emo_tls_listeners = s;
}

static SSL_CTX *emo_tls_listener_ctx(int64_t listener) {
  for (emo_tls_listener_slot *s = emo_tls_listeners; s != NULL;
       s = s->next)
    if (s->fd == (int)listener) return s->ctx;
  return NULL;
}

/* The server context: the same negotiate-all profile, plus the PEM
   pair. A client-CA file turns on peer verification; requiring it makes
   a peer without a certificate fail the handshake. Returns NULL with
   [why] carrying the reason — the caller wraps it in the ocaml-matching
   certificate reason. */
static SSL_CTX *emo_tls_server_ctx(emo_str cert_path, emo_str key_path,
                                   emo_str ca_file, int require_client_cert,
                                   char *why, size_t whyn, int *ca_failure) {
  SSL_CTX *ctx = SSL_CTX_new(TLS_method());
  if (ctx == NULL) {
    emo_tls_drain(why, whyn);
    return NULL;
  }
  SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MIN_PROTO_VERSION, TLS1_2_VERSION, NULL);
  SSL_CTX_ctrl(ctx, SSL_CTRL_SET_MAX_PROTO_VERSION, TLS1_3_VERSION, NULL);
  /* Same read semantics as the client context: a close without
     close_notify ends the stream instead of failing it. */
#ifdef SSL_OP_IGNORE_UNEXPECTED_EOF
  SSL_CTX_set_options(ctx, SSL_OP_IGNORE_UNEXPECTED_EOF);
#endif
  if (ca_file.len > 0) {
    const char *ca = emo_str_cstr(ca_file);
    if (SSL_CTX_load_verify_locations(ctx, ca, NULL) != 1) {
      char drained[256];
      emo_tls_drain(drained, sizeof drained);
      snprintf(why, whyn, "cannot load the TLS client CA file `%s`: %s", ca,
               drained);
      *ca_failure = 1;
      SSL_CTX_free(ctx);
      return NULL;
    }
    SSL_CTX_set_verify(ctx,
                       SSL_VERIFY_PEER |
                           (require_client_cert
                                ? SSL_VERIFY_FAIL_IF_NO_PEER_CERT
                                : 0),
                       NULL);
  }
  char *cert = (char *)emo_str_cstr(cert_path);
  char *key = (char *)emo_str_cstr(key_path);
  if (SSL_CTX_use_certificate_chain_file(ctx, cert) != 1 ||
      SSL_CTX_use_PrivateKey_file(ctx, key, SSL_FILETYPE_PEM) != 1) {
    emo_tls_drain(why, whyn);
    SSL_CTX_free(ctx);
    return NULL;
  }
  return ctx;
}

/* The accepting handshake: SSL_accept with the same parking loop as
   the client's, so a loopback handshake on one scheduler progresses
   from both ends. The conn registers before the accept returns, so
   the ocaml scheduler's tls_listener shape is met. */
static emo_value emo_net_accept_tls(int64_t listener, SSL_CTX *lctx) {
  char why[512];
  struct sockaddr_storage client;
  socklen_t client_len = sizeof client;
  int fd = emo_net_accept_fd(listener, why, sizeof why,
                             (struct sockaddr_storage *)&client, &client_len);
  if (fd < 0) return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  char client_desc[128];
  emo_net_client_desc(&client, client_len, client_desc, sizeof client_desc);
  SSL *ssl = SSL_new(lctx);
  if (ssl == NULL || SSL_set_fd(ssl, fd) != 1) {
    char drained[256], what[512];
    emo_tls_drain(drained, sizeof drained);
    snprintf(what, sizeof what, "cannot start the TLS handshake: %s", drained);
    if (ssl != NULL) SSL_free(ssl);
    close(fd);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
  }
  /* The handshake rides the listener's own deadline — one budget
     covers the accept and its handshake, the interpreter's shape. */
  int64_t handshake_deadline = emo_net_deadline_ms(
      listener, emo_net_monotonic_ms());
  for (;;) {
    ERR_clear_error();
    int r = emo_tls_accept(ssl);
    if (r == 1) {
      emo_tls_attach(fd, ssl, NULL);
      emo_net_meta_register(fd, 0.0, client_desc);
      return emo_os_pair("ok", emo_box_tcp_conn(fd));
    }
    int err = SSL_get_error(ssl, r);
    if (err == SSL_ERROR_WANT_READ) {
      if (handshake_deadline > 0 &&
          emo_net_monotonic_ms() >= handshake_deadline) {
        char what[640];
        snprintf(what, sizeof what, "timed out handshaking with %s",
                 client_desc);
        SSL_free(ssl);
        close(fd);
        return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
      }
      emo_net_wait_readable_until(fd, handshake_deadline);
      continue;
    }
    if (err == SSL_ERROR_WANT_WRITE) {
      if (handshake_deadline > 0 &&
          emo_net_monotonic_ms() >= handshake_deadline) {
        char what[640];
        snprintf(what, sizeof what, "timed out handshaking with %s",
                 client_desc);
        SSL_free(ssl);
        close(fd);
        return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
      }
      emo_net_wait_writable_until(fd, handshake_deadline);
      continue;
    }
    char local[64], drained[256], what[768];
    struct sockaddr_in addr;
    socklen_t len = sizeof addr;
    if (getsockname((int)listener, (struct sockaddr *)&addr, &len) == 0)
      snprintf(local, sizeof local, "%s:%d", inet_ntoa(addr.sin_addr),
               (int)ntohs(addr.sin_port));
    else
      snprintf(local, sizeof local, "the listener");
    emo_tls_drain(drained, sizeof drained);
    snprintf(what, sizeof what, "the TLS handshake with %s failed: %s", local,
             drained);
    SSL_free(ssl);
    close(fd);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
  }
}

/* net_listen_tls_with: the PEM pair loads into a server context first (a
   missing or rejected certificate answers before the socket exists, the
   ocaml tls_listener's order), then the plain listen, then the listener
   registers in the second table. */
emo_value emo_net_listen_tls_with(emo_str host, int64_t port,
                                  emo_str cert_path, emo_str key_path,
                                  emo_str ca_file, int require_client_cert) {
  char *h = (char *)emo_str_cstr(host);
  if (require_client_cert && ca_file.len == 0)
    return emo_os_pair(
        "error", emo_box_str(emo_str_from_cstr(
                     "tls: require_client_cert needs a ca_file to verify "
                     "against")));
  char why[512];
  int ca_failure = 0;
  SSL_CTX *ctx =
      emo_tls_server_ctx(cert_path, key_path, ca_file, require_client_cert, why,
                         sizeof why, &ca_failure);
  if (ctx == NULL) {
    char what[640];
    if (ca_failure)
      return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
    snprintf(what, sizeof what, "cannot load the TLS certificate for %s:%d: %s",
             h, (int)port, why);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
  }
  int fd = emo_net_listen_fd(host, port, why, sizeof why);
  if (fd < 0) {
    SSL_CTX_free(ctx);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  }
  emo_tls_listener_attach(fd, ctx);
  emo_net_register_listener_desc(fd, host, port);
  return emo_os_pair("ok", emo_box_tcp_listener(fd));
}

emo_value emo_net_listen_tls(emo_str host, int64_t port, emo_str cert_path,
                             emo_str key_path) {
  return emo_net_listen_tls_with(host, port, cert_path, key_path,
                                 (emo_str){0, NULL}, 0);
}

/* An address literal needs no SNI name; a hostname does. */
static int emo_tls_addr_literal(const char *name) {
  unsigned char buf[16];
  return inet_pton(AF_INET, name, buf) == 1 ||
         inet_pton(AF_INET6, name, buf) == 1;
}

/* net_tls_connect_with: the TCP leg of the plain connect, then the
   nonblocking handshake — WANT_READ/WANT_WRITE park the fiber through
   the scheduler, exactly where the interpreter parks on ocaml-ssl's
   want_read/want_write. Hostname verification rides the connect
   hostname unless the options name another (`server_name`); SNI carries
   that same name and skips IP literals. The failure reason keeps the
   ocaml scheduler's prefix — `the TLS handshake with <host>: ` — with
   the library's own wording after it, the one spot byte parity is not
   claimed. */
static emo_value emo_tls_connect_impl(emo_str host, int64_t port,
                                      double timeout, const char *ca_file,
                                      const char *cert_file,
                                      const char *key_file,
                                      const char *server_name, int insecure) {
  char *h = (char *)emo_str_cstr(host);
  if (!emo_tls_floor_ok()) {
    char what[512];
    snprintf(what, sizeof what,
             "the system TLS library is below the supported floor (OpenSSL"
             " 1.1.1 / LibreSSL 3.5.0): %s",
             OpenSSL_version(OPENSSL_VERSION));
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
  }
  char why[512];
  char *name = (char *)(server_name[0] == '\0' ? h : server_name);
  if (!insecure && emo_tls_addr_literal(name)) {
    char what[640];
    snprintf(what, sizeof what,
             "tls: cannot verify a certificate for the IP address `%s`; pass "
             "server_name with the certificate's DNS name",
             name);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
  }
  SSL_CTX *ctx =
      emo_tls_client_ctx(insecure, ca_file, cert_file, key_file, why,
                         sizeof why);
  if (ctx == NULL)
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  int fd = emo_net_connect_fd(host, port, timeout, why, sizeof why);
  if (fd < 0) {
    SSL_CTX_free(ctx);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  }
  SSL *ssl = SSL_new(ctx);
  if (ssl == NULL || SSL_set_fd(ssl, fd) != 1) {
    char drained[256], what[512];
    emo_tls_drain(drained, sizeof drained);
    snprintf(what, sizeof what, "cannot start the TLS handshake: %s", drained);
    if (ssl != NULL) SSL_free(ssl);
    close(fd);
    SSL_CTX_free(ctx);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
  }
  if (!insecure) SSL_set1_host(ssl, name);
  if (!emo_tls_addr_literal(name))
    SSL_ctrl(ssl, SSL_CTRL_SET_TLSEXT_HOSTNAME, TLSEXT_NAMETYPE_host_name,
             (void *)name);
  /* The handshake rides the connect's own deadline: one budget covers
     connect and handshake, the interpreter's shape. The desc is the
     target's, the text the connect refusals already name. */
  int64_t handshake_deadline =
      timeout > 0.0 ? emo_net_monotonic_ms() + (int64_t)(timeout * 1000.0) : 0;
  for (;;) {
    ERR_clear_error();
    int r = emo_tls_connect(ssl);
    if (r == 1) {
      emo_tls_attach(fd, ssl, ctx);
      return emo_os_pair("ok", emo_box_tcp_conn(fd));
    }
    int err = SSL_get_error(ssl, r);
    if (err == SSL_ERROR_WANT_READ) {
      if (handshake_deadline > 0 &&
          emo_net_monotonic_ms() >= handshake_deadline) {
        char what[640];
        snprintf(what, sizeof what, "timed out handshaking with %s:%d", h,
                 (int)port);
        SSL_free(ssl);
        close(fd);
        SSL_CTX_free(ctx);
        return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
      }
      emo_net_wait_readable_until(fd, handshake_deadline);
      continue;
    }
    if (err == SSL_ERROR_WANT_WRITE) {
      if (handshake_deadline > 0 &&
          emo_net_monotonic_ms() >= handshake_deadline) {
        char what[640];
        snprintf(what, sizeof what, "timed out handshaking with %s:%d", h,
                 (int)port);
        SSL_free(ssl);
        close(fd);
        SSL_CTX_free(ctx);
        return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
      }
      emo_net_wait_writable_until(fd, handshake_deadline);
      continue;
    }
    char drained[256], what[640];
    emo_tls_drain(drained, sizeof drained);
    snprintf(what, sizeof what, "the TLS handshake with %s:%d failed: %s", h,
             (int)port, drained);
    SSL_free(ssl);
    close(fd);
    SSL_CTX_free(ctx);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
  }
}

emo_value emo_net_tls_connect_with(emo_str host, int64_t port, double timeout,
                                   emo_str ca_file, emo_str cert_file,
                                   emo_str key_file, emo_str server_name,
                                   int insecure) {
  return emo_tls_connect_impl(host, port, timeout, emo_str_cstr(ca_file),
                              emo_str_cstr(cert_file), emo_str_cstr(key_file),
                              emo_str_cstr(server_name), insecure);
}

emo_value emo_net_tls_connect(emo_str host, int64_t port, double timeout,
                              int insecure) {
  return emo_tls_connect_impl(host, port, timeout, "", "", "", "", insecure);
}

/* Upgrades an existing plain connection to TLS in place: the half a
   proxy CONNECT tunnel needs. The fd keeps its handle; the side table
   routes it through SSL_read/SSL_write once the handshake completes. */
emo_value emo_net_tls_wrap(int64_t fd, emo_str server_name, emo_str ca_file,
                           emo_str cert_file, emo_str key_file, int insecure) {
  char why[512];
  char *name = (char *)emo_str_cstr(server_name);
  if (emo_tls_lookup(fd) != NULL)
    return emo_os_pair(
        "error",
        emo_box_str(emo_str_from_cstr("the connection is already TLS")));
  if (!insecure && name[0] == '\0')
    return emo_os_pair(
        "error",
        emo_box_str(emo_str_from_cstr(
            "tls: verifying a certificate needs a DNS name; pass "
            "server_name")));
  if (!insecure && emo_tls_addr_literal(name)) {
    char what[640];
    snprintf(what, sizeof what,
             "tls: cannot verify a certificate for the IP address `%s`; pass "
             "server_name with the certificate's DNS name",
             name);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
  }
  SSL_CTX *ctx =
      emo_tls_client_ctx(insecure, emo_str_cstr(ca_file), emo_str_cstr(cert_file),
                         emo_str_cstr(key_file), why, sizeof why);
  if (ctx == NULL)
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(why)));
  SSL *ssl = SSL_new(ctx);
  if (ssl == NULL || SSL_set_fd(ssl, (int)fd) != 1) {
    char drained[256], what[512];
    emo_tls_drain(drained, sizeof drained);
    snprintf(what, sizeof what, "cannot start the TLS handshake: %s", drained);
    if (ssl != NULL) SSL_free(ssl);
    SSL_CTX_free(ctx);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
  }
  if (!insecure) SSL_set1_host(ssl, name);
  if (name[0] != '\0' && !emo_tls_addr_literal(name))
    SSL_ctrl(ssl, SSL_CTRL_SET_TLSEXT_HOSTNAME, TLSEXT_NAMETYPE_host_name,
             (void *)name);
  /* The handshake rides the connection's own timeout — the deadline
     the wrap's caller's read operations would park toward, the
     interpreter's shape. */
  int64_t handshake_deadline = emo_net_deadline_ms(fd, emo_net_monotonic_ms());
  for (;;) {
    ERR_clear_error();
    int r = emo_tls_connect(ssl);
    if (r == 1) {
      emo_tls_attach((int)fd, ssl, ctx);
      return emo_os_pair("ok", emo_box_tcp_conn(fd));
    }
    int err = SSL_get_error(ssl, r);
    if (err == SSL_ERROR_WANT_READ) {
      if (handshake_deadline > 0 &&
          emo_net_monotonic_ms() >= handshake_deadline)
        return emo_net_timeout_error("handshaking with", fd);
      emo_net_wait_readable_until(fd, handshake_deadline);
      continue;
    }
    if (err == SSL_ERROR_WANT_WRITE) {
      if (handshake_deadline > 0 &&
          emo_net_monotonic_ms() >= handshake_deadline)
        return emo_net_timeout_error("handshaking with", fd);
      emo_net_wait_writable_until(fd, handshake_deadline);
      continue;
    }
    char drained[256], what[640];
    emo_tls_drain(drained, sizeof drained);
    snprintf(what, sizeof what, "the TLS handshake with %s failed: %s",
             name[0] == '\0' ? "the peer" : name, drained);
    SSL_free(ssl);
    SSL_CTX_free(ctx);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
  }
}

#endif /* EMO_HAS_TLS */

/* One read of the fd, TLS-aware when the fence carries the fd in its
   side table: the TLS branch parks on WANT_READ/WANT_WRITE, the raw
   branch on would-block — the same parking discipline both planes
   already share. Returns the byte count, 0 on a clean close, or -1
   with [detail] filled (the library's wording for TLS, errno's for
   raw). */
/* One read of the fd, TLS-aware when the fence carries it. Would-block
   parks toward [deadline_ms] (0 waits indefinitely) and retries; the
   deadline past with still nothing ready answers -2, the caller's
   timeout signal — the refusal text is the wrapper's, which knows the
   operation's own name. Returns bytes read, 0 on EOF, -1 with [detail]
   on a real error. */
static int emo_net_read_once(int64_t fd, void *buf, size_t n, char *detail,
                             size_t detailn, int64_t deadline_ms) {
#ifdef EMO_HAS_TLS
  SSL *ssl = emo_tls_lookup(fd);
  if (ssl != NULL) {
    for (;;) {
      ERR_clear_error();
      int r = emo_tls_read(ssl, buf, (int)n);
      if (r > 0) return r;
      if (r == 0) return 0;
      int err = SSL_get_error(ssl, r);
      if (err == SSL_ERROR_WANT_READ) {
        if (deadline_ms > 0 && emo_net_monotonic_ms() >= deadline_ms) return -2;
        emo_net_wait_readable_until(fd, deadline_ms);
        continue;
      }
      if (err == SSL_ERROR_WANT_WRITE) {
        if (deadline_ms > 0 && emo_net_monotonic_ms() >= deadline_ms) return -2;
        emo_net_wait_writable_until(fd, deadline_ms);
        continue;
      }
      emo_tls_drain(detail, detailn);
      return -1;
    }
  }
#endif
  for (;;) {
    ssize_t got = recv((int)fd, buf, n, 0);
    if (got < 0 && (errno == EAGAIN || errno == EWOULDBLOCK)) {
      if (deadline_ms > 0 && emo_net_monotonic_ms() >= deadline_ms) return -2;
      emo_net_wait_readable_until(fd, deadline_ms);
      continue;
    }
    if (got < 0) snprintf(detail, detailn, "%s", strerror(errno));
    return (int)got;
  }
}

/* One write of the fd, TLS-aware when the fence carries it. Would-block
   parks toward [deadline_ms] (0 waits indefinitely) and retries, the
   same discipline read_once keeps; the deadline past with still nothing
   writable answers -2, the caller's timeout signal — the refusal text is
   the wrapper's, which knows the operation's own name. Returns bytes
   written, or -1 with [detail] filled. */
static int emo_net_write_once(int64_t fd, const void *buf, size_t n,
                              char *detail, size_t detailn,
                              int64_t deadline_ms) {
#ifdef EMO_HAS_TLS
  SSL *ssl = emo_tls_lookup(fd);
  if (ssl != NULL) {
    for (;;) {
      ERR_clear_error();
      int r = emo_tls_write(ssl, buf, (int)n);
      if (r > 0) return r;
      int err = SSL_get_error(ssl, r);
      if (err == SSL_ERROR_WANT_READ) {
        if (deadline_ms > 0 && emo_net_monotonic_ms() >= deadline_ms) return -2;
        emo_net_wait_readable_until(fd, deadline_ms);
        continue;
      }
      if (err == SSL_ERROR_WANT_WRITE) {
        if (deadline_ms > 0 && emo_net_monotonic_ms() >= deadline_ms) return -2;
        emo_net_wait_writable_until(fd, deadline_ms);
        continue;
      }
      emo_tls_drain(detail, detailn);
      return -1;
    }
  }
#endif
  for (;;) {
    struct sigaction old;
    int saved = emo_sigpipe_guard(&old);
    ssize_t sent = send((int)fd, buf, n, 0);
    emo_sigpipe_restore(&old, saved);
    if (sent >= 0) return (int)sent;
    if (errno == EAGAIN || errno == EWOULDBLOCK) {
      if (deadline_ms > 0 && emo_net_monotonic_ms() >= deadline_ms) return -2;
      emo_net_wait_writable_until(fd, deadline_ms);
      continue;
    }
    snprintf(detail, detailn, "%s", strerror(errno));
    return -1;
  }
}

/* One byte at a time is slow but exact; the arena absorbs the growth. */
/* One byte at a time is slow but exact; the line buffer is a malloc'd
   transient that the boxing copies out and frees. */
/* The reads share one shape: the conn's pending bytes (what a previous
   timed-out read consumed) ride first, the deadline parks toward the
   op's own budget, and the timeout stashes what was consumed so the
   next read on the same conn sees it — the interpreter's connection
   buffer. read_line accumulates the raw bytes and scans for the whole
   line, the interpreter's rbuf shape; its carries and its EOF text
   match the interpreter's byte for byte. */

emo_value emo_net_read_line(int64_t fd) {
  int64_t started_ms = emo_net_monotonic_ms();
  int64_t deadline_ms = emo_net_deadline_ms(fd, started_ms);
  size_t cap = 64;
  char *buf = malloc(cap);
  if (buf == NULL) abort();
  int64_t len = emo_net_pending_take_all(fd, &buf, &cap);
  for (;;) {
    char *nl = memchr(buf, '\n', (size_t)len);
    if (nl != NULL) {
      int64_t raw_line = nl - buf; /* the bytes up to and not including \n */
      int64_t line_len = raw_line;
      if (line_len > 0 && buf[line_len - 1] == '\r') line_len--;
      emo_value out = emo_box_str((emo_str){line_len, buf});
      int64_t rest = len - (raw_line + 1);
      if (rest > 0) emo_net_pending_store(fd, buf + raw_line + 1, rest);
      free(buf);
      return emo_os_pair("ok", out);
    }
    if ((size_t)len + 1 > cap) {
      cap *= 2;
      char *bigger = realloc(buf, cap);
      if (bigger == NULL) abort();
      buf = bigger;
    }
    char detail[256];
    detail[0] = '\0';
    char c;
    int got = emo_net_read_once(fd, &c, 1, detail, sizeof detail, deadline_ms);
    if (got == -2) { /* the deadline past, still nothing ready */
      emo_net_pending_store(fd, buf, len);
      free(buf);
      return emo_net_timeout_error("reading a line from", fd);
    }
    if (got == 0) { /* EOF: a clean close at a line boundary, or the error */
      emo_value out = emo_box_str((emo_str){len, buf});
      if (len == 0) {
        free(buf);
        return emo_os_pair("ok", out);
      }
      struct emo_net_meta *m = emo_net_meta_of(fd);
      const char *desc =
          (m != NULL && m->desc != NULL) ? m->desc : "the connection";
      char what[512];
      snprintf(what, sizeof what, "the connection to %s closed mid-line", desc);
      free(buf);
      return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
    }
    if (got < 0) {
      char what[512];
      snprintf(what, sizeof what, "cannot read on %s: %s",
                 emo_net_meta_desc_or(fd, "the connection"), detail);
      free(buf);
      return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
    }
    buf[len++] = c;
  }
}

emo_value emo_net_read_exactly(int64_t fd, int64_t n) {
  int64_t started_ms = emo_net_monotonic_ms();
  int64_t deadline_ms = emo_net_deadline_ms(fd, started_ms);
  char *buf = malloc(n > 0 ? (size_t)n : 1);
  if (buf == NULL) abort();
  int64_t got_total = emo_net_pending_take_exact(fd, buf, n);
  while (got_total < n) {
    char detail[256];
    detail[0] = '\0';
    int got = emo_net_read_once(fd, buf + got_total, (size_t)(n - got_total),
                                detail, sizeof detail, deadline_ms);
    if (got == -2) { /* the deadline past, still nothing ready */
      emo_net_pending_store(fd, buf, got_total);
      free(buf);
      return emo_net_timeout_error("reading from", fd);
    }
    if (got == 0) {
      struct emo_net_meta *m = emo_net_meta_of(fd);
      const char *desc =
          (m != NULL && m->desc != NULL) ? m->desc : "the connection";
      char what[512];
      snprintf(what, sizeof what,
               "the connection to %s closed after %lld of %lld bytes", desc,
               (long long)got_total, (long long)n);
      free(buf);
      return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
    }
    if (got < 0) {
      char what[512];
      snprintf(what, sizeof what, "cannot read on %s: %s",
                 emo_net_meta_desc_or(fd, "the connection"), detail);
      free(buf);
      return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
    }
    got_total += got;
  }
  emo_value out = emo_box_str((emo_str){n, buf});
  free(buf);
  return emo_os_pair("ok", out);
}

emo_value emo_net_read_all(int64_t fd) {
  int64_t started_ms = emo_net_monotonic_ms();
  int64_t deadline_ms = emo_net_deadline_ms(fd, started_ms);
  size_t cap = 4096;
  char *buf = malloc(cap);
  if (buf == NULL) abort();
  int64_t len = emo_net_pending_take_all(fd, &buf, &cap);
  for (;;) {
    char detail[256];
    detail[0] = '\0';
    char chunk[4096];
    int got = emo_net_read_once(fd, chunk, sizeof chunk, detail, sizeof detail,
                                deadline_ms);
    if (got == -2) { /* the deadline past, still nothing ready */
      emo_net_pending_store(fd, buf, len);
      free(buf);
      return emo_net_timeout_error("reading from", fd);
    }
    if (got == 0) {
      emo_value out = emo_box_str((emo_str){len, buf});
      free(buf);
      return emo_os_pair("ok", out);
    }
    if (got < 0) {
      char what[512];
      snprintf(what, sizeof what, "cannot read on %s: %s",
                 emo_net_meta_desc_or(fd, "the connection"), detail);
      free(buf);
      return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
    }
    if ((size_t)len + (size_t)got > cap) {
      while ((size_t)len + (size_t)got > cap) cap *= 2;
      char *bigger = realloc(buf, cap);
      if (bigger == NULL) abort();
      buf = bigger;
    }
    memcpy(buf + len, chunk, (size_t)got);
    len += got;
  }
}

emo_value emo_net_write(int64_t fd, emo_str data) {
  int64_t started_ms = emo_net_monotonic_ms();
  int64_t deadline_ms = emo_net_deadline_ms(fd, started_ms);
  int64_t sent_total = 0;
  while (sent_total < data.len) {
    char detail[256];
    detail[0] = '\0';
    int sent =
        emo_net_write_once(fd, data.bytes + sent_total,
                           (size_t)(data.len - sent_total), detail,
                           sizeof detail, deadline_ms);
    if (sent == -2) { /* the deadline past, still nothing writable */
      return emo_net_timeout_error("writing to", fd);
    }
    if (sent < 0) {
      char what[512];
      snprintf(what, sizeof what, "cannot write on %s: %s",
                 emo_net_meta_desc_or(fd, "the connection"), detail);
      return emo_os_pair("error", emo_box_str(emo_str_from_cstr(what)));
    }
    sent_total += sent;
  }
  return emo_os_pair("ok", emo_box_tcp_conn(fd));
}

emo_value emo_net_close(int64_t fd, uintptr_t kind) {
#ifdef EMO_HAS_TLS
  SSL_CTX *ctx = NULL;
  SSL *ssl = emo_tls_detach(fd, &ctx);
  if (ssl != NULL) {
    emo_tls_shutdown_best_effort(ssl); /* no parking on the way out */
    SSL_free(ssl);
    SSL_CTX_free(ctx);
  }
#endif
  /* The fd's io registrations survive the close on purpose — the meta
     entry (the peer text) with them: a fiber parked on this fd — a read
     on a conn another process just closed — wakes and its next read or
     write observes the closure for itself, naming the peer the meta
     still carries. The entry itself stays until the fd number is
     registered again (the register replaces by fd), so the table is
     bounded by the fd pool's size, never by the conns the process
     churned. */
  close((int)fd);
  for (emo_process *q = emo_process_table; q; q = q->next_table) {
    if (!q->finished && q->blocked && q->wait_fd == fd) {
      q->blocked = 0;
      q->wait_fd = -1;
      emo_runq_push(q);
    }
  }
  return emo_os_pair("ok", emo_box_kind(kind, fd));
}

#ifndef EMO_HAS_TLS
/* Without the gate, both builtins are today's honest refusal,
   byte-identical to the catch-all they left; the fence above carries
   the real bodies. */
emo_value emo_net_tls_connect(emo_str host, int64_t port, double timeout,
                              int insecure) {
  (void)host;
  (void)port;
  (void)timeout;
  (void)insecure;
  return emo_unsupported("net_tls_connect");
}

emo_value emo_net_tls_connect_with(emo_str host, int64_t port, double timeout,
                                   emo_str ca_file, emo_str cert_file,
                                   emo_str key_file, emo_str server_name,
                                   int insecure) {
  (void)host;
  (void)port;
  (void)timeout;
  (void)ca_file;
  (void)cert_file;
  (void)key_file;
  (void)server_name;
  (void)insecure;
  return emo_unsupported("net_tls_connect_with");
}

emo_value emo_net_tls_wrap(int64_t fd, emo_str server_name, emo_str ca_file,
                           emo_str cert_file, emo_str key_file, int insecure) {
  (void)fd;
  (void)server_name;
  (void)ca_file;
  (void)cert_file;
  (void)key_file;
  (void)insecure;
  return emo_unsupported("net_tls_wrap");
}

emo_value emo_net_listen_tls(emo_str host, int64_t port, emo_str cert_path,
                             emo_str key_path) {
  (void)host;
  (void)port;
  (void)cert_path;
  (void)key_path;
  return emo_unsupported("net_listen_tls");
}

emo_value emo_net_listen_tls_with(emo_str host, int64_t port,
                                  emo_str cert_path, emo_str key_path,
                                  emo_str ca_file, int require_client_cert) {
  (void)host;
  (void)port;
  (void)cert_path;
  (void)key_path;
  (void)ca_file;
  (void)require_client_cert;
  return emo_unsupported("net_listen_tls_with");
}
#endif /* !EMO_HAS_TLS */

/* ---- String methods ---- */

emo_str emo_str_substring(emo_str s, int64_t start, int64_t len) {
  if (start < 0 || len < 0 || start + len > s.len)
    emo_fatal("substring is out of bounds for the string");
  return emo_str_from_parts(s.bytes + start, len);
}

int64_t emo_str_index_of(emo_str s, emo_str needle) {
  if (needle.len == 0) return 0;
  for (int64_t i = 0; i + needle.len <= s.len; i++)
    if (memcmp(s.bytes + i, needle.bytes, (size_t)needle.len) == 0) return i;
  return -1;
}

bool emo_str_starts_with(emo_str s, emo_str prefix) {
  return s.len >= prefix.len &&
         memcmp(s.bytes, prefix.bytes, (size_t)prefix.len) == 0;
}

bool emo_str_ends_with(emo_str s, emo_str suffix) {
  return s.len >= suffix.len &&
         memcmp(s.bytes + (s.len - suffix.len), suffix.bytes,
                (size_t)suffix.len) == 0;
}

bool emo_str_contains(emo_str s, emo_str str) {
  return emo_str_index_of(s, str) >= 0;
}

emo_str emo_str_lower(emo_str s) {
  char *p = emo_alloc(s.len);
  for (int64_t i = 0; i < s.len; i++) {
    char c = s.bytes[i];
    if (c >= 'A' && c <= 'Z') c = (char)(c - 'A' + 'a');
    p[i] = c;
  }
  emo_str out = {s.len, p};
  return out;
}

emo_str emo_str_upper(emo_str s) {
  char *p = emo_alloc(s.len);
  for (int64_t i = 0; i < s.len; i++) {
    char c = s.bytes[i];
    if (c >= 'a' && c <= 'z') c = (char)(c - 'a' + 'A');
    p[i] = c;
  }
  emo_str out = {s.len, p};
  return out;
}

emo_str emo_str_trim(emo_str s) {
  int64_t lo = 0, hi = s.len;
  while (lo < hi && emo_trim_space((unsigned char)s.bytes[lo])) lo++;
  while (hi > lo && emo_trim_space((unsigned char)s.bytes[hi - 1])) hi--;
  return emo_str_from_parts(s.bytes + lo, hi - lo);
}

int64_t emo_str_length(emo_str s) { return s.len; }

/* The interpreter's parse_decimal: an optional leading '-', then one or
   more digits and nothing else — no sign '+', no surrounding space —
   within Int64; the digits accumulate unsigned so the magnitude check
   can admit -9223372036854775808. */
int64_t emo_str_to_int64(emo_str s) {
  int64_t i = 0;
  int neg = 0;
  if (s.len > 0 && s.bytes[0] == '-') {
    neg = 1;
    i = 1;
  }
  int ok = i < s.len;
  uint64_t acc = 0;
  for (; ok && i < s.len; i++) {
    unsigned char c = (unsigned char)s.bytes[i];
    if (c < '0' || c > '9') {
      ok = 0;
      break;
    }
    uint64_t d = (uint64_t)(c - '0');
    if (acc > (UINT64_MAX - d) / 10) {
      ok = 0;
      break;
    }
    acc = acc * 10 + d;
  }
  uint64_t limit = neg ? (uint64_t)INT64_MAX + 1 : (uint64_t)INT64_MAX;
  if (ok && acc > limit) ok = 0;
  if (!ok) {
    fprintf(stderr, "uncaught exception: cannot parse `%.*s` as an Int64\n",
            (int)s.len, s.bytes);
    exit(70);
  }
  return neg ? (int64_t)(0ULL - acc) : (int64_t)acc;
}

/* The decimal float literal grammar of String.to_float64: an optional
   leading '-', integer digits, an optional '.' with its digits, and an
   optional exponent; nothing around them, finite value only. */
double emo_str_to_float64(emo_str s) {
  int64_t i = (s.len > 0 && s.bytes[0] == '-') ? 1 : 0;
  int64_t int_start = i;
  while (i < s.len && s.bytes[i] >= '0' && s.bytes[i] <= '9') i++;
  int ok = i > int_start;
  if (i < s.len && s.bytes[i] == '.') {
    i++;
    int64_t frac_start = i;
    while (i < s.len && s.bytes[i] >= '0' && s.bytes[i] <= '9') i++;
    if (i == frac_start) ok = 0;
  }
  if (ok && i < s.len && (s.bytes[i] == 'e' || s.bytes[i] == 'E')) {
    i++;
    if (i < s.len && (s.bytes[i] == '+' || s.bytes[i] == '-')) i++;
    int64_t exp_start = i;
    while (i < s.len && s.bytes[i] >= '0' && s.bytes[i] <= '9') i++;
    if (i == exp_start) ok = 0;
  }
  if (ok && i == s.len) {
    char *buf = emo_cstr_owned(s);
    char *end = NULL;
    double v = strtod(buf, &end);
    int good = end == buf + s.len && isfinite(v);
    free(buf);
    if (good) return v;
  }
  fprintf(stderr, "uncaught exception: cannot parse `%.*s` as a Float64\n",
          (int)s.len, s.bytes);
  exit(70);
}

emo_value emo_str_split(emo_str s, emo_str sep) {
  if (sep.len == 0) emo_fatal("the separator must not be empty");
  int64_t parts = 1;
  for (int64_t i = 0; i + sep.len <= s.len;)
    if (memcmp(s.bytes + i, sep.bytes, (size_t)sep.len) == 0) {
      parts++;
      i += sep.len;
    } else
      i++;
  emo_value *elems = emo_alloc((size_t)parts * sizeof(emo_value));
  int64_t count = 0, start = 0;
  for (int64_t i = 0; i + sep.len <= s.len;) {
    if (memcmp(s.bytes + i, sep.bytes, (size_t)sep.len) == 0) {
      elems[count++] =
          (uintptr_t)emo_box_str(emo_str_from_parts(s.bytes + start, i - start));
      i += sep.len;
      start = i;
    } else
      i++;
  }
  elems[count++] =
      (uintptr_t)emo_box_str(emo_str_from_parts(s.bytes + start, s.len - start));
  return emo_array_new(count, elems);
}

/* Every occurrence of the needle swapped for the replacement — left to
   right, never overlapping, the replacement never rescanned — the c
   runtime's split rule rejoined. An empty needle raises the
   interpreter's message. The bytes come off the arena; the caller
   boxes them. */
emo_str emo_str_replace(emo_str s, emo_str needle, emo_str with) {
  if (needle.len == 0) emo_fatal("the needle must not be empty");
  int64_t hits = 0;
  for (int64_t i = 0; i + needle.len <= s.len;)
    if (memcmp(s.bytes + i, needle.bytes, (size_t)needle.len) == 0) {
      hits++;
      i += needle.len;
    } else
      i++;
  int64_t grow = with.len - needle.len; /* per hit; may shrink */
  if (grow > 0 && hits > (INT64_MAX - s.len) / grow)
    abort(); /* length overflow */
  char *p = emo_alloc((size_t)(s.len + hits * grow));
  int64_t i = 0, o = 0;
  while (i < s.len) {
    if (i + needle.len <= s.len &&
        memcmp(s.bytes + i, needle.bytes, (size_t)needle.len) == 0) {
      memcpy(p + o, with.bytes, (size_t)with.len);
      o += with.len;
      i += needle.len;
    } else
      p[o++] = s.bytes[i++];
  }
  emo_str out = {s.len + hits * grow, p};
  return out;
}

EMO_NORETURN int64_t emo_unsupported(const char *what) {
  fprintf(stderr,
          "uncaught exception: %s is not supported on this target yet\n",
          what);
  exit(70);
}

emo_value emo_make_exception(emo_value message) {
  /* the Exception value IS the message cell; the claim passes through */
  return message;
}

emo_value emo_make_exception_data(emo_value message, emo_value data) {
  /* A non-empty data Map renders alongside the message — the
     interpreter's uncaught rule — and an empty one changes nothing.
     The construction never returns, so what the crash would read is
     exactly what renders here. One plain birth: the caller's wrapper
     pools the claim exactly once. */
  if (emo_map_length(data) == 0) return message;
  /* the fresh render is a plain birth: pool it, the pass-through path's
     claim is the message's own already-pooled one */
  emo_str m = emo_str_of(message);
  emo_str d = emo_to_string_dyn(data);
  int64_t len = m.len + 8 + d.len + 1; /* " (data: " then the close */
  emo_value v = emo_cell_new(EMO_STRING, 1 + (len + 7) / 8);
  uintptr_t *p = emo_payload(v);
  p[0] = (uintptr_t)len;
  memcpy(p + 1, m.bytes, (size_t)m.len);
  memcpy((char *)(p + 1) + m.len, " (data: ", 8);
  memcpy((char *)(p + 1) + m.len + 8, d.bytes, (size_t)d.len);
  ((char *)(p + 1))[len - 1] = ')';
  free((void *)d.bytes);
  return emo_autorelease(v);
}

/* ---- The integer core ---- */

int64_t emo_div_i64(int64_t a, int64_t b) {
  if (b == 0) emo_fatal("division by zero");
  if (a == INT64_MIN && b == -1) return INT64_MIN;
  return a / b;
}

int64_t emo_mod_i64(int64_t a, int64_t b) {
  if (b == 0) emo_fatal("division by zero");
  if (a == INT64_MIN && b == -1) return 0;
  return a % b;
}

/* ---- The systems layer ---- */

emo_value emo_bytes_new(int64_t len) {
  /* [header][len][bytes...] — the cell arrives zeroed; the explicit
     clear keeps the contract local to the constructor. */
  emo_value v = emo_cell_new(EMO_BYTES, 1 + (len + 7) / 8);
  uintptr_t *p = emo_payload(v);
  p[0] = (uintptr_t)len;
  memset(p + 1, 0, (size_t)len);
  return v;
}

int64_t emo_bytes_length(emo_value b) {
  b = emo_expect_kind(b, EMO_BYTES);
  return (int64_t)*emo_payload(b);
}

/* The borrowed view a `Bytes` foreign argument crosses as (D10): the
   cell's inline bytes, valid while the cell is alive — and the caller
   holds it for the call's duration. */
emo_bytes_view emo_bytes_view_build(emo_value b) {
  b = emo_expect_kind(b, EMO_BYTES);
  emo_bytes_view view = {(unsigned char *)(emo_payload(b) + 1),
                         (int64_t)*emo_payload(b)};
  return view;
}

static unsigned char *emo_bytes_ptr(emo_value b, int64_t i, int64_t width,
                                    const char *op) {
  b = emo_expect_kind(b, EMO_BYTES);
  int64_t n = (int64_t)*emo_payload(b);
  if (i < 0 || i + width > n) {
    fprintf(stderr,
            "runtime error: index %lld is out of bounds for a %s on a "
            "length-%lld Bytes\n",
            (long long)i, op, (long long)n);
    exit(70);
  }
  return (unsigned char *)(emo_payload(b) + 1) + i;
}

int64_t emo_bytes_get(emo_value b, int64_t i) {
  return (int64_t)*emo_bytes_ptr(b, i, 1, "get");
}

int64_t emo_bytes_set(emo_value b, int64_t i, int64_t v) {
  if (v < 0 || v > 255) {
    fprintf(stderr,
            "runtime error: byte value %lld is out of range for a byte "
            "(0-255)\n",
            (long long)v);
    exit(70);
  }
  *emo_bytes_ptr(b, i, 1, "set") = (unsigned char)v;
  return v;
}

/* `Byte.from_int64` is the checked constructor: the interpreter and the
   ocaml runtime answer E3004 on anything outside 0-255, and the c
   target's silent `(uint8_t)(x & 255)` was the one path that narrowed
   instead (CHECK.md, the raw-memory record's divergence (1)). The text
   is the interpreter's own. */
int64_t emo_byte_from_int64(int64_t v) {
  if (v < 0 || v > 255) {
    fprintf(stderr,
            "runtime error: `Byte.from_int64` needs a value in 0-255, "
            "got %lld\n",
            (long long)v);
    exit(70);
  }
  return v;
}

emo_value emo_bytes_of_str(emo_value s) {
  emo_str str = emo_str_of(s); /* a borrow: the cell outlives the call */
  emo_value v = emo_cell_new(EMO_BYTES, 1 + (str.len + 7) / 8);
  uintptr_t *p = emo_payload(v);
  p[0] = (uintptr_t)str.len;
  memcpy(p + 1, str.bytes, (size_t)str.len);
  return v;
}

emo_str emo_str_of_bytes(emo_value b) {
  b = emo_expect_kind(b, EMO_BYTES);
  uintptr_t *p = emo_payload(b);
  emo_str s = {(int64_t)p[0], (const char *)(p + 1)};
  return s;
}

/* The lowercase hex rendering: two characters per byte, no prefix — the
   same form hex.encode answers. A fresh String cell owns the
   text. */
emo_value emo_bytes_to_hex(emo_value b) {
  b = emo_expect_kind(b, EMO_BYTES);
  uintptr_t *p = emo_payload(b);
  int64_t n = (int64_t)p[0];
  emo_value v = emo_cell_new(EMO_STRING, 1 + (2 * n + 7) / 8);
  uintptr_t *q = emo_payload(v);
  q[0] = (uintptr_t)(2 * n);
  char *out = (char *)(q + 1);
  const unsigned char *src = (const unsigned char *)(p + 1);
  static const char digits[] = "0123456789abcdef";
  for (int64_t i = 0; i < n; i++) {
    out[2 * i] = digits[src[i] >> 4];
    out[2 * i + 1] = digits[src[i] & 15];
  }
  return v;
}

int64_t emo_bytes_get_u16_le(emo_value b, int64_t i) {
  unsigned char *p = emo_bytes_ptr(b, i, 2, "get_u16_le");
  return (int64_t)(p[0] | (p[1] << 8));
}

int64_t emo_bytes_get_u32_le(emo_value b, int64_t i) {
  unsigned char *p = emo_bytes_ptr(b, i, 4, "get_u32_le");
  uint32_t u = 0;
  for (int k = 3; k >= 0; k--) u = (u << 8) | p[k];
  return (int64_t)u;
}

int64_t emo_bytes_get_u64_le(emo_value b, int64_t i) {
  unsigned char *p = emo_bytes_ptr(b, i, 8, "get_u64_le");
  uint64_t u = 0;
  for (int k = 7; k >= 0; k--) u = (u << 8) | p[k];
  return (int64_t)u;
}

int64_t emo_bytes_set_u16_le(emo_value b, int64_t i, int64_t v) {
  unsigned char *p = emo_bytes_ptr(b, i, 2, "set_u16_le");
  uint16_t u = (uint16_t)v;
  for (int k = 0; k < 2; k++) p[k] = (unsigned char)((u >> (8 * k)) & 0xFF);
  return (int64_t)u;
}

int64_t emo_bytes_set_u32_le(emo_value b, int64_t i, int64_t v) {
  unsigned char *p = emo_bytes_ptr(b, i, 4, "set_u32_le");
  uint32_t u = (uint32_t)v;
  for (int k = 0; k < 4; k++) p[k] = (unsigned char)((u >> (8 * k)) & 0xFF);
  return (int64_t)u;
}

int64_t emo_bytes_set_u64_le(emo_value b, int64_t i, int64_t v) {
  unsigned char *p = emo_bytes_ptr(b, i, 8, "set_u64_le");
  uint64_t u = (uint64_t)v;
  for (int k = 0; k < 8; k++) p[k] = (unsigned char)((u >> (8 * k)) & 0xFF);
  return v;
}

int64_t emo_shl_i64(int64_t a, int64_t c) {
  if (c < 0) emo_fatal("shift count must be non-negative");
  if (c >= 64) return 0;
  return (int64_t)((uint64_t)a << c);
}

int64_t emo_shr_i64(int64_t a, int64_t c) {
  if (c < 0) emo_fatal("shift count must be non-negative");
  if (c >= 64) return a < 0 ? -1 : 0;
  return a >> c; /* arithmetic on gcc/clang */
}

int64_t emo_f64_bits(double d) {
  int64_t bits;
  memcpy(&bits, &d, sizeof bits);
  return bits;
}

double emo_f64_from_bits(int64_t bits) {
  double d;
  memcpy(&d, &bits, sizeof d);
  if (!isfinite(d)) emo_fatal("from_bits met a NaN payload");
  return d;
}

/* The float answers: every float operation hands back a finite binary64
   or the program refuses — an infinity or a NaN is not a value in Emo
   (the BEAM cannot hold one), so IEEE hardware never gets the last word.
   A zero divisor refuses with the evaluator's own sentence (E3005);
   arithmetic that leaves the range refuses with E3015. -0.0 compares
   equal to 0.0, the evaluator's own test. The remainder never leaves the
   range, so it checks the divisor alone. */
static double emo_f64_checked(double r) {
  if (!isfinite(r)) emo_fatal("float overflow");
  return r;
}

double emo_add_f64(double x, double y) {
  return emo_f64_checked(x + y);
}

double emo_sub_f64(double x, double y) {
  return emo_f64_checked(x - y);
}

double emo_mul_f64(double x, double y) {
  return emo_f64_checked(x * y);
}

double emo_div_f64(double x, double y) {
  if (y == 0.0) emo_fatal("division by zero");
  return emo_f64_checked(x / y);
}

double emo_fmod_f64(double x, double y) {
  if (y == 0.0) emo_fatal("division by zero");
  return fmod(x, y);
}

double emo_f64_sqrt(double x) { return emo_f64_checked(sqrt(x)); }
double emo_f64_floor(double x) { return floor(x); }
double emo_f64_ceil(double x) { return ceil(x); }
double emo_f64_trunc(double x) { return trunc(x); }

/* ---- the os module: synchronous POSIX syscalls ---- */

int64_t emo_os_getpid(void) { return (int64_t)getpid(); }

int64_t emo_os_getppid(void) { return (int64_t)getppid(); }

emo_value emo_os_fork(void) {
  int64_t pid = (int64_t)fork();
  if (pid < 0)
    return emo_os_fail("fork", "");
  return emo_os_ok(emo_box_i64(pid));
}

int64_t emo_os_waitpid(int64_t pid) {
  int st = 0;
  if (waitpid((pid_t)pid, &st, 0) < 0) {
    char buf[512];
    snprintf(buf, sizeof buf, "os: waitpid: %s", strerror(errno));
    emo_raise(emo_make_exception(emo_cell_from_cstr(buf)));
  }
  emo_value elems[2];
  elems[0] = emo_box_i64(pid);
  elems[1] = emo_box_i64((int64_t)st);
  return emo_tuple_new(2, elems);
}

emo_value emo_os_waitpid_nohang(int64_t pid) {
  int st = 0;
  pid_t r = waitpid((pid_t)pid, &st, WNOHANG);
  if (r < 0)
    return emo_os_fail("waitpid_nohang", "");
  emo_value elems[2];
  elems[0] = emo_box_i64((int64_t)r);
  elems[1] = emo_box_i64((int64_t)st);
  return emo_os_ok(emo_tuple_new(2, elems));
}

emo_value emo_os_pipe(void) {
  int fds[2];
  if (pipe(fds) != 0)
    return emo_os_fail("pipe", "");
  emo_value elems[2];
  elems[0] = emo_box_i64(fds[0]);
  elems[1] = emo_box_i64(fds[1]);
  return emo_os_ok(emo_tuple_new(2, elems));
}

int64_t emo_os_execv(emo_str path, emo_value argv) {
  char *p = emo_cstr_owned(path);
  int64_t count = emo_length(argv);
  char **argv_c = malloc(sizeof(char *) * (size_t)(count + 1));
  if (argv_c == NULL) abort();
  for (int64_t i = 0; i < count; i++) {
    argv_c[i] = emo_cstr_owned(emo_str_of(emo_index(argv, i)));
  }
  argv_c[count] = NULL;
  execv(p, argv_c);
  /* Failure is a data-driven value: the call returns (the value is
     discarded) — the fork child's cue to `_exit` (a raise here would
     run the parent's cleanup a second time). */
  for (int64_t i = 0; i < count; i++) free(argv_c[i]);
  free(argv_c);
  free(p);
  return 0;
}

void emo_os__exit(int64_t status) { _exit((int)status); }

emo_value emo_os_open_read(emo_str path) {
  char *p = emo_cstr_owned(path);
  int fd = open(p, O_RDONLY);
  if (fd < 0) {
    emo_value out = emo_os_fail("open", p);
    free(p);
    return out;
  }
  free(p);
  return emo_os_ok(emo_box_i64(fd));
}

emo_value emo_os_open_write(emo_str path) {
  char *p = emo_cstr_owned(path);
  int fd = open(p, O_WRONLY | O_CREAT | O_TRUNC, 0644);
  if (fd < 0) {
    emo_value out = emo_os_fail("open", p);
    free(p);
    return out;
  }
  free(p);
  return emo_os_ok(emo_box_i64(fd));
}

emo_value emo_os_open_append(emo_str path) {
  char *p = emo_cstr_owned(path);
  int fd = open(p, O_WRONLY | O_CREAT | O_APPEND, 0644);
  if (fd < 0) {
    emo_value out = emo_os_fail("open", p);
    free(p);
    return out;
  }
  free(p);
  return emo_os_ok(emo_box_i64(fd));
}

emo_value emo_os_lseek(int64_t fd, int64_t offset, int64_t whence) {
  if (whence < 0 || whence > 2) {
    return emo_os_fail("lseek", "bad whence");
  }
  int how = whence == 0 ? SEEK_SET : (whence == 1 ? SEEK_CUR : SEEK_END);
  off_t at = lseek((int)fd, (off_t)offset, how);
  if (at == (off_t)-1) {
    return emo_os_fail("lseek", "");
  }
  return emo_os_ok(emo_box_i64((int64_t)at));
}

emo_value emo_os_stat(emo_str path) {
  char *p = emo_cstr_owned(path);
  struct stat st;
  if (stat(p, &st) != 0) {
    emo_value out = emo_os_fail("stat", p);
    free(p);
    return out;
  }
  free(p);
  emo_value elems[5];
  elems[0] = emo_box_i64(S_ISDIR(st.st_mode) ? 1 : 0);
  elems[1] = emo_box_i64((int64_t)st.st_size);
  elems[2] = emo_box_i64((int64_t)st.st_atime * 1000);
  elems[3] = emo_box_i64((int64_t)st.st_mtime * 1000);
  elems[4] = emo_box_i64((int64_t)st.st_ctime * 1000);
  return emo_os_ok(emo_tuple_new(5, elems));
}

emo_value emo_os_read(int64_t fd, int64_t n) {
  if (n <= 0)
    return emo_os_ok(emo_box_str((emo_str){0, ""}));
  char *buf = malloc((size_t)n);
  if (buf == NULL) abort();
  ssize_t got = read((int)fd, buf, (size_t)n);
  if (got < 0) {
    free(buf);
    return emo_os_fail("read", "");
  }
  emo_value out = emo_box_str((emo_str){(int64_t)got, buf});
  free(buf);
  return emo_os_ok(out);
}

emo_value emo_os_write(int64_t fd, emo_str data) {
  ssize_t put = write((int)fd, data.bytes, (size_t)data.len);
  if (put < 0)
    return emo_os_fail("write", "");
  return emo_os_ok(emo_box_i64((int64_t)put));
}

emo_value emo_os_close(int64_t fd) {
  if (close((int)fd) != 0)
    return emo_os_fail("close", "");
  return emo_os_ok(emo_box_i64(0));
}

static int emo_os_cmp_cstr(const void *a, const void *b) {
  return strcmp(*(const char **)a, *(const char **)b);
}

emo_value emo_os_list_dir(emo_str path) {
  char *p = emo_cstr_owned(path);
  DIR *d = opendir(p);
  if (d == NULL) {
    emo_value out = emo_os_fail("opendir", p);
    free(p);
    return out;
  }
  free(p);
  size_t count = 0;
  struct dirent *ent;
  while ((ent = readdir(d)) != NULL) {
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0)
      continue;
    count++;
  }
  size_t slot = count > 0 ? count : 1;
  char **names = malloc(sizeof(char *) * slot);
  if (names == NULL) abort();
  rewinddir(d);
  size_t i = 0;
  while ((ent = readdir(d)) != NULL) {
    if (strcmp(ent->d_name, ".") == 0 || strcmp(ent->d_name, "..") == 0)
      continue;
    names[i] = strdup(ent->d_name);
    if (names[i] == NULL) abort();
    i++;
  }
  closedir(d);
  qsort(names, count, sizeof(char *), emo_os_cmp_cstr);
  emo_value *elems = malloc(sizeof(emo_value) * slot);
  if (elems == NULL) abort();
  for (size_t k = 0; k < count; k++) {
    elems[k] = emo_cell_from_cstr(names[k]);
    free(names[k]);
  }
  free(names);
  emo_value out = emo_array_new((int64_t)count, elems);
  free(elems);
  return emo_os_ok(out);
}

emo_value emo_os_mkdir(emo_str path) {
  char *p = emo_cstr_owned(path);
  int rc = mkdir(p, 0755);
  if (rc != 0) {
    emo_value out = emo_os_fail("mkdir", p);
    free(p);
    return out;
  }
  free(p);
  return emo_os_ok(emo_box_i64(0));
}

emo_value emo_os_rmdir(emo_str path) {
  char *p = emo_cstr_owned(path);
  int rc = rmdir(p);
  if (rc != 0) {
    emo_value out = emo_os_fail("rmdir", p);
    free(p);
    return out;
  }
  free(p);
  return emo_os_ok(emo_box_i64(0));
}

emo_value emo_os_unlink(emo_str path) {
  char *p = emo_cstr_owned(path);
  int rc = unlink(p);
  if (rc != 0) {
    emo_value out = emo_os_fail("unlink", p);
    free(p);
    return out;
  }
  free(p);
  return emo_os_ok(emo_box_i64(0));
}

emo_value emo_os_rename(emo_str old_path, emo_str new_path) {
  char *o = emo_cstr_owned(old_path);
  char *n = emo_cstr_owned(new_path);
  int rc = rename(o, n);
  if (rc != 0) {
    emo_value out = emo_os_fail("rename", o);
    free(o);
    free(n);
    return out;
  }
  free(o);
  free(n);
  return emo_os_ok(emo_box_i64(0));
}

emo_value emo_os_getcwd(void) {
  char buf[4096];
  if (getcwd(buf, sizeof buf) == NULL) emo_fatal("getcwd failed");
  return emo_box_str((emo_str){(int64_t)strlen(buf), buf});
}

emo_value emo_os_chdir(emo_str path) {
  char *p = emo_cstr_owned(path);
  int rc = chdir(p);
  if (rc != 0) {
    emo_value out = emo_os_fail("chdir", p);
    free(p);
    return out;
  }
  free(p);
  return emo_os_ok(emo_box_i64(0));
}

emo_value emo_os_dup2(int64_t old_fd, int64_t new_fd) {
  if (dup2((int)old_fd, (int)new_fd) < 0)
    return emo_os_fail("dup2", "");
  return emo_os_ok(emo_box_i64(0));
}

emo_value emo_os_execvp(emo_str file, emo_value argv) {
  char *f = emo_cstr_owned(file);
  int64_t count = emo_length(argv);
  char **argv_c = malloc(sizeof(char *) * (size_t)(count + 1));
  if (argv_c == NULL) abort();
  for (int64_t i = 0; i < count; i++) {
    argv_c[i] = emo_cstr_owned(emo_str_of(emo_index(argv, i)));
  }
  argv_c[count] = NULL;
  execvp(f, argv_c);
  /* Failure is the data-driven value: the errno reason names itself,
     byte-identical with the interpreter's os_result — the fork
     child's cue to `_exit`. Success never reaches this. */
  for (int64_t i = 0; i < count; i++) free(argv_c[i]);
  free(argv_c);
  free(f);
  return emo_os_fail("execvp", "");
}

bool emo_os_isatty(int64_t fd) { return isatty((int)fd) == 1; }

/* The process's own arguments, captured at main so `emo_os_argv` can
   answer them as the cell they are. */
static int emo_argc = 0;
static char **emo_argv = NULL;

void emo_args_set(int argc, char **argv) {
  emo_argc = argc;
  emo_argv = argv;
}

emo_value emo_os_argv(void) {
  int count = emo_argc > 0 ? emo_argc : 0;
  size_t slot = count > 0 ? (size_t)count : 1;
  emo_value *elems = malloc(sizeof(emo_value) * slot);
  if (elems == NULL) abort();
  for (int i = 0; i < count; i++) elems[i] = emo_cell_from_cstr(emo_argv[i]);
  emo_value out = emo_array_new((int64_t)count, elems);
  free(elems);
  return out;
}

emo_value emo_os_getenv(emo_str name) {
  char *n = emo_cstr_owned(name);
  const char *v = getenv(n);
  if (v == NULL) {
    /* The unset answer is written by hand — the interpreter's own
       reason, not strerror's errno. */
    char buf[512];
    snprintf(buf, sizeof buf, "os: getenv %s: is not set", n);
    free(n);
    return emo_os_pair("error", emo_box_str(emo_str_from_cstr(buf)));
  }
  free(n);
  return emo_os_ok(emo_box_str(emo_str_from_cstr(v)));
}

emo_value emo_os_setenv(emo_str name, emo_str value) {
  char *n = emo_cstr_owned(name);
  char *v = emo_cstr_owned(value);
  int rc = setenv(n, v, 1);
  if (rc != 0) {
    emo_value out = emo_os_fail("setenv", n);
    free(n);
    free(v);
    return out;
  }
  free(n);
  free(v);
  return emo_os_ok(emo_box_i64(0));
}

emo_value emo_os_unsetenv(emo_str name) {
  char *n = emo_cstr_owned(name);
  int rc = unsetenv(n);
  if (rc != 0) {
    emo_value out = emo_os_fail("unsetenv", n);
    free(n);
    return out;
  }
  free(n);
  return emo_os_ok(emo_box_i64(0));
}

/* The signal dispositions: the classic range rides ahead of the call so
   an out-of-range number answers the same reason text the interpreter
   prints, not the platform's EINVAL text. */
static emo_value emo_signal_fail(const char *what, int64_t sig) {
  char buf[512];
  snprintf(buf, sizeof buf, "os: %s %lld: invalid signal", what,
           (long long)sig);
  return emo_os_pair("error", emo_box_str(emo_str_from_cstr(buf)));
}

emo_value emo_os_signal_ignore(int64_t sig) {
  if (sig < 1 || sig > 31) return emo_signal_fail("signal_ignore", sig);
  signal((int)sig, SIG_IGN);
  return emo_os_ok(emo_box_i64(0));
}

/* Sends sig to pid — or its negative, the whole process group with
   that id. The classic range rides ahead of the call, the signal_*
   discipline: an out-of-range number answers the same fixed reason the
   interpreter does, not strerror's whim. */
emo_value emo_os_kill(int64_t pid, int64_t sig) {
  if (sig < 1 || sig > 31) return emo_signal_fail("kill", sig);
  if (kill((pid_t)pid, (int)sig) < 0) return emo_os_fail("kill", "");
  return emo_os_ok(emo_box_i64(0));
}

emo_value emo_os_setpgid(int64_t pid, int64_t pgid) {
  if (setpgid((pid_t)pid, (pid_t)pgid) < 0) return emo_os_fail("setpgid", "");
  return emo_os_ok(emo_box_i64(0));
}

/* The terminal tier: tty_raw puts the descriptor's terminal into raw
   mode — cfmakeraw, the portable door on macOS and glibc/musl alike —
   and answers the state that was there as opaque words, one int per
   eight bytes of the kernel's struct termios; tty_restore hands the
   words back. The blob answers to the same runtime that made it (the
   c target's and the interpreter's encodings never cross), the bytes
   read nowhere outside the pair, and the failures answer as the
   (R.error, reason) value with the errno text — byte-identical with
   the interpreter's os_result. */
#define EMO_TERMIOS_WORDS ((int)((sizeof(struct termios) + 7) / 8))

emo_value emo_os_tty_raw(int64_t fd) {
  struct termios t;
  if (tcgetattr((int)fd, &t) != 0) return emo_os_fail("tty_raw", "");
  struct termios saved = t;
  cfmakeraw(&t);
  if (tcsetattr((int)fd, TCSADRAIN, &t) != 0)
    return emo_os_fail("tty_raw", "");
  int64_t words[EMO_TERMIOS_WORDS];
  unsigned char bytes[sizeof(struct termios)];
  memcpy(bytes, &saved, sizeof(struct termios));
  for (int i = 0; i < EMO_TERMIOS_WORDS; i++) {
    int lo = i * 8;
    int span = (int)sizeof(struct termios) - lo < 8
                   ? (int)sizeof(struct termios) - lo
                   : 8;
    int64_t w = 0;
    memcpy(&w, bytes + lo, (size_t)span);
    words[i] = w;
  }
  emo_value elems[EMO_TERMIOS_WORDS];
  for (int i = 0; i < EMO_TERMIOS_WORDS; i++) elems[i] = emo_box_i64(words[i]);
  return emo_os_ok(emo_array_new(EMO_TERMIOS_WORDS, elems));
}

emo_value emo_os_tty_restore(int64_t fd, emo_value saved) {
  if (emo_length(saved) != EMO_TERMIOS_WORDS) {
    errno = EINVAL;
    return emo_os_fail("tty_restore", "");
  }
  int64_t words[EMO_TERMIOS_WORDS];
  for (int i = 0; i < EMO_TERMIOS_WORDS; i++)
    words[i] = emo_unbox_i64(emo_index(saved, i));
  struct termios t;
  unsigned char bytes[sizeof(struct termios)];
  memset(bytes, 0, sizeof bytes);
  for (int i = 0; i < EMO_TERMIOS_WORDS; i++) {
    int lo = i * 8;
    int span = (int)sizeof(struct termios) - lo < 8
                   ? (int)sizeof(struct termios) - lo
                   : 8;
    memcpy(bytes + lo, &words[i], (size_t)span);
  }
  memcpy(&t, bytes, sizeof(struct termios));
  if (tcsetattr((int)fd, TCSADRAIN, &t) != 0)
    return emo_os_fail("tty_restore", "");
  return emo_os_ok(emo_box_i64(0));
}

emo_value emo_os_signal_default(int64_t sig) {
  if (sig < 1 || sig > 31) return emo_signal_fail("signal_default", sig);
  signal((int)sig, SIG_DFL);
  return emo_os_ok(emo_box_i64(0));
}

/* ---- the time package: the clock doors and the sleep park ----

   The wall clock answers UTC epoch milliseconds — the coarsest
   resolution every hosted target's wall clock honestly carries — and
   the monotonic clock nanoseconds. The clocks themselves live above
   the scheduler, which sleeps toward the nearest deadline. Sleep parks
   the fiber: the process records its deadline, the scheduler waits
   toward it when the run queue empties, and the wake re-queues the
   fiber. A message queues in the process's mailbox and waits for the
   wake — send never wakes a sleeper. */

void emo_time_sleep_ms(int64_t ms) {
  if (ms <= 0) return;
  if (getenv("EMO_TRACE"))
    fprintf(stderr, "[trace] sleep %lld (pid %lld)\n", (long long)ms,
            (long long)emo_current->pid);
  emo_current->wait_until = emo_time_mono_ms() + ms;
  emo_current->blocked = 1;
  swapcontext(&emo_current->ctx, &emo_sched_ctx);
}

/* ---- The dynamic builtin send ----

   A method call whose receiver the checker could not type (the value
   crossed a module boundary) may name an instance method, a String
   method, a socket method, or a List method. An instance answers
   through its vtable — these names may be that very method — and only
   a non-instance falls to the builtin that owns the name. The receiver
   is evaluated once, here. */

typedef struct {
  const char *name;
  int64_t arity;
  emo_value (*fn)(emo_value recv, const emo_value *args);
} emo_builtin_method;

static emo_value emo_bm_substring(emo_value recv, const emo_value *args) {
  return emo_box_str(emo_str_substring(emo_str_of(recv),
                                       emo_unbox_i64(args[0]),
                                       emo_unbox_i64(args[1])));
}

static emo_value emo_bm_index_of(emo_value recv, const emo_value *args) {
  return emo_box_i64(emo_str_index_of(emo_str_of(recv), emo_str_of(args[0])));
}

static emo_value emo_bm_starts_with(emo_value recv, const emo_value *args) {
  return emo_vbool(
      emo_str_starts_with(emo_str_of(recv), emo_str_of(args[0])));
}

static emo_value emo_bm_ends_with(emo_value recv, const emo_value *args) {
  return emo_vbool(
      emo_str_ends_with(emo_str_of(recv), emo_str_of(args[0])));
}

static emo_value emo_bm_contains(emo_value recv, const emo_value *args) {
  return emo_vbool(
      emo_str_contains(emo_str_of(recv), emo_str_of(args[0])));
}

static emo_value emo_bm_lower(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_box_str(emo_str_lower(emo_str_of(recv)));
}

static emo_value emo_bm_upper(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_box_str(emo_str_upper(emo_str_of(recv)));
}

static emo_value emo_bm_trim(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_box_str(emo_str_trim(emo_str_of(recv)));
}

static emo_value emo_bm_to_int64(emo_value recv, const emo_value *args) {
  (void)args;
  /* a Char immediate is not a cell: its code point is the answer */
  if ((recv & 7) == 0b011) return emo_box_i64((int64_t)emo_char_of(recv));
  if ((recv & 7) == 0b101) return emo_box_i64((int64_t)emo_byte_of(recv));
  switch (emo_cell_kind(recv)) {
    case EMO_FLOAT64:
      return emo_box_i64((int64_t)emo_unbox_f64(recv));
    case EMO_INT64:
      return emo_retain(recv); /* the pass-through is a claim, like every
                                  builtin answer */
    default:
      return emo_box_i64(emo_str_to_int64(emo_str_of(recv)));
  }
}

static emo_value emo_bm_split(emo_value recv, const emo_value *args) {
  return emo_str_split(emo_str_of(recv), emo_str_of(args[0]));
}

static emo_value emo_bm_string_replace(emo_value recv,
                                       const emo_value *args) {
  return emo_box_str(emo_str_replace(emo_str_of(recv), emo_str_of(args[0]),
                                     emo_str_of(args[1])));
}

static emo_value emo_bm_chars(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_cell_chars(recv);
}

static emo_value emo_bm_read_line(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_net_read_line(emo_unbox_tcp_conn(recv));
}

static emo_value emo_bm_read_exactly(emo_value recv, const emo_value *args) {
  return emo_net_read_exactly(emo_unbox_tcp_conn(recv),
                              emo_unbox_i64(args[0]));
}

static emo_value emo_bm_read_all(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_net_read_all(emo_unbox_tcp_conn(recv));
}

static emo_value emo_bm_write(emo_value recv, const emo_value *args) {
  return emo_net_write(emo_unbox_tcp_conn(recv), emo_str_of(args[0]));
}

static emo_value emo_bm_close(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_net_close(emo_unbox_handle(recv), emo_cell_kind(recv));
}

static emo_value emo_bm_set_timeout(emo_value recv, const emo_value *args) {
  int64_t fd = emo_unbox_handle(recv);
  return emo_box_kind(
      emo_cell_kind(recv),
      emo_net_set_timeout(fd, emo_unbox_f64(args[0])));
}

static emo_value emo_bm_accept(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_net_accept(emo_unbox_tcp_listener(recv));
}

static emo_value emo_bm_port(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_box_i64(emo_net_port(emo_unbox_handle(recv)));
}

static emo_value emo_bm_push_front(emo_value recv, const emo_value *args) {
  return emo_list_push_front(recv, args[0]);
}

static emo_value emo_bm_push_back(emo_value recv, const emo_value *args) {
  return emo_list_push_back(recv, args[0]);
}

static emo_value emo_bm_pop_front(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_list_pop_front(recv);
}

static emo_value emo_bm_pop_back(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_list_pop_back(recv);
}

static emo_value emo_bm_length(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_box_i64(emo_length(recv));
}

static emo_value emo_bm_to_string(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_to_string_cell(recv); /* the answer is a cell */
}

/* The atomic family: the receiver's own kind guards every arm. */
static emo_value emo_bm_atomic_load(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_atomic_load(recv);
}

static emo_value emo_bm_atomic_store(emo_value recv, const emo_value *args) {
  emo_value r = emo_atomic_store(recv, args[0]);
  return emo_retain(r); /* the table's contract: every arm hands a claim */
}

static emo_value emo_bm_atomic_exchange(emo_value recv,
                                        const emo_value *args) {
  return emo_atomic_exchange(recv, args[0]);
}

static emo_value emo_bm_atomic_compare_exchange(emo_value recv,
                                                const emo_value *args) {
  return emo_atomic_compare_exchange(recv, args[0], args[1]);
}

static emo_value emo_bm_atomic_fetch_add(emo_value recv,
                                         const emo_value *args) {
  return emo_atomic_fetch_add(recv, args[0]);
}

static emo_value emo_bm_atomic_fetch_sub(emo_value recv,
                                         const emo_value *args) {
  return emo_atomic_fetch_sub(recv, args[0]);
}

static emo_value emo_bm_atomic_fetch_and(emo_value recv,
                                         const emo_value *args) {
  return emo_atomic_fetch_and(recv, args[0]);
}

static emo_value emo_bm_atomic_fetch_or(emo_value recv,
                                        const emo_value *args) {
  return emo_atomic_fetch_or(recv, args[0]);
}

static emo_value emo_bm_atomic_fetch_xor(emo_value recv,
                                         const emo_value *args) {
  return emo_atomic_fetch_xor(recv, args[0]);
}

/* The gradual call sites dispatch through the name/arity table when the
   checker could not pin the receiver; the payload's own kind picks the
   family — a Map and Bytes share the `get`/`set` spellings but not the
   mechanics. */
static emo_value emo_bm_get(emo_value recv, const emo_value *args) {
  if (emo_cell_kind(recv) == EMO_MAP) return emo_map_get(recv, args[0]);
  if (emo_cell_kind(recv) == EMO_BUILDER)
    return emo_builder_get(recv, emo_unbox_i64(args[0]));
  return emo_box_i64(emo_bytes_get(recv, emo_unbox_i64(args[0])));
}

static emo_value emo_bm_push(emo_value recv, const emo_value *args) {
  return emo_builder_push(recv, args[0]);
}

static emo_value emo_bm_to_array(emo_value recv, const emo_value *args) {
  (void)args;
  if (emo_cell_kind(recv) == EMO_LIST) return emo_list_to_array(recv);
  return emo_builder_to_array(recv);
}

static emo_value emo_bm_set(emo_value recv, const emo_value *args) {
  if (emo_cell_kind(recv) == EMO_MAP)
    return emo_map_set(recv, args[0], args[1]);
  return emo_box_i64(
      emo_bytes_set(recv, emo_unbox_i64(args[0]), emo_unbox_i64(args[1])));
}

static emo_value emo_bm_get_u16_le(emo_value recv, const emo_value *args) {
  return emo_box_i64(emo_bytes_get_u16_le(recv, emo_unbox_i64(args[0])));
}

static emo_value emo_bm_get_u32_le(emo_value recv, const emo_value *args) {
  return emo_box_i64(emo_bytes_get_u32_le(recv, emo_unbox_i64(args[0])));
}

static emo_value emo_bm_get_u64_le(emo_value recv, const emo_value *args) {
  return emo_box_i64(emo_bytes_get_u64_le(recv, emo_unbox_i64(args[0])));
}

static emo_value emo_bm_set_u16_le(emo_value recv, const emo_value *args) {
  return emo_box_i64(emo_bytes_set_u16_le(
      recv, emo_unbox_i64(args[0]), emo_unbox_i64(args[1])));
}

static emo_value emo_bm_set_u32_le(emo_value recv, const emo_value *args) {
  return emo_box_i64(emo_bytes_set_u32_le(
      recv, emo_unbox_i64(args[0]), emo_unbox_i64(args[1])));
}

static emo_value emo_bm_set_u64_le(emo_value recv, const emo_value *args) {
  return emo_box_i64(emo_bytes_set_u64_le(
      recv, emo_unbox_i64(args[0]), emo_unbox_i64(args[1])));
}

static emo_value emo_bm_has(emo_value recv, const emo_value *args) {
  return emo_vbool(emo_map_has(recv, args[0]));
}

static emo_value emo_bm_remove(emo_value recv, const emo_value *args) {
  return emo_map_remove(recv, args[0]);
}

static emo_value emo_bm_keys(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_map_keys(recv);
}

static emo_value emo_bm_values(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_map_values(recv);
}

static emo_value emo_bm_read(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_box_read(recv);
}

static emo_value emo_bm_replace(emo_value recv, const emo_value *args) {
  return emo_box_replace(recv, args[0]);
}

static emo_value emo_bm_append(emo_value recv, const emo_value *args) {
  return emo_array_append(recv, args[0]);
}

/* The dynamic send has no static element type to hand the sort, so the
   first element's runtime shape picks the compare the way the
   interpreter's own dispatch reads the values; an empty array never
   compares and takes any mode. */
static int64_t emo_sort_mode_of(emo_value arr) {
  int64_t n = emo_length(arr);
  if (n == 0) return 0;
  uintptr_t v = emo_payload(arr)[1];
  if ((v & 7) == 0b001) return 5; /* Bool */
  if ((v & 7) == 0b011) return 4; /* Char */
  if ((v & 7) == 0b101) return 3; /* Byte */
  if ((v & 7) == 0) {
    uintptr_t k = emo_cell_kind(v);
    if (k == EMO_FLOAT64) return 1;
    if (k == EMO_STRING) return 2;
    if (k == EMO_INT64) return 0; /* a Byte rides the Int64 cell */
  }
  return 0;
}

static emo_value emo_bm_sort(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_array_sort(recv, emo_sort_mode_of(recv));
}

static emo_value emo_bm_to_bytes(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_bytes_of_str(recv);
}

static emo_value emo_bm_to_hex(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_bytes_to_hex(recv);
}

static emo_value emo_bm_to_bits(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_box_i64(emo_f64_bits(emo_unbox_f64(recv)));
}

static emo_value emo_bm_to_float64(emo_value recv, const emo_value *args) {
  (void)args;
  if (emo_cell_kind(recv) == EMO_STRING)
    return emo_box_f64(emo_str_to_float64(emo_str_of(recv)));
  return emo_box_f64((double)emo_unbox_i64(recv));
}

static emo_value emo_bm_sqrt(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_box_f64(emo_f64_sqrt(emo_unbox_f64(recv)));
}

static emo_value emo_bm_floor(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_box_f64(emo_f64_floor(emo_unbox_f64(recv)));
}

static emo_value emo_bm_ceil(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_box_f64(emo_f64_ceil(emo_unbox_f64(recv)));
}

static emo_value emo_bm_trunc(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_box_f64(emo_f64_trunc(emo_unbox_f64(recv)));
}

static emo_value emo_bm_to_byte(emo_value recv, const emo_value *args) {
  (void)args;
  return emo_vbyte((uint8_t)(emo_unbox_i64(recv) & 255));
}

static const emo_builtin_method emo_builtin_methods[] = {
    {"substring", 2, emo_bm_substring},
    {"index_of", 1, emo_bm_index_of},
    {"starts_with?", 1, emo_bm_starts_with},
    {"ends_with?", 1, emo_bm_ends_with},
    {"contains?", 1, emo_bm_contains},
    {"lower", 0, emo_bm_lower},
    {"upper", 0, emo_bm_upper},
    {"trim", 0, emo_bm_trim},
    {"to_int64", 0, emo_bm_to_int64},
    {"split", 1, emo_bm_split},
    {"replace", 2, emo_bm_string_replace},
    {"chars", 0, emo_bm_chars},
    {"read_line", 0, emo_bm_read_line},
    {"read_exactly", 1, emo_bm_read_exactly},
    {"read_all", 0, emo_bm_read_all},
    {"write", 1, emo_bm_write},
    {"close", 0, emo_bm_close},
    {"set_timeout", 1, emo_bm_set_timeout},
    {"accept", 0, emo_bm_accept},
    {"port", 0, emo_bm_port},
    {"push_front", 1, emo_bm_push_front},
    {"push_back", 1, emo_bm_push_back},
    {"pop_front", 0, emo_bm_pop_front},
    {"pop_back", 0, emo_bm_pop_back},
    {"push", 1, emo_bm_push},
    {"to_array", 0, emo_bm_to_array},
    {"length", 0, emo_bm_length},
    {"to_string", 0, emo_bm_to_string},
    {"load", 0, emo_bm_atomic_load},
    {"store", 1, emo_bm_atomic_store},
    {"exchange", 1, emo_bm_atomic_exchange},
    {"compare_exchange", 2, emo_bm_atomic_compare_exchange},
    {"fetch_add", 1, emo_bm_atomic_fetch_add},
    {"fetch_sub", 1, emo_bm_atomic_fetch_sub},
    {"fetch_and", 1, emo_bm_atomic_fetch_and},
    {"fetch_or", 1, emo_bm_atomic_fetch_or},
    {"fetch_xor", 1, emo_bm_atomic_fetch_xor},
    {"get", 1, emo_bm_get},
    {"set", 2, emo_bm_set},
    {"get_u16_le", 1, emo_bm_get_u16_le},
    {"get_u32_le", 1, emo_bm_get_u32_le},
    {"get_u64_le", 1, emo_bm_get_u64_le},
    {"set_u16_le", 2, emo_bm_set_u16_le},
    {"set_u32_le", 2, emo_bm_set_u32_le},
    {"set_u64_le", 2, emo_bm_set_u64_le},
    {"has", 1, emo_bm_has},
    {"remove", 1, emo_bm_remove},
    {"keys", 0, emo_bm_keys},
    {"values", 0, emo_bm_values},
    {"read", 0, emo_bm_read},
    {"replace", 1, emo_bm_replace},
    {"append", 1, emo_bm_append},
    {"sort", 0, emo_bm_sort},
    {"to_bytes", 0, emo_bm_to_bytes},
    {"to_hex", 0, emo_bm_to_hex},
    {"to_bits", 0, emo_bm_to_bits},
    {"to_byte", 0, emo_bm_to_byte},
    {"to_float64", 0, emo_bm_to_float64},
    {"sqrt", 0, emo_bm_sqrt},
    {"floor", 0, emo_bm_floor},
    {"ceil", 0, emo_bm_ceil},
    {"trunc", 0, emo_bm_trunc},
};

emo_value emo_dynamic_builtin(emo_value recv, const char *name, int64_t arity,
                              const emo_value *args) {
  if (emo_is_instance(recv))
    return emo_send(recv, name, arity, args);
  for (size_t i = 0; i < sizeof emo_builtin_methods / sizeof *emo_builtin_methods;
       i++) {
    const emo_builtin_method *m = &emo_builtin_methods[i];
    if ((int64_t)m->arity == arity && strcmp(m->name, name) == 0)
      return m->fn(recv, args); /* every builtin hands the caller a claim */
  }
  fprintf(stderr, "runtime error: message not understood: %s/%lld\n", name,
          (long long)arity);
  exit(70);
}

/* ---- The GC heap (docs/gc-heap.md) ----

   One arena of words; the machine object model the collector in Emo
   manages. Blocks are bound ranges the allocator — the gc package's
   own free list, in Emo, compiled by this same compiler — carves and
   releases through these doors. A handle carries the header's offset
   and the block's generation: (gen << 42) | (offset << 1) | 1. The
   header word at slot 0 packs magic, kind, generation, the mark bit,
   and the logical size; the data sits in slots 1..n. The refcounting
   runtime needs no weak registry: a Ref cell that dies unlinks itself
   at its release, and the root set is exact. */

#define EMO_GC_KIND_STRUCT 1
#define EMO_GC_KIND_ARRAY 2
#define EMO_GC_KIND_FLOATS 3
#define EMO_GC_ARENA_CAP (1ll << 41)
#define EMO_GC_BLOCK_CAP (1ll << 23)
#define EMO_GC_MAGIC ((int64_t)0xC0DE << 48)
#define EMO_GC_MARK_BIT (1ll << 23)
#define EMO_GC_SIZE_MASK ((1ll << 23) - 1)
#define EMO_GC_GEN_MASK ((1ll << 22) - 1)
#define EMO_GC_OFFSET_MASK ((1ll << 41) - 1)

static int64_t *emo_gc_arena = NULL;
static int64_t emo_gc_arena_len = 0;

typedef struct {
  int64_t offset, kind, size, gen;
} emo_gc_block_t;

static emo_gc_block_t *emo_gc_bound = NULL;
static int64_t emo_gc_bound_n = 0, emo_gc_bound_cap = 0;

static emo_value *emo_gc_roots = NULL;
static int64_t emo_gc_roots_n = 0, emo_gc_roots_cap = 0;

static void emo_gc_fail(const char *msg) {
  emo_raise(emo_make_exception(emo_cell_from_cstr(msg)));
}

static void emo_gc_root_link(emo_value r) {
  if (emo_gc_roots_n == emo_gc_roots_cap) {
    emo_gc_roots_cap = emo_gc_roots_cap ? emo_gc_roots_cap * 2 : 16;
    emo_gc_roots = realloc(emo_gc_roots, emo_gc_roots_cap * sizeof(emo_value));
  }
  emo_retain(r); /* the registry's own claim keeps the cell alive */
  emo_gc_roots[emo_gc_roots_n++] = r;
}

void emo_gc_root_unlink(emo_value r) {
  for (int64_t i = 0; i < emo_gc_roots_n; i++) {
    if (emo_gc_roots[i] == r) {
      emo_gc_roots[i] = emo_gc_roots[--emo_gc_roots_n];
      emo_release(r); /* the registry's claim drops */
      return;
    }
  }
}

static int64_t emo_gc_bound_find(int64_t offset) {
  for (int64_t i = 0; i < emo_gc_bound_n; i++)
    if (emo_gc_bound[i].offset == offset) return i;
  return -1;
}

/* inserts keeping the array sorted by offset — heap_blocks answers
   the address order, and the overlap checks stay a neighbor scan */
static int64_t emo_gc_bound_insert(emo_gc_block_t b) {
  if (emo_gc_bound_n == emo_gc_bound_cap) {
    emo_gc_bound_cap = emo_gc_bound_cap ? emo_gc_bound_cap * 2 : 16;
    emo_gc_bound = realloc(emo_gc_bound, emo_gc_bound_cap * sizeof(emo_gc_block_t));
  }
  int64_t i = emo_gc_bound_n;
  while (i > 0 && emo_gc_bound[i - 1].offset > b.offset) {
    emo_gc_bound[i] = emo_gc_bound[i - 1];
    i--;
  }
  emo_gc_bound[i] = b;
  emo_gc_bound_n++;
  return i;
}

static void emo_gc_bound_remove_at(int64_t i) {
  for (int64_t j = i + 1; j < emo_gc_bound_n; j++)
    emo_gc_bound[j - 1] = emo_gc_bound[j];
  emo_gc_bound_n--;
}

static int64_t emo_gc_handle_of(int64_t offset, int64_t gen) {
  return (gen << 42) | (offset << 1) | 1;
}

static int64_t emo_gc_next_gen(int64_t offset) {
  int64_t i = emo_gc_bound_find(offset);
  if (i < 0) return 1;
  int64_t g = emo_gc_bound[i].gen + 1;
  return g > EMO_GC_GEN_MASK ? 1 : g;
}

/* resolves a handle to its bound block, loudly otherwise */
static emo_gc_block_t *emo_gc_live(int64_t h) {
  if ((h & 1) == 0)
    emo_gc_fail("the heap refuses an even word — a handle is odd");
  int64_t offset = ((uint64_t)h >> 1) & EMO_GC_OFFSET_MASK;
  int64_t gen = (uint64_t)h >> 42;
  int64_t i = emo_gc_bound_find(offset);
  if (i < 0) emo_gc_fail("the heap refuses a handle that names no live block");
  if (emo_gc_bound[i].gen != gen)
    emo_gc_fail("the heap refuses a stale handle — the binding has moved on");
  return &emo_gc_bound[i];
}

static int64_t emo_gc_header_of(int64_t kind, int64_t gen, int64_t size) {
  return EMO_GC_MAGIC | (kind << 46) | (gen << 24) | size;
}

int64_t emo_gc_heap_new(int64_t words) {
  if (emo_gc_arena != NULL)
    emo_gc_fail("heap_new makes one arena per run");
  if (words < 0) emo_gc_fail("the GC heap refuses a negative size");
  if (words >= EMO_GC_ARENA_CAP)
    emo_gc_fail("the arena is past the GC heap's size guard");
  emo_gc_arena = calloc((size_t)words, sizeof(int64_t));
  emo_gc_arena_len = words;
  return words;
}

int64_t emo_gc_heap_load(int64_t addr) {
  if (emo_gc_arena == NULL || addr < 0 || addr >= emo_gc_arena_len)
    emo_gc_fail("heap_load reaches a word outside the arena");
  return emo_gc_arena[addr];
}

void emo_gc_heap_store(int64_t addr, int64_t w) {
  if (emo_gc_arena == NULL || addr < 0 || addr >= emo_gc_arena_len)
    emo_gc_fail("heap_store reaches a word outside the arena");
  emo_gc_arena[addr] = w;
}

int64_t emo_gc_heap_carve(int64_t addr, int64_t n, int64_t kind) {
  if (emo_gc_arena == NULL)
    emo_gc_fail("heap_carve reaches a heap no heap_new has made");
  if (kind != EMO_GC_KIND_STRUCT && kind != EMO_GC_KIND_ARRAY &&
      kind != EMO_GC_KIND_FLOATS)
    emo_gc_fail("heap_carve refuses a kind that is not 1, 2, or 3");
  if (n < 0) emo_gc_fail("the GC heap refuses a negative size");
  if (n >= EMO_GC_BLOCK_CAP)
    emo_gc_fail("the block is past the GC heap's size guard");
  int64_t physical = n + 1;
  if (addr < 0 || addr + physical > emo_gc_arena_len)
    emo_gc_fail("heap_carve reaches words outside the arena");
  for (int64_t i = 0; i < emo_gc_bound_n; i++) {
    int64_t off = emo_gc_bound[i].offset;
    if (addr <= off + emo_gc_bound[i].size && addr + n >= off)
      emo_gc_fail("heap_carve overlaps a bound block");
  }
  int64_t gen = emo_gc_next_gen(addr);
  emo_gc_arena[addr] = emo_gc_header_of(kind, gen, n);
  emo_gc_block_t b = {addr, kind, n, gen};
  emo_gc_bound_insert(b);
  return emo_gc_handle_of(addr, gen);
}

void emo_gc_heap_release(int64_t h) {
  emo_gc_block_t *b = emo_gc_live(h);
  emo_gc_arena[b->offset] = 0; /* the magic breaks: stale handles die */
  int64_t i = emo_gc_bound_find(b->offset);
  emo_gc_bound_remove_at(i);
}

int64_t emo_gc_heap_rebind(int64_t h, int64_t addr) {
  emo_gc_block_t *b = emo_gc_live(h);
  int64_t physical = b->size + 1;
  if (addr < 0 || addr + physical > emo_gc_arena_len)
    emo_gc_fail("heap_rebind reaches words outside the arena");
  for (int64_t i = 0; i < emo_gc_bound_n; i++) {
    int64_t off = emo_gc_bound[i].offset;
    if (off != b->offset && addr <= off + emo_gc_bound[i].size &&
        addr + b->size >= off)
      emo_gc_fail("heap_rebind overlaps a bound block");
  }
  int64_t gen = emo_gc_next_gen(addr);
  int64_t old_off = b->offset, sz = b->size, kind = b->kind;
  emo_gc_arena[addr] = emo_gc_header_of(kind, gen, sz);
  emo_gc_arena[old_off] = 0;
  emo_gc_bound_remove_at(emo_gc_bound_find(old_off));
  emo_gc_block_t nb = {addr, kind, sz, gen};
  emo_gc_bound_insert(nb);
  return emo_gc_handle_of(addr, gen);
}

emo_value emo_gc_heap_slide(emo_value pairs) {
  if (emo_gc_arena == NULL)
    emo_gc_fail("heap_slide reaches a heap no heap_new has made");
  int64_t n = (int64_t)emo_payload(pairs)[0];
  if (n % 2 != 0) emo_gc_fail("heap_slide expects an even count of pairs");
  if (emo_gc_bound_n * 2 != n)
    emo_gc_fail("heap_slide must name every bound block, destination order");
  int64_t expected = 0;
  emo_gc_block_t *moves = malloc((size_t)(n / 2) * sizeof(emo_gc_block_t));
  int64_t *dests = malloc((size_t)(n / 2) * sizeof(int64_t));
  for (int64_t i = 0; i < n / 2; i++) {
    int64_t h = emo_unbox_i64((emo_value)emo_payload(pairs)[1 + i * 2]);
    int64_t na = emo_unbox_i64((emo_value)emo_payload(pairs)[2 + i * 2]);
    emo_gc_block_t *b = emo_gc_live(h);
    int64_t physical = b->size + 1;
    if (na != expected)
      emo_gc_fail("heap_slide expects the destinations contiguous from zero");
    if (na + physical > emo_gc_arena_len)
      emo_gc_fail("heap_slide reaches words outside the arena");
    expected = na + physical;
    moves[i] = *b;
    dests[i] = na;
  }
  emo_value *answers = malloc((size_t)(n / 2 ? (size_t)(n / 2) : 1) *
                              sizeof(emo_value));
  for (int64_t i = 0; i < n / 2; i++) {
    emo_gc_block_t *b = &moves[i];
    int64_t na = dests[i];
    int64_t gen = emo_gc_next_gen(na);


    for (int64_t j = 1; j <= b->size; j++)
      emo_gc_arena[na + j] = emo_gc_arena[b->offset + j];
    emo_gc_bound_remove_at(emo_gc_bound_find(b->offset));
    emo_gc_arena[b->offset] = 0;
    emo_gc_arena[na] = emo_gc_header_of(b->kind, gen, b->size);
    emo_gc_block_t nb = {na, b->kind, b->size, gen};
    emo_gc_bound_insert(nb);
    answers[i] = emo_box_i64(emo_gc_handle_of(na, gen));
  }
  free(moves);
  free(dests);
  emo_value out = emo_array_new(n / 2, answers);
  for (int64_t i = 0; i < n / 2; i++) emo_release(answers[i]);
  free(answers);
  return out;
}

int64_t emo_gc_heap_float_bits(double f) {
  union {
    double d;
    int64_t i;
  } u;
  u.d = f;
  return u.i;
}

double emo_gc_heap_bits_float(int64_t w) {
  union {
    double d;
    int64_t i;
  } u;
  u.i = w;
  return u.d;
}

static emo_gc_block_t *emo_gc_checked(int64_t h, int64_t want_kind, int64_t i,
                                      const char *door) {
  emo_gc_block_t *b = emo_gc_live(h);
  if (b->kind != want_kind) {
    char buf[256];
    snprintf(buf, sizeof buf, "%s reaches a %s block", door,
             b->kind == EMO_GC_KIND_ARRAY ? "array"
             : b->kind == EMO_GC_KIND_FLOATS ? "float array"
                                             : "struct");
    emo_gc_fail(buf);
  }
  if (i < 0 || i > b->size) {
    char buf[256];
    snprintf(buf, sizeof buf,
             "%s reaches slot %lld, but the block holds slots 0..%lld", door,
             (long long)i, (long long)b->size);
    emo_gc_fail(buf);
  }
  return b;
}

int64_t emo_gc_struct_get(int64_t h, int64_t i) {
  emo_gc_block_t *b = emo_gc_checked(h, EMO_GC_KIND_STRUCT, i, "struct_get");
  return emo_gc_arena[b->offset + i];
}

void emo_gc_struct_set(int64_t h, int64_t i, int64_t w) {
  emo_gc_block_t *b = emo_gc_checked(h, EMO_GC_KIND_STRUCT, i, "struct_set");
  emo_gc_arena[b->offset + i] = w;
}

int64_t emo_gc_array_len(int64_t h) {
  emo_gc_block_t *b = emo_gc_live(h);
  if (b->kind != EMO_GC_KIND_ARRAY)
    emo_gc_fail("array_len reaches a non-array block");
  return b->size;
}

int64_t emo_gc_array_get(int64_t h, int64_t i) {
  emo_gc_block_t *b = emo_gc_checked(h, EMO_GC_KIND_ARRAY, i, "array_get");
  return emo_gc_arena[b->offset + i];
}

void emo_gc_array_set(int64_t h, int64_t i, int64_t w) {
  emo_gc_block_t *b = emo_gc_checked(h, EMO_GC_KIND_ARRAY, i, "array_set");
  emo_gc_arena[b->offset + i] = w;
}

int64_t emo_gc_block_kind(int64_t h) { return emo_gc_live(h)->kind; }

int64_t emo_gc_block_size(int64_t h) { return emo_gc_live(h)->size; }

int64_t emo_gc_float_array_get(int64_t h, int64_t i) {
  emo_gc_block_t *b = emo_gc_checked(h, EMO_GC_KIND_FLOATS, i, "float_array_get");
  return emo_gc_arena[b->offset + i];
}

void emo_gc_float_array_set(int64_t h, int64_t i, int64_t w) {
  emo_gc_block_t *b = emo_gc_checked(h, EMO_GC_KIND_FLOATS, i, "float_array_set");
  emo_gc_arena[b->offset + i] = w;
}

emo_value emo_gc_ref_new(int64_t w) {
  emo_value r = emo_cell_new(EMO_REF, 1);
  *emo_payload(r) = (uintptr_t)w;
  emo_gc_root_link(r);
  return r;
}

int64_t emo_gc_ref_read(emo_value r) {
  r = emo_expect_kind(r, EMO_REF);
  return (int64_t)*emo_payload(r);
}

void emo_gc_ref_write(emo_value r, int64_t w) {
  r = emo_expect_kind(r, EMO_REF);
  *emo_payload(r) = (uintptr_t)w;
}

emo_value emo_gc_ref_roots(void) {
  emo_value *elems = malloc((size_t)(emo_gc_roots_n ? emo_gc_roots_n : 1) *
                            sizeof(emo_value));
  for (int64_t i = 0; i < emo_gc_roots_n; i++)
    elems[i] = emo_retain(emo_gc_roots[i]);
  emo_value out = emo_array_new(emo_gc_roots_n, elems);
  for (int64_t i = 0; i < emo_gc_roots_n; i++) emo_release(elems[i]);
  free(elems);
  return out;
}

emo_value emo_gc_heap_blocks(void) {
  emo_value *elems =
      malloc((size_t)(emo_gc_bound_n ? emo_gc_bound_n : 1) * sizeof(emo_value));
  for (int64_t i = 0; i < emo_gc_bound_n; i++)
    elems[i] = emo_box_i64(emo_gc_handle_of(emo_gc_bound[i].offset,
                                            emo_gc_bound[i].gen));
  emo_value out = emo_array_new(emo_gc_bound_n, elems);
  for (int64_t i = 0; i < emo_gc_bound_n; i++) emo_release(elems[i]);
  free(elems);
  return out;
}

int64_t emo_gc_heap_words(void) {
  int64_t total = 0;
  for (int64_t i = 0; i < emo_gc_bound_n; i++) total += emo_gc_bound[i].size + 1;
  return total;
}
