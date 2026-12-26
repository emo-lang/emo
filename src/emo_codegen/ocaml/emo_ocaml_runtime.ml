(* emo_ocaml_runtime.ml — the ocaml target's standalone runtime (step 25).

   Everything a compiled Emo program links against, in one file with zero
   emo_* dependencies: `ocamlopt emo_ocaml_runtime.ml main.ml -o prog`.
   The host compiler contributes only the emitter; this runtime rides the
   compiler as generated data (src/emo_codegen/ocaml, the C runtime's
   mechanism) and is compiled by the target's own toolchain on the user's
   machine — never looked up in the host build tree.

   The contract is the emitted-code inventory in
   plan/step-25-target-independence.md (T25.2): the two module names below
   are load-bearing — the emitter's qualified paths resolve through them —
   and every symbol the inventory lists must exist with the same arity and
   behavior as the host libraries it replaces (emo_eval, emo_runtime,
   emo_sched's deterministic driver).

   Dependency policy: the core (values, strings) stands on the OCaml
   standard library; the scheduler and IO use `unix`, which ships with
   the compiler, and TLS keeps `ssl` as the one opam-package
   dependency — the build invocation declares both (ocamlfind
   -package unix,ssl) and refuses with a clear message when absent.
   There is no eio: the scheduler is the hand-rolled poll loop below.

   Layout mirrors the host libraries: [Emo_eval] carries the value ADT,
   the process/IO effects, and the builtin bridge; [Emo_runtime] carries
   the operator and dispatch surface, the process operations, and the
   scheduler. Spans and diagnostics stay with the compiler — standalone
   errors are plain messages. *)

module Emo_eval = struct
  (* The POSIX call OCaml's Unix module does not wrap: the C stub rides
   the runtime (emo_ocaml_stub.c, compiled and linked beside it), and
   raises the module's own Unix_error shape so os_result's formatting
   sees "setpgid" and the reason text is byte-identical with the c
   runtime's and the interpreter's. *)
  external emo_stub_setpgid : int -> int -> unit = "emo_stub_setpgid"
  external emo_stub_waitpid : int -> int = "emo_stub_waitpid"

  external emo_stub_waitpid_nohang : int -> int * int
    = "emo_stub_waitpid_nohang"

  external emo_stub_tty_raw : int -> int64 array = "emo_stub_tty_raw"

  external emo_stub_tty_restore : int -> int64 array -> unit
    = "emo_stub_tty_restore"

  (* The monotonic clock, which the Unix module does not wrap either:
   clock_gettime(CLOCK_MONOTONIC), nanoseconds, the same instrument the
   interpreter and the c runtime read. *)
  external emo_stub_monotonic_ns : unit -> int64 = "emo_stub_monotonic_ns"

  (* The fd passage and the shm tier, the wayland wire's own calls — the
   same stubs the interpreter's runtime rides (emo_posix_stub.c): one
   sendmsg carrying one SCM_RIGHTS name, one recvmsg reading the
   ancillary queue back, one pwrite, one ftruncate. The socket pair
   answers -2 on would-block (the scheduler parks and re-runs the call)
   and raises the Unix error otherwise; recvmsg answers the triple
   (got, data, passed fd) with the fd -1 when the frame carried no
   name. Unix.file_descr is an int at the C boundary, so the conn's
   descriptor crosses the stub directly. *)
  external emo_stub_sendmsg_fd : Unix.file_descr -> string -> int -> int
    = "emo_stub_sendmsg_fd"

  external emo_stub_recvmsg_fd : Unix.file_descr -> int -> int * string * int
    = "emo_stub_recvmsg_fd"

  external emo_stub_ftruncate : int -> int64 -> unit = "emo_stub_ftruncate"
  external emo_stub_pwrite : int -> bytes -> int64 -> int = "emo_stub_pwrite"

  (* Unix.file_descr is an int at the C boundary; the abstract type only
   guards the OCaml-side discipline. The stubs take the descriptor
   directly, the shm tier's Int64 fds cross as ints. *)
  let int_of_unix_fd (fd : Unix.file_descr) : int = (Obj.magic fd : int)

  (* ---- The value ADT ----

     The tagged dynamic representation, reshaped standalone: the
     interpreter-only, AST-carrying variants (ArrowBlock, BuiltinFn,
     RuntimeImplFn, Module) and closure-backed class definitions drop out —
     compiled functions are always [CompiledFn], and the shipped exception
     class carries no methods. *)

  type value =
    | Int64 of int64
    | Byte of int
    | Float of float
    | Bool of bool
    | Void
    | Char of int (* a Unicode scalar value — one code point *)
    | String of string
    | Bytes of Bytes.t
    | Tuple of value list
    | Array of value array
    | List of emo_list
    | Builder of emo_builder
    | Map of emo_map
    | Box of value ref
    | Atomic of
        value Atomic.t (* the synchronized cell: a handle, never copied *)
    | Pid of int (* a process identity, from `do` or `self_pid()` *)
    | TcpConn of conn
    | TcpListener of listener
    | UdpSocket of udp
    | Obj of obj_handle
    | CompiledFn of compiled_fn
    | ClassDef of class_def_value
    | Instance of instance_value
    | EnumType of enum_type_value
    | EnumMember of string * string (* type name, member name *)
    | TypeValue of string
    | EmoGroup of (string * value) list (* a function group's members *)

  and compiled_fn = {
    fdesc : string; (* names it for diagnostics *)
    farity : int;
    fapply : value list -> value;
  }

  and class_def_value = {
    cname : string;
    cmethods : (string * compiled_fn) list;
    builtin_exception : bool; (* the shipped `Exception` class *)
  }

  and instance_value = {
    iclass : class_def_value;
    mutable ifields : (string * value) list;
  }

  and enum_type_value = { ename : string; emembers : (string * value) list }

  (* The Map: a mutable, insertion-ordered hash table over the primitive
     key types — validated at every insertion, so the backing table's
     structural hashing never meets a closure. The order list stores the
     keys reversed so insertion stays O(1). *)
  and emo_map = {
    entries : (value, value) Hashtbl.t;
    mutable order : value list; (* REVERSED insertion order *)
  }

  (* The networking handles: small records describing the endpoint, with
     the live socket state owned by the scheduler driver behind the id.
     The timeout is the endpoint's blocking deadline in seconds (0.0 waits
     indefinitely), set only through `set_timeout`. *)
  and conn = {
    cid : int;
    cdesc : string; (* the peer, for diagnostics *)
    mutable ctimeout : float;
    mutable cclosed : bool;
  }

  and listener = {
    lid : int;
    ldesc : string;
    lport : int; (* the requested port; port 0 resolves to the assigned one *)
    lunix : bool; (* a unix-domain listener: `port` is meaningless *)
    mutable ltimeout : float;
    mutable lclosed : bool;
  }

  and udp = {
    uid : int;
    udesc : string;
    uport : int; (* the bound port; port 0 resolves to the assigned one *)
    mutable utimeout : float;
    mutable uclosed : bool;
  }

  (* A compiled class instance: the method table is the compiled
     functions ([arity] and [value list -> value]), the fields live in
     the init window like the interpreter's. *)
  and obj_handle = {
    ocname : string; (* the source class name *)
    mutable ofields : (string * value) list;
    omethods : (string, int * (value list -> value)) Hashtbl.t;
  }

  (* The List deque: a doubly-linked chain with O(1) push and pop at
     both ends. The identity is the record, so mutation is visible
     through every alias — the same shape a Box takes. *)
  and emo_list = {
    mutable lhead : emo_list_node option;
    mutable ltail : emo_list_node option;
    mutable lsize : int;
  }

  and emo_list_node = {
    lval : value;
    mutable lprev : emo_list_node option;
    mutable lnext : emo_list_node option;
  }

  (* The ArrayBuilder: a flat element buffer under construction that
     doubles when it fills. The identity is the record, so mutation is
     visible through every alias — the same shape a Box and a List take. *)
  and emo_builder = { mutable bitems : value array; mutable bsize : int }

  (* The map's key rule and its insertion order. *)
  let map_key_ok = function
    | String _ | Int64 _ | Byte _ | Bool _ | Char _ | Float _ -> true
    | _ -> false

  let map_keys (m : emo_map) : value list = List.rev m.order

  (* ---- Errors and signals ----

     Runtime errors carry the E-code and the message the compiled
     program prints (`error[E3007]: ...`); [Failure] from a mismatched
     tag stays the raw OCaml exception, as on the host. Explicit returns
     unwind through [Return_signal]; `raise <value>` unwinds as
     [Emo_raise] (value only — the raise site and call chain are
     compiler-side bookkeeping); `halt()` ends the current process. *)

  exception Error of string * string

  let error code message = raise (Error (code, message))

  exception Return_signal of value
  exception Emo_raise of value
  exception Halt_signal

  (* ---- The process and IO operations ----

     Compiled code performs these as OCaml 5 effects; the scheduler
     driver handles them at the process boundary, and every blocking
     call is a suspension point. (The compiler-side spans drop out of
     the standalone shapes.) *)

  type tls_client_options = {
    tls_ca_file : string;
    tls_client_cert_file : string;
    tls_client_key_file : string;
    tls_server_name : string;
    tls_insecure : bool;
  }

  type tls_server_options = {
    tls_client_ca_file : string;
    tls_require_client_cert : bool;
  }

  let default_tls_client_options =
    {
      tls_ca_file = "";
      tls_client_cert_file = "";
      tls_client_key_file = "";
      tls_server_name = "";
      tls_insecure = false;
    }

  let default_tls_server_options =
    { tls_client_ca_file = ""; tls_require_client_cert = false }

  type _ Effect.t +=
    | Spawn : (unit -> unit) -> int Effect.t
    | Send : int * value -> unit Effect.t
    | Self_pid : int Effect.t
    | Compiled_receive :
        (value -> (int * value list) option)
        -> (int * value list) Effect.t
      (* the backend's selective receive: the matcher tries each compiled
     branch (pattern + guard) and returns the branch index with the
     payload's items *)
    | Net_resolve : string -> value Effect.t
    | Net_connect : string * int * float -> value Effect.t
    | Net_connect_unix : string * float -> value Effect.t
    | Net_listen : string * int -> value Effect.t
    | Net_listen_unix : string -> value Effect.t
    | Net_sendmsg_fd : conn * string * int64 -> value Effect.t
    | Net_recvmsg_fd : conn * int64 -> value Effect.t
    | Net_accept : listener -> value Effect.t
    | Net_read_line : conn -> value Effect.t
    | Net_read_exactly : conn * int -> value Effect.t
    | Net_read_all : conn -> value Effect.t
    | Net_write : conn * string -> value Effect.t
    | Net_close_conn : conn -> value Effect.t
    | Net_close_listener : listener -> value Effect.t
    | Net_udp_bind : string * int -> value Effect.t
    | Net_udp_send_to : udp * string * int * string -> value Effect.t
    | Net_udp_recv_from : udp -> value Effect.t
    | Net_udp_close : udp -> value Effect.t
    | Net_tls_connect :
        string
        * int
        * float
        * tls_client_options (* host, port, timeout, options *)
        -> value Effect.t
    | Net_tls_wrap : conn * tls_client_options -> value Effect.t
    | Net_tls_listen :
        string
        * int
        * string
        * string
        * tls_server_options (* host, port, cert, key, options *)
        -> value Effect.t
    | File_read : string -> value Effect.t
    | File_write : string * string -> value Effect.t
    | (* The timing half: [Sleep] parks the performing process for the given
   milliseconds; the scheduler keeps the parked continuation on its
   timer list — the one the IO deadlines ride — and fires due timers
   when the run queue empties. *)
        Sleep :
        int64
        -> unit Effect.t

  (* The net failures are values: the handler finishes the parked
     continuation with (R.ok, value) or (R.error, reason) — the same
     tuple shape on every native target (CHECK.md, error handling). *)
  let net_ok (v : value) : value = Tuple [ EnumMember ("R", "ok"); v ]

  let net_error (message : string) : value =
    Tuple [ EnumMember ("R", "error"); String message ]

  (* The synchronous net operations compiled method dispatch performs;
     they only run under the scheduler, exactly like the interpreted
     paths. *)
  let read_line_sync (c : conn) : value = Effect.perform (Net_read_line c)

  let read_exactly_sync (c : conn) (n : int) : value =
    Effect.perform (Net_read_exactly (c, n))

  let read_all_sync (c : conn) : value = Effect.perform (Net_read_all c)

  let write_sync (c : conn) (data : string) : value =
    Effect.perform (Net_write (c, data))

  let close_sync (c : conn) : value = Effect.perform (Net_close_conn c)
  let accept_sync (l : listener) : value = Effect.perform (Net_accept l)

  let close_listener_sync (l : listener) : value =
    Effect.perform (Net_close_listener l)

  let udp_send_sync (u : udp) (host : string) (port : int) (data : string) :
      value =
    Effect.perform (Net_udp_send_to (u, host, port, data))

  let udp_recv_sync (u : udp) : value = Effect.perform (Net_udp_recv_from u)
  let udp_close_sync (u : udp) : value = Effect.perform (Net_udp_close u)

  let net_resolve_sync (host : string) : value =
    Effect.perform (Net_resolve host)

  let net_connect_sync (host : string) (port : int) (timeout : float) : value =
    Effect.perform (Net_connect (host, port, timeout))

  let net_listen_sync (host : string) (port : int) : value =
    Effect.perform (Net_listen (host, port))

  (* ---- Concurrency core ----

     Processes own mailboxes; compiled code performs the process
     operations as effects, and the scheduler in [Emo_runtime] handles
     them at the process boundary. *)

  type exit_info =
    | Exit_normal
    | Exit_raised of value
    (* the raised value *)
    | Exit_failed of string
  (* the runtime error's message *)

  type process = {
    pid : int;
    mutable inbox : value list; (* oldest message first *)
    mutable status : [ `Running | `Done of exit_info ];
    mutable exit_hooks : (exit_info -> unit) list;
        (* the process-exit signal a supervisor subscribes to *)
  }

  let processes : (int, process) Hashtbl.t = Hashtbl.create 8

  (* pid 1 is the root, like the metal kernel, the c runtime, and the
     typescript runtime — a pid reads the same on every target. *)
  let next_pid : int ref = ref 1

  (* One id space for the networking handles the driver tracks. *)
  let next_resource_id : int ref = ref 0

  let fresh_resource_id () =
    incr next_resource_id;
    !next_resource_id

  (* (Re)initializes the concurrency state for one program run. *)
  let reset_conc () =
    Hashtbl.reset processes;
    next_pid := 1;
    next_resource_id := 0

  let spawn_record () =
    let p =
      { pid = !next_pid; inbox = []; status = `Running; exit_hooks = [] }
    in
    Hashtbl.replace processes p.pid p;
    next_pid := !next_pid + 1;
    p

  let find_process pid =
    match Hashtbl.find_opt processes pid with
    | Some p -> p
    | None -> error "E3011" (Printf.sprintf "no process has pid %d" pid)

  (* The List deque's operations: O(1) push and pop at both ends, and the
     elements front to back. Popping an empty List is a domain error, like
     an out-of-bounds index. *)
  let fresh_list () : emo_list = { lhead = None; ltail = None; lsize = 0 }

  let list_values (l : emo_list) : value list =
    let rec go node acc =
      match node with
      | None -> List.rev acc
      | Some n -> go n.lnext (n.lval :: acc)
    in
    go l.lhead []

  let list_push_front (l : emo_list) (v : value) : unit =
    let node = { lval = v; lprev = None; lnext = l.lhead } in
    (match l.lhead with
    | Some h -> h.lprev <- Some node
    | None -> l.ltail <- Some node);
    l.lhead <- Some node;
    l.lsize <- l.lsize + 1

  let list_push_back (l : emo_list) (v : value) : unit =
    let node = { lval = v; lprev = l.ltail; lnext = None } in
    (match l.ltail with
    | Some t -> t.lnext <- Some node
    | None -> l.lhead <- Some node);
    l.ltail <- Some node;
    l.lsize <- l.lsize + 1

  let list_pop_front (l : emo_list) : value =
    match l.lhead with
    | None -> error "E3004" "`pop_front` on an empty List"
    | Some node ->
        l.lhead <- node.lnext;
        (match node.lnext with
        | Some n -> n.lprev <- None
        | None -> l.ltail <- None);
        l.lsize <- l.lsize - 1;
        node.lval

  let list_pop_back (l : emo_list) : value =
    match l.ltail with
    | None -> error "E3004" "`pop_back` on an empty List"
    | Some node ->
        l.ltail <- node.lprev;
        (match node.lprev with
        | Some p -> p.lnext <- None
        | None -> l.lhead <- None);
        l.lsize <- l.lsize - 1;
        node.lval

  (* Snapshots a message at the process boundary: every Box in the message
     (directly or inside a tuple, array, or instance) arrives as a fresh
     copy, so mutability never crosses a process boundary — mutations on
     either side stay unobservable to the other. Everything else is
     immutable data or identity and passes as-is. *)
  let rec snapshot (v : value) : value =
    match v with
    | Box r -> Box (ref (snapshot !r))
    (* The one declared exception (CHECK.md, the atomic memory model): an
       Atomic copies as the handle to the same cell — every operation on
       the cell is synchronized, so the sharing is safe by construction. *)
    | Atomic _ -> v
    | Bytes b -> Bytes (Bytes.copy b)
    | Tuple vs -> Tuple (List.map snapshot vs)
    | Array xs -> Array (Array.map snapshot xs)
    | List l ->
        let copy = fresh_list () in
        List.iter (fun v -> list_push_back copy (snapshot v)) (list_values l);
        List copy
    | Builder b ->
        Builder
          {
            bitems = Array.map snapshot (Array.sub b.bitems 0 b.bsize);
            bsize = b.bsize;
          }
    | Map m ->
        let copy = { entries = Hashtbl.create 8; order = [] } in
        List.iter
          (fun k ->
            Hashtbl.replace copy.entries k (snapshot (Hashtbl.find m.entries k));
            copy.order <- k :: copy.order)
          (map_keys m);
        Map copy
    | Instance i ->
        Instance
          {
            iclass = i.iclass;
            ifields = List.map (fun (n, f) -> (n, snapshot f)) i.ifields;
          }
    | Obj o ->
        Obj
          {
            ocname = o.ocname;
            ofields = List.map (fun (n, f) -> (n, snapshot f)) o.ofields;
            omethods = o.omethods;
          }
    | v -> v

  (* Delivers a message to a mailbox. Sends to a process that has already
     exited are dropped, like any actor system's send to a dead pid. *)
  let deliver proc value =
    match proc.status with
    | `Running -> proc.inbox <- proc.inbox @ [ snapshot value ]
    | `Done _ -> ()

  (* Dequeues the first message the compiled matcher accepts, mirroring
     the interpreter's take_matching for the backend's receive. *)
  let take_compiled proc matcher =
    let rec go before = function
      | [] -> None
      | msg :: rest -> (
          match matcher msg with
          | Some (i, bindings) ->
              proc.inbox <- List.rev_append before rest;
              Some (i, bindings)
          | None -> go (msg :: before) rest)
    in
    go [] proc.inbox

  let mark_exit p info =
    p.status <- `Done info;
    List.iter (fun hook -> hook info) p.exit_hooks;
    p.exit_hooks <- []

  (* Builds the Emo exception the carved-out synchronous failures unwind
     with (the waitpid decode path; the net failures are values). *)
  let net_raise message =
    Emo_raise
      (Instance
         {
           iclass =
             { cname = "Exception"; cmethods = []; builtin_exception = true };
           ifields =
             [
               ("message", String message);
               ("data", Map { entries = Hashtbl.create 8; order = [] });
             ];
         })

  (* ---- Values ---- *)

  (* A Char is one Unicode scalar value. Strict decoding: malformed
     UTF-8 is the named failure, never repaired into U+FFFD. *)
  let utf8_is_scalar cp =
    cp >= 0 && cp <= 0x10FFFF && not (cp >= 0xD800 && cp <= 0xDFFF)

  let utf8_decode_at (s : string) (i : int) : (int * int) option =
    let n = String.length s in
    if i < 0 || i >= n then None
    else
      let b0 = Char.code s.[i] in
      let cont k = i + k < n && Char.code s.[i + k] land 0xC0 = 0x80 in
      if b0 < 0x80 then Some (b0, 1)
      else if b0 >= 0xC2 && b0 <= 0xDF then
        if not (cont 1) then None
        else Some (((b0 land 0x1F) lsl 6) lor (Char.code s.[i + 1] land 0x3F), 2)
      else if b0 >= 0xE0 && b0 <= 0xEF then
        if not (cont 1 && cont 2) then None
        else
          let cp =
            ((b0 land 0x0F) lsl 12)
            lor ((Char.code s.[i + 1] land 0x3F) lsl 6)
            lor (Char.code s.[i + 2] land 0x3F)
          in
          if cp < 0x800 || not (utf8_is_scalar cp) then None else Some (cp, 3)
      else if b0 >= 0xF0 && b0 <= 0xF4 then
        if not (cont 1 && cont 2 && cont 3) then None
        else
          let cp =
            ((b0 land 0x07) lsl 18)
            lor ((Char.code s.[i + 1] land 0x3F) lsl 12)
            lor ((Char.code s.[i + 2] land 0x3F) lsl 6)
            lor (Char.code s.[i + 3] land 0x3F)
          in
          if cp < 0x10000 || cp > 0x10FFFF then None else Some (cp, 4)
      else None

  let utf8_encode (cp : int) : string =
    let b = Buffer.create 4 in
    if cp < 0x80 then Buffer.add_char b (Char.chr cp)
    else if cp < 0x800 then begin
      Buffer.add_char b (Char.chr (0xC0 lor (cp lsr 6)));
      Buffer.add_char b (Char.chr (0x80 lor (cp land 0x3F)))
    end
    else if cp < 0x10000 then begin
      Buffer.add_char b (Char.chr (0xE0 lor (cp lsr 12)));
      Buffer.add_char b (Char.chr (0x80 lor ((cp lsr 6) land 0x3F)));
      Buffer.add_char b (Char.chr (0x80 lor (cp land 0x3F)))
    end
    else begin
      Buffer.add_char b (Char.chr (0xF0 lor (cp lsr 18)));
      Buffer.add_char b (Char.chr (0x80 lor ((cp lsr 12) land 0x3F)));
      Buffer.add_char b (Char.chr (0x80 lor ((cp lsr 6) land 0x3F)));
      Buffer.add_char b (Char.chr (0x80 lor (cp land 0x3F)))
    end;
    Buffer.contents b

  let string_chars (s : string) : value =
    let out = ref [] in
    let i = ref 0 in
    while !i < String.length s do
      match utf8_decode_at s !i with
      | Some (cp, width) ->
          out := Char cp :: !out;
          i := !i + width
      | None ->
          failwith
            (Printf.sprintf "the String is not valid UTF-8 at byte %d" !i)
    done;
    Array (Array.of_list (List.rev !out))

  let type_name = function
    | Int64 _ -> "Int64"
    | Byte _ -> "Byte"
    | Float _ -> "Float64"
    | Bool _ -> "Bool"
    | Void -> "Void"
    | Char _ -> "Char"
    | String _ -> "String"
    | Bytes _ -> "Bytes"
    | Tuple _ -> "Tuple"
    | Array _ -> "Array"
    | List _ -> "List"
    | Builder _ -> "ArrayBuilder"
    | Map _ -> "Map"
    | Box _ -> "Box"
    | Atomic _ -> "Atomic"
    | Pid _ -> "Pid"
    | TcpConn _ -> "TcpConn"
    | TcpListener _ -> "TcpListener"
    | UdpSocket _ -> "UdpSocket"
    | Obj o -> o.ocname
    | CompiledFn _ -> "an arrow block"
    | ClassDef _ -> "a class"
    | Instance _ -> "an instance"
    | EnumType _ -> "an enum"
    | EnumMember _ -> "an enum member"
    | TypeValue _ -> "a type"
    | EmoGroup _ -> "a function group"

  (* The ArrayBuilder's operations: push at the end for amortized O(1) (the
     buffer doubles when it fills), and `to_array` — a copy, so the builder
     stays free to grow without touching the array it handed out. *)
  let fresh_builder () : emo_builder = { bitems = [||]; bsize = 0 }

  let builder_push (b : emo_builder) (v : value) : unit =
    if b.bsize = Array.length b.bitems then (
      let cap = Array.length b.bitems in
      let ncap = if cap < 8 then 8 else cap * 2 in
      let items = Array.make ncap v in
      Array.blit b.bitems 0 items 0 cap;
      b.bitems <- items);
    b.bitems.(b.bsize) <- v;
    b.bsize <- b.bsize + 1

  let builder_get (b : emo_builder) (i : value) : value =
    match i with
    | Int64 n when n >= 0L && n < Int64.of_int b.bsize ->
        b.bitems.(Int64.to_int n)
    | Int64 n ->
        error "E3004"
          (Printf.sprintf
             "index %Ld is out of bounds for a length-%d ArrayBuilder" n b.bsize)
    | v ->
        error "E3001"
          (Printf.sprintf "the index must be an Int64, got %s" (type_name v))

  let builder_to_array (b : emo_builder) : value =
    Array (Array.sub b.bitems 0 b.bsize)

  let rec equal_value a b =
    match (a, b) with
    | Int64 x, Int64 y -> Int64.equal x y
    | Byte x, Byte y -> Int.equal x y
    | Float x, Float y -> x = y
    | Bool x, Bool y -> Bool.equal x y
    | Void, Void -> true
    | Char x, Char y -> Int.equal x y
    | String x, String y -> String.equal x y
    | Bytes x, Bytes y -> Bytes.equal x y
    | Tuple xs, Tuple ys ->
        List.length xs = List.length ys && List.for_all2 equal_value xs ys
    | Array xs, Array ys ->
        Array.length xs = Array.length ys
        &&
        let ok = ref true in
        Array.iteri
          (fun i x -> if not (equal_value x ys.(i)) then ok := false)
          xs;
        !ok
    | List x, List y ->
        let rec go a b =
          match (a, b) with
          | None, None -> true
          | Some na, Some nb ->
              equal_value na.lval nb.lval && go na.lnext nb.lnext
          | _ -> false
        in
        go x.lhead y.lhead
    | Builder x, Builder y ->
        x.bsize = y.bsize
        &&
        let ok = ref true in
        for i = 0 to x.bsize - 1 do
          if not (equal_value x.bitems.(i) y.bitems.(i)) then ok := false
        done;
        !ok
    | Box x, Box y -> equal_value !x !y
    | Atomic x, Atomic y -> equal_value (Atomic.get x) (Atomic.get y)
    | Pid x, Pid y -> Int.equal x y
    | TcpConn x, TcpConn y -> Int.equal x.cid y.cid
    | TcpListener x, TcpListener y -> Int.equal x.lid y.lid
    | UdpSocket x, UdpSocket y -> Int.equal x.uid y.uid
    | Obj x, Obj y ->
        String.equal x.ocname y.ocname
        && List.length x.ofields = List.length y.ofields
        && List.for_all2
             (fun (nx, vx) (ny, vy) -> String.equal nx ny && equal_value vx vy)
             x.ofields y.ofields
    | CompiledFn x, CompiledFn y -> String.equal x.fdesc y.fdesc
    | EnumMember (t, m), EnumMember (t', m') ->
        String.equal t t' && String.equal m m'
    | EnumType x, EnumType y -> String.equal x.ename y.ename
    | ClassDef x, ClassDef y -> x == y (* a declaration is an identity *)
    | TypeValue x, TypeValue y -> String.equal x y
    | Instance x, Instance y ->
        String.equal x.iclass.cname y.iclass.cname
        && List.length x.ifields = List.length y.ifields
        && List.for_all2
             (fun (nx, vx) (ny, vy) -> String.equal nx ny && equal_value vx vy)
             x.ifields y.ifields
    | Map x, Map y ->
        Hashtbl.length x.entries = Hashtbl.length y.entries
        && List.for_all
             (fun k ->
               match Hashtbl.find_opt y.entries k with
               | Some v -> equal_value (Hashtbl.find x.entries k) v
               | None -> false)
             (map_keys x)
    | _ -> false

  (* Program output goes to stdout; the driver redirects through
     [set_output]. *)
  let output : (string -> unit) ref =
    ref (fun s ->
        print_string s;
        flush stdout)

  let set_output f = output := f

  (* The entry module renders bare — the interpreter names the entry
     file's module nothing, so `main.Local` renders as `#Local(...)`;
     a class in a `main/` subdirectory keeps its full path. *)
  let class_display (name : string) : string =
    if
      String.starts_with ~prefix:"main." name
      && not (String.contains (String.sub name 5 (String.length name - 5)) '.')
    then String.sub name 5 (String.length name - 5)
    else name

  (* The debug form's quoted string, the interpreter's rule: backslash
     and quote escaped, the three common control characters spelled,
     other control characters as three-digit octal, every other byte —
     multi-byte UTF-8 included — raw. OCaml's %S would decimal-escape
     every non-ASCII byte and show Chinese as \231\189\145. *)
  let str_quote (s : string) : string =
    let buf = Buffer.create (String.length s + 2) in
    Buffer.add_char buf '"';
    String.iter
      (fun c ->
        match c with
        | '"' -> Buffer.add_string buf "\\\""
        | '\\' -> Buffer.add_string buf "\\\\"
        | '\n' -> Buffer.add_string buf "\\n"
        | '\t' -> Buffer.add_string buf "\\t"
        | '\r' -> Buffer.add_string buf "\\r"
        | c when Char.code c < 0x20 ->
            Buffer.add_string buf (Printf.sprintf "\\%03o" (Char.code c))
        | c -> Buffer.add_char buf c)
      s;
    Buffer.add_char buf '"';
    Buffer.contents buf

  (* The one stringification rule: interpolation and `.to_string()` share
     it. *)
  let rec to_string v =
    match v with
    | Int64 n -> Int64.to_string n
    | Byte n -> string_of_int n
    | Float f ->
        if Float.is_integer f && Float.abs f < 1e16 then Printf.sprintf "%.1f" f
        else Printf.sprintf "%g" f
    | Bool b -> string_of_bool b
    | Void -> "void"
    | Char c -> utf8_encode c
    | String s -> s
    | Tuple vs -> "(" ^ String.concat ", " (List.map to_string vs) ^ ")"
    | Array vs ->
        "[" ^ String.concat ", " (List.map to_string (Array.to_list vs)) ^ "]"
    | List l ->
        "List[" ^ String.concat ", " (List.map to_string (list_values l)) ^ "]"
    | Builder b ->
        "ArrayBuilder["
        ^ String.concat ", "
            (List.map to_string (Array.to_list (Array.sub b.bitems 0 b.bsize)))
        ^ "]"
    | Map m ->
        "{"
        ^ String.concat ", "
            (List.map
               (fun k ->
                 debug_value k ^ ": " ^ debug_value (Hashtbl.find m.entries k))
               (map_keys m))
        ^ "}"
    | Box _ -> "<box>"
    | Atomic _ -> "<atomic>"
    | Bytes b -> Printf.sprintf "Bytes[%d]" (Bytes.length b)
    | Pid n -> Printf.sprintf "<pid %d>" n
    | TcpConn c -> Printf.sprintf "<conn %s>" c.cdesc
    | TcpListener l -> Printf.sprintf "<listener %s>" l.ldesc
    | UdpSocket u -> Printf.sprintf "<udp %s>" u.udesc
    | Obj o ->
        let fields =
          String.concat ", "
            (List.map (fun (n, fv) -> n ^ ": " ^ debug_value fv) o.ofields)
        in
        "#" ^ class_display o.ocname ^ "(" ^ fields ^ ")"
    | CompiledFn f -> Printf.sprintf "<block %s>" f.fdesc
    | ClassDef c -> c.cname
    | Instance i ->
        if
          (* Provisional default format, per the step-06 spec. *)
          i.iclass.builtin_exception
        then
          match List.assoc_opt "message" i.ifields with
          | Some message -> to_string message
          | None -> "#Exception()"
        else
          let fields =
            String.concat ", "
              (List.map (fun (n, fv) -> n ^ ": " ^ debug_value fv) i.ifields)
          in
          "#" ^ i.iclass.cname ^ "(" ^ fields ^ ")"
    | EnumType e -> e.ename
    | EnumMember (_, m) -> m
    | TypeValue t -> t
    | EmoGroup _ -> "<group>"

  (* Inside an instance's default rendering, strings show quoted, the
     debug form str_quote spells. *)
  and debug_value v =
    match v with
    | String s -> str_quote s
    | Tuple vs -> "(" ^ String.concat ", " (List.map debug_value vs) ^ ")"
    | Array vs ->
        "[" ^ String.concat ", " (List.map debug_value (Array.to_list vs)) ^ "]"
    | List l ->
        "List["
        ^ String.concat ", " (List.map debug_value (list_values l))
        ^ "]"
    | Builder b ->
        "ArrayBuilder["
        ^ String.concat ", "
            (List.map debug_value
               (Array.to_list (Array.sub b.bitems 0 b.bsize)))
        ^ "]"
    | Map _ as v -> to_string v
    | v -> to_string v

  (* Interfaces have no runtime artifact beyond this registry: `x.is(T)`
     checks the receiver's class against the declared method shapes. *)
  let interface_registry : (string, (string * int) list) Hashtbl.t =
    Hashtbl.create 8

  (* `x.is(T)` — the runtime half of narrowing: exact class for classes, the
     declaring enum for members, and a structural method-shape check for
     interfaces. *)
  let runtime_is v t =
    match (v, t) with
    | Obj o, ClassDef c -> String.equal o.ocname c.cname
    | Obj o, TypeValue tname -> (
        (* The compiled backend names classes with TypeValue too: an
           interface check when one is registered, a class-name compare
           otherwise. *)
        match Hashtbl.find_opt interface_registry tname with
        | Some sigs ->
            List.for_all
              (fun (m, arity) ->
                match Hashtbl.find_opt o.omethods m with
                | Some (a, _) -> a = arity
                | None -> false)
              sigs
        | None -> String.equal o.ocname tname)
    | Instance i, ClassDef c -> String.equal i.iclass.cname c.cname
    | EnumMember (et, _), EnumType e -> String.equal et e.ename
    | Instance i, TypeValue tname -> (
        match Hashtbl.find_opt interface_registry tname with
        | Some sigs ->
            List.for_all
              (fun (m, arity) ->
                match List.assoc_opt m i.iclass.cmethods with
                | Some f -> f.farity = arity
                | None -> false)
              sigs
        | None -> String.equal i.iclass.cname tname)
    | EnumMember _, TypeValue _ -> false
    | v, TypeValue tname ->
        (* The built-in kind names answer by the value's own kind — the
           same rule the interpreter's runtime_is rides. The name list
           mirrors Emo_support's builtin_value_kind_names. *)
        let builtin_kind name =
          List.mem name
            [
              "Int64"; "Byte"; "Float64"; "Bool"; "Char"; "String"; "Bytes";
              "Pid"; "TcpConn"; "TcpListener"; "UdpSocket"; "Void"; "Array";
              "Map"; "Box"; "Atomic"; "List"; "ArrayBuilder";
            ]
        in
        if builtin_kind tname then
          let kind_name v =
            match v with
            | Int64 _ -> "Int64"
            | Byte _ -> "Byte"
            | Float _ -> "Float64"
            | Bool _ -> "Bool"
            | Char _ -> "Char"
            | String _ -> "String"
            | Bytes _ -> "Bytes"
            | Pid _ -> "Pid"
            | TcpConn _ -> "TcpConn"
            | TcpListener _ -> "TcpListener"
            | UdpSocket _ -> "UdpSocket"
            | Void -> "Void"
            | Array _ -> "Array"
            | Map _ -> "Map"
            | Box _ -> "Box"
            | Atomic _ -> "Atomic"
            | List _ -> "List"
            | Builder _ -> "ArrayBuilder"
            | _ -> ""
          in
          String.equal (kind_name v) tname
        else
          (* A built-in value is never an instance, an enum member, or a
             declared shape: a gradual receiver answers no. *)
          false
    | _ -> false

  let new_obj (name : string)
      (methods : (string, int * (value list -> value)) Hashtbl.t) : obj_handle =
    { ocname = name; ofields = []; omethods = methods }

  (* Sets a field on a compiled object inside the init window: replaces in
     place, or appends in first-assignment order. *)
  let obj_set_field (o : obj_handle) (name : string) (v : value) : unit =
    if List.mem_assoc name o.ofields then
      o.ofields <-
        List.map
          (fun (n, old) -> if String.equal n name then (n, v) else (n, old))
          o.ofields
    else o.ofields <- o.ofields @ [ (name, v) ]

  (* ---- The builtin bridge ----

     Bridges compiled code into the builtin surface (println, the net_*
     family, halt, ...): the same argument shapes and runtime errors as
     interpreted calls. The net/file arms perform their effects; the
     scheduler driver handles them (T25.4). *)

  (* The os module's syscalls run synchronously; OS failures surface
     as ordinary Emo exceptions with the OS reason attached. *)
  let os_try (f : unit -> value) : value =
    match f () with
    | v -> v
    | exception Unix.Unix_error (e, fn, arg) ->
        raise
          (net_raise
             (Printf.sprintf "os: %s%s: %s" fn
                (if arg = "" then "" else " " ^ arg)
                (Unix.error_message e)))
    | exception Sys_error message -> raise (net_raise ("os: " ^ message))

  (* The data-driven os failures are values: the call answers
     (R.ok, value) or (R.error, reason). [os_try] remains only for the
     carved-out [waitpid]. *)
  let os_result (f : unit -> value) : value =
    match f () with
    | v -> Tuple [ EnumMember ("R", "ok"); v ]
    | exception Unix.Unix_error (e, fn, arg) ->
        Tuple
          [
            EnumMember ("R", "error");
            String
              (Printf.sprintf "os: %s%s: %s" fn
                 (if arg = "" then "" else " " ^ arg)
                 (Unix.error_message e));
          ]
    | exception Sys_error message ->
        Tuple [ EnumMember ("R", "error"); String ("os: " ^ message) ]

  (* The signal dispositions: the classic range rides ahead of the call
     so an out-of-range number answers the same reason text on every
     target (`os: signal_ignore 99: invalid signal`), not strerror's
     whim. *)
  let os_signal_mode what sig_no behavior : value =
    if sig_no < 1L || sig_no > 31L then
      Tuple
        [
          EnumMember ("R", "error");
          String (Printf.sprintf "os: %s %Ld: invalid signal" what sig_no);
        ]
    else
      os_result (fun () ->
          Sys.set_signal (Int64.to_int sig_no) behavior;
          Int64 0L)

  (* The rand package's answer shape, the reason under its own prefix. *)
  let rand_result (f : unit -> value) : value =
    match f () with
    | v -> Tuple [ EnumMember ("R", "ok"); v ]
    | exception Unix.Unix_error (e, fn, arg) ->
        Tuple
          [
            EnumMember ("R", "error");
            String
              (Printf.sprintf "rand: %s%s: %s" fn
                 (if arg = "" then "" else " " ^ arg)
                 (Unix.error_message e));
          ]
    | exception Sys_error message ->
        Tuple [ EnumMember ("R", "error"); String ("rand: " ^ message) ]

  (* The entropy source: /dev/urandom read to the full count. *)
  let read_entropy (n : int) : Bytes.t =
    let fd = Unix.openfile "/dev/urandom" [ Unix.O_RDONLY ] 0 in
    Fun.protect
      ~finally:(fun () -> Unix.close fd)
      (fun () ->
        let buf = Bytes.create n in
        let rec fill got =
          if got < n then begin
            let read = Unix.read fd buf got (n - got) in
            if read = 0 then raise (Sys_error "the entropy source closed early");
            fill (got + read)
          end
        in
        fill 0;
        buf)

  (* ---- printf ----

     The standalone copy of the interpreter's renderer (this file takes
     no emo_* dependencies): the format grammar anchors on C17
     §7.21.6.1, and the numeric conversions go through the platform's
     snprintf via Printf, matching the C target byte for byte. *)

  exception Printf_bad of string

  type pf_size = Fixed of int | Star

  type pf_spec = {
    pf_minus : bool;
    pf_plus : bool;
    pf_space : bool;
    pf_hash : bool;
    pf_zero : bool;
    pf_width : pf_size option;
    pf_prec : pf_size option;
    pf_conv : char;
  }

  type pf_part = Text of string | Spec of pf_spec

  let pf_is_digit c = c >= '0' && c <= '9'

  let pf_saturate digits =
    let n = String.length digits in
    if n > 10 then 999_999_999
    else
      let v = ref 0 in
      String.iter
        (fun d -> v := (!v * 10) + (Char.code d - Char.code '0'))
        digits;
      Int.min !v 999_999_999

  let pf_parse (fmt : string) : pf_part list =
    let parts = ref [] in
    let text_start = ref 0 in
    let flush_text stop =
      if !text_start < stop then
        parts :=
          Text (String.sub fmt !text_start (stop - !text_start)) :: !parts
    in
    let len = String.length fmt in
    let i = ref 0 in
    while !i < len do
      if fmt.[!i] <> '%' then incr i
      else begin
        flush_text !i;
        incr i;
        if !i >= len then
          raise (Printf_bad "printf: the format ends with a lone `%`");
        if fmt.[!i] = '%' then begin
          parts :=
            Spec
              {
                pf_minus = false;
                pf_plus = false;
                pf_space = false;
                pf_hash = false;
                pf_zero = false;
                pf_width = None;
                pf_prec = None;
                pf_conv = '%';
              }
            :: !parts;
          incr i;
          text_start := !i
        end
        else begin
          let minus = ref false and plus = ref false and space = ref false in
          let hash = ref false and zero = ref false in
          let rec read_flags () =
            if !i < len then
              match fmt.[!i] with
              | '-' ->
                  minus := true;
                  incr i;
                  read_flags ()
              | '+' ->
                  plus := true;
                  incr i;
                  read_flags ()
              | ' ' ->
                  space := true;
                  incr i;
                  read_flags ()
              | '#' ->
                  hash := true;
                  incr i;
                  read_flags ()
              | '0' ->
                  zero := true;
                  incr i;
                  read_flags ()
              | _ -> ()
          in
          read_flags ();
          let width =
            if !i < len && fmt.[!i] = '*' then begin
              incr i;
              Some Star
            end
            else if !i < len && pf_is_digit fmt.[!i] then begin
              let start = !i in
              while !i < len && pf_is_digit fmt.[!i] do
                incr i
              done;
              Some (Fixed (pf_saturate (String.sub fmt start (!i - start))))
            end
            else None
          in
          let prec =
            if !i < len && fmt.[!i] = '.' then begin
              incr i;
              if !i < len && fmt.[!i] = '*' then begin
                incr i;
                Some Star
              end
              else begin
                let start = !i in
                while !i < len && pf_is_digit fmt.[!i] do
                  incr i
                done;
                (* `%.f` spells an explicit precision of zero in C. *)
                Some (Fixed (pf_saturate (String.sub fmt start (!i - start))))
              end
            end
            else None
          in
          if
            !i < len
            &&
            match fmt.[!i] with
            | 'h' | 'l' | 'L' | 'z' | 'j' | 't' -> true
            | _ -> false
          then
            raise
              (Printf_bad
                 "printf: length modifiers (`h`, `l`, `ll`, `z`, ...) have no \
                  meaning in Emo");
          if !i < len && fmt.[!i] = '%' then
            raise
              (Printf_bad "printf: `%%` cannot carry flags, width, or precision");
          if !i >= len then
            raise (Printf_bad "printf: the format ends with a bare `%`");
          let conv = fmt.[!i] in
          incr i;
          (match conv with
          | 'd' | 'i' | 'u' | 'o' | 'x' | 'X' | 'c' | 's' | 'f' | 'F' | 'e'
          | 'E' | 'g' | 'G' ->
              parts :=
                Spec
                  {
                    pf_minus = !minus;
                    pf_plus = !plus;
                    pf_space = !space;
                    pf_hash = !hash;
                    pf_zero = !zero;
                    pf_width = width;
                    pf_prec = prec;
                    pf_conv = conv;
                  }
                :: !parts
          | 'a' | 'A' ->
              raise
                (Printf_bad
                   (Printf.sprintf
                      "printf: hex-float conversion `%%%c` is not supported"
                      conv))
          | 'n' ->
              raise
                (Printf_bad
                   "printf: `%n` is not supported (it writes through pointers)")
          | 'p' ->
              raise
                (Printf_bad
                   "printf: `%p` is not supported (Emo has no pointers)")
          | other ->
              raise
                (Printf_bad
                   (Printf.sprintf "printf: unknown conversion `%%%c`" other)));
          text_start := !i
        end
      end
    done;
    flush_text len;
    List.rev !parts

  let rec pf_consumed_slots (parts : pf_part list) : int =
    match parts with
    | [] -> 0
    | Text _ :: rest -> pf_consumed_slots rest
    | Spec s :: rest ->
        let star = function Some Star -> 1 | _ -> 0 in
        let own =
          (if s.pf_conv = '%' then 0 else 1) + star s.pf_width + star s.pf_prec
        in
        own + pf_consumed_slots rest

  let pf_type_name (v : value) : string =
    match v with
    | Int64 _ -> "Int64"
    | Byte _ -> "Byte"
    | Float _ -> "Float64"
    | Bool _ -> "Bool"
    | Char _ -> "Char"
    | String _ -> "String"
    | Array _ -> "Array"
    | _ -> "value"

  let pf_pull items idx conv =
    if !idx >= Array.length items then failwith "printf: internal slot count";
    let v = items.(!idx) in
    incr idx;
    match (conv, v) with
    | ('*' | 'd' | 'i' | 'u' | 'o' | 'x' | 'X'), Int64 n -> `I64 n
    | ('*' | 'd' | 'i' | 'u' | 'o' | 'x' | 'X'), Byte n -> `I n
    | 'c', Char c -> `C (utf8_encode c)
    | 'c', Byte n -> `C (String.make 1 (Char.chr (n land 255)))
    | 'c', Int64 n -> `C (String.make 1 (Char.chr (Int64.to_int n land 255)))
    | 's', String str -> `S str
    | ('f' | 'F' | 'e' | 'E' | 'g' | 'G'), Float f -> `F f
    | _, v ->
        error "E3001"
          (Printf.sprintf "printf: `%%%c` expects %s, got %s" conv
             (match conv with
             | 'c' -> "a Char, Byte, or Int64"
             | 's' -> "a String"
             | 'f' | 'F' | 'e' | 'E' | 'g' | 'G' -> "a Float64"
             | _ -> "an Int64")
             (pf_type_name v))

  (* C's %F is %f with INF and NAN spelled uppercase. *)
  let pf_upper_special (s : string) : string =
    let b = Buffer.create (String.length s) in
    let len = String.length s in
    let i = ref 0 in
    while !i < len do
      if
        !i + 3 <= len && (String.sub s !i 3 = "inf" || String.sub s !i 3 = "nan")
      then begin
        Buffer.add_string b (String.uppercase_ascii (String.sub s !i 3));
        i := !i + 3
      end
      else begin
        Buffer.add_char b s.[!i];
        incr i
      end
    done;
    Buffer.contents b

  (* '#' on the float conversions: OCaml's Printf drops the flag, so
   these paths build C's '#'' semantics by hand. *)
  let pf_num_pad sign body width minus zero =
    let total = String.length sign + String.length body in
    if width <= total then sign ^ body
    else begin
      let fill = width - total in
      if minus then sign ^ body ^ String.make fill ' '
      else if zero then sign ^ String.make fill '0' ^ body
      else String.make fill ' ' ^ sign ^ body
    end

  let pf_hash_float conv minus plus space width prec f =
    let zero = false in
    match conv with
    | 'f' | 'F' ->
        let rendered =
          Printf.sprintf "%.*f"
            (match prec with Some (Fixed p) -> p | _ -> 6)
            f
        in
        let body =
          match prec with
          | Some (Fixed 0) when not (String.contains rendered '.') ->
              rendered ^ "."
          | _ -> rendered
        in
        let sign =
          if body <> "" && body.[0] = '-' then "-"
          else if plus then "+"
          else if space then " "
          else ""
        in
        let body =
          if sign = "-" then String.sub body 1 (String.length body - 1)
          else body
        in
        pf_num_pad sign body width minus zero
    | 'e' | 'E' ->
        let rendered =
          Printf.sprintf "%.*e"
            (match prec with Some (Fixed p) -> p | _ -> 6)
            f
        in
        let body =
          match prec with
          | Some (Fixed 0) when not (String.contains rendered '.') ->
              let epos = String.index rendered 'e' in
              String.sub rendered 0 epos ^ "."
              ^ String.sub rendered epos (String.length rendered - epos)
          | _ -> rendered
        in
        let sign =
          if body <> "" && body.[0] = '-' then "-"
          else if plus then "+"
          else if space then " "
          else ""
        in
        let body =
          if sign = "-" then String.sub body 1 (String.length body - 1)
          else body
        in
        pf_num_pad sign body width minus zero
    | _ ->
        let p =
          match prec with Some (Fixed q) -> if q = 0 then 1 else q | _ -> 6
        in
        let sci = Printf.sprintf "%.*e" (p - 1) f in
        let epos = String.index sci 'e' in
        let mantissa = String.sub sci 0 epos in
        let x =
          int_of_string
            (String.sub sci (epos + 1) (String.length sci - epos - 1))
        in
        let digits = String.concat "" (String.split_on_char '.' mantissa) in
        let negative = digits <> "" && digits.[0] = '-' in
        let digits =
          if negative then String.sub digits 1 (String.length digits - 1)
          else digits
        in
        let count = String.length digits in
        let body =
          if x >= -4 && x < p then begin
            let point = x + 1 in
            if point <= 0 then "0." ^ String.make (-point) '0' ^ digits
            else if point >= count then digits ^ String.make (point - count) '0'
            else
              String.sub digits 0 point ^ "."
              ^ String.sub digits point (count - point)
          end
          else begin
            let frac =
              if count > 1 then String.sub digits 1 (count - 1) else ""
            in
            let e = if conv = 'G' then "E" else "e" in
            let a = abs x in
            let xstr =
              (if x < 0 then "-" else "+")
              ^ (if a < 10 then "0" else "")
              ^ string_of_int a
            in
            if count > 1 then String.make 1 digits.[0] ^ "." ^ frac ^ e ^ xstr
            else String.make 1 digits.[0] ^ e ^ xstr
          end
        in
        let sign =
          if negative then "-"
          else if plus then "+"
          else if space then " "
          else ""
        in
        pf_num_pad sign body width minus zero

  let pf_render (fmt : string) (items : value array) : string =
    let parts =
      try pf_parse fmt with Printf_bad message -> error "E3001" message
    in
    let slots = pf_consumed_slots parts in
    if slots <> Array.length items then
      error "E3001"
        (Printf.sprintf
           "printf: the format consumes %d argument(s), the tuple has %d \
            element(s)"
           slots (Array.length items));
    let buf = Buffer.create (String.length fmt * 2) in
    let idx = ref 0 in
    let via_snprintf template flags width prec (letter : string) value =
      let b = Buffer.create 16 in
      Buffer.add_char b '%';
      Buffer.add_string b flags;
      if width > 0 then Buffer.add_string b (string_of_int width);
      (match prec with
      | Some (Fixed p) ->
          Buffer.add_char b '.';
          Buffer.add_string b (string_of_int p)
      | _ -> ());
      Buffer.add_string b letter;
      Printf.sprintf
        (Scanf.format_from_string (Buffer.contents b) template)
        value
    in
    let pad body width minus =
      let missing = width - String.length body in
      if missing <= 0 then Buffer.add_string buf body
      else if minus then begin
        Buffer.add_string buf body;
        Buffer.add_string buf (String.make missing ' ')
      end
      else begin
        Buffer.add_string buf (String.make missing ' ');
        Buffer.add_string buf body
      end
    in
    List.iter
      (fun part ->
        match part with
        | Text text -> Buffer.add_string buf text
        | Spec s when s.pf_conv = '%' -> Buffer.add_char buf '%'
        | Spec s -> (
            let minus = ref s.pf_minus in
            let width =
              match s.pf_width with
              | Some Star -> (
                  match pf_pull items idx '*' with
                  | `I64 n ->
                      let w = Int64.to_int n in
                      if w < 0 then begin
                        minus := true;
                        -w
                      end
                      else w
                  | `I n ->
                      if n < 0 then (
                        minus := true;
                        -n)
                      else n
                  | _ -> failwith "printf: internal slot count")
              | Some (Fixed n) -> n
              | None -> 0
            in
            let prec =
              match s.pf_prec with
              | Some Star -> (
                  match pf_pull items idx '*' with
                  | `I64 n ->
                      let p = Int64.to_int n in
                      if p < 0 then None else Some (Fixed p)
                  | `I n -> if n < 0 then None else Some (Fixed n)
                  | _ -> failwith "printf: internal slot count")
              | some -> some
            in
            let flags =
              let b = Buffer.create 8 in
              if !minus then Buffer.add_char b '-';
              if s.pf_plus then Buffer.add_char b '+';
              if s.pf_space then Buffer.add_char b ' ';
              if s.pf_hash then Buffer.add_char b '#';
              (* '-' wins over '0', per C. *)
              if s.pf_zero && not !minus then Buffer.add_char b '0';
              Buffer.contents b
            in
            match pf_pull items idx s.pf_conv with
            | `I64 n ->
                let letter =
                  match s.pf_conv with
                  | 'd' | 'i' -> "d"
                  | 'u' -> "u"
                  | 'o' -> "o"
                  | 'x' -> "x"
                  | c -> String.make 1 c
                in
                pad
                  (via_snprintf "%Ld" flags width prec ("L" ^ letter) n)
                  width !minus
            | `I n ->
                let letter =
                  match s.pf_conv with 'd' | 'i' -> "d" | c -> String.make 1 c
                in
                pad (via_snprintf "%d" flags width prec letter n) width !minus
            | `C c -> pad c width !minus
            | `S str ->
                let body =
                  match prec with
                  | Some (Fixed p) when p < String.length str ->
                      String.sub str 0 p
                  | _ -> str
                in
                pad body width !minus
            | `F f ->
                let letter =
                  if s.pf_conv = 'F' then "f" else String.make 1 s.pf_conv
                in
                let rendered =
                  if s.pf_hash then
                    pf_hash_float s.pf_conv !minus s.pf_plus s.pf_space width
                      prec f
                  else via_snprintf "%f" flags width prec letter f
                in
                let rendered =
                  if s.pf_conv = 'F' then pf_upper_special rendered
                  else rendered
                in
                pad rendered width !minus))
      parts;
    Buffer.contents buf

  let apply_builtin name args =
    match (name, args) with
    | "println", [ v ] ->
        !output (debug_value v ^ "\n");
        v
    | "println", vs ->
        error "E3007"
          (Printf.sprintf "`println` expects 1 argument, got %d"
             (List.length vs))
    | "printf", [ String fmt; Tuple items ] ->
        !output (pf_render fmt (Array.of_list items));
        Void
    | "printf", [ _; _ ] ->
        error "E3001" "`printf` expects (format String, data Tuple)"
    | "printf", vs ->
        error "E3007"
          (Printf.sprintf "`printf` expects 2 arguments, got %d"
             (List.length vs))
    | "self_pid", [] -> Pid (Effect.perform Self_pid)
    | "self_pid", vs ->
        error "E3007"
          (Printf.sprintf "`self_pid` expects no arguments, got %d"
             (List.length vs))
    | "halt", [] ->
        (* Unwinds the calling process; the scheduler driver records the
           exit. *)
        raise Halt_signal
    | "halt", vs ->
        error "E3007"
          (Printf.sprintf "`halt` expects no arguments, got %d" (List.length vs))
    | "fence", [] ->
        (* The exact no-op: one cooperative scheduler domain, sequential
           consistency holds vacuously. *)
        Void
    | "fence", vs ->
        error "E3007"
          (Printf.sprintf "`fence` expects no arguments, got %d"
             (List.length vs))
    | _, _ -> error "E3007" (Printf.sprintf "unknown builtin `%s`" name)

  (* The standard library's runtime implementations — what a package's own
     Emo source calls underneath its API. Every arm here is named for the
     package that owns it. *)
  let apply_runtime_impl name args =
    match (name, args) with
    | "net_connect", args when List.length args <> 3 ->
        error "E3007"
          (Printf.sprintf
             "`net_connect` expects (host String, port Int64, timeout Float), \
              got %d arguments"
             (List.length args))
    | "net_connect", [ String host; Int64 port; Float timeout ] ->
        (* The handler resolves the host, then connects; failure rides
           back in the tuple. *)
        Effect.perform (Net_connect (host, Int64.to_int port, timeout))
    | "net_resolve", [ String host ] -> Effect.perform (Net_resolve host)
    | "net_resolve", vs ->
        error "E3007"
          (Printf.sprintf "`net_resolve` expects 1 argument, got %d"
             (List.length vs))
    | "net_env", [ String name ] -> (
        match Sys.getenv_opt name with
        | Some value -> net_ok (String value)
        | None -> net_error (Printf.sprintf "net: env %s: is not set" name))
    | "net_env", vs ->
        error "E3007"
          (Printf.sprintf "`net_env` expects 1 argument, got %d"
             (List.length vs))
    | "net_connect", _ ->
        error "E3001"
          "`net_connect` expects (host String, port Int64, timeout Float)"
    | "net_listen", args when List.length args <> 2 ->
        error "E3007"
          (Printf.sprintf
             "`net_listen` expects (host String, port Int64), got %d arguments"
             (List.length args))
    | "net_listen", [ String host; Int64 port ] ->
        Effect.perform (Net_listen (host, Int64.to_int port))
    | "net_listen", _ ->
        error "E3001" "`net_listen` expects (host String, port Int64)"
    | "net_udp_bind", args when List.length args <> 2 ->
        error "E3007"
          (Printf.sprintf
             "`net_udp_bind` expects (host String, port Int64), got %d \
              arguments"
             (List.length args))
    | "net_udp_bind", [ String host; Int64 port ] ->
        Effect.perform (Net_udp_bind (host, Int64.to_int port))
    | "net_udp_bind", _ ->
        error "E3001" "`net_udp_bind` expects (host String, port Int64)"
    | "file_read", args when List.length args <> 1 ->
        error "E3007"
          (Printf.sprintf "`file_read` expects (path String), got %d arguments"
             (List.length args))
    | "file_read", [ String path ] -> Effect.perform (File_read path)
    | "file_read", [ v ] ->
        error "E3001"
          (Printf.sprintf "`file_read` expects a String path, got %s"
             (type_name v))
    | "file_write", args when List.length args <> 2 ->
        error "E3007"
          (Printf.sprintf
             "`file_write` expects (path String, contents String), got %d \
              arguments"
             (List.length args))
    | "file_write", [ String path; String contents ] ->
        Effect.perform (File_write (path, contents))
    | "file_write", [ String _; v ] ->
        error "E3001"
          (Printf.sprintf "`file_write` expects String contents, got %s"
             (type_name v))
    | "file_write", [ v; _ ] ->
        error "E3001"
          (Printf.sprintf "`file_write` expects a String path, got %s"
             (type_name v))
    (* ---- the os module: synchronous POSIX syscalls. OS failures
       raise ordinary Emo exceptions with the OS reason. ---- *)
    | "os_getpid", [] -> Int64 (Int64.of_int (Unix.getpid ()))
    | "os_getpid", vs ->
        error "E3007"
          (Printf.sprintf "`os_getpid` expects no arguments, got %d"
             (List.length vs))
    | "os_getppid", [] -> Int64 (Int64.of_int (Unix.getppid ()))
    | "os_getppid", vs ->
        error "E3007"
          (Printf.sprintf "`os_getppid` expects no arguments, got %d"
             (List.length vs))
    | "os_fork", [] -> os_result (fun () -> Int64 (Int64.of_int (Unix.fork ())))
    | "os_fork", vs ->
        error "E3007"
          (Printf.sprintf "`os_fork` expects no arguments, got %d"
             (List.length vs))
    | "os_waitpid", [ Int64 pid ] ->
        os_try (fun () ->
            (* The stub answers the kernel's own 16-bit wait status word —
               OCaml's process_status carries the signal in the runtime's
               internal numbering — so the Emo-level decoders read the
               kernel encoding, byte-identical with the c runtime's. *)
            let raw = emo_stub_waitpid (Int64.to_int pid) in
            Tuple [ Int64 pid; Int64 (Int64.of_int raw) ])
    | "os_waitpid", vs ->
        error "E3007"
          (Printf.sprintf "`os_waitpid` expects (pid Int64), got %d"
             (List.length vs))
    | "os_waitpid_nohang", [ Int64 pid ] ->
        os_result (fun () ->
            (* The stub answers (pid-or-0, the kernel's own 16-bit wait
               status word): 0 when children exist and none has exited
               yet, the pid beside the raw word when one has — and the
               Unix error raised when the pid is nobody's child, whose
               reason os_result spells byte-identically with the c
               runtime's emo_os_fail. *)
            let r, raw = emo_stub_waitpid_nohang (Int64.to_int pid) in
            Tuple [ Int64 (Int64.of_int r); Int64 (Int64.of_int raw) ])
    | "os_waitpid_nohang", vs ->
        error "E3007"
          (Printf.sprintf "`os_waitpid_nohang` expects (pid Int64), got %d"
             (List.length vs))
    | "os_tty_raw", [ Int64 fd ] ->
        os_result (fun () ->
            (* The stub answers the saved state as opaque words — one
               per eight bytes of the kernel's struct termios — and
               raises the Unix error on a foreign descriptor, whose
               reason os_result spells byte-identically with the c
               runtime's emo_os_fail. *)
            Array
              (Array.map
                 (fun w -> Int64 w)
                 (emo_stub_tty_raw (Int64.to_int fd))))
    | "os_tty_raw", vs ->
        error "E3007"
          (Printf.sprintf "`os_tty_raw` expects (fd Int64), got %d"
             (List.length vs))
    | "os_tty_restore", [ Int64 fd; Array words ] ->
        os_result (fun () ->
            let ints = Array.map (function Int64 w -> w | _ -> 0L) words in
            emo_stub_tty_restore (Int64.to_int fd) ints;
            Int64 0L)
    | "os_tty_restore", vs ->
        error "E3007"
          (Printf.sprintf
             "`os_tty_restore` expects (fd Int64, saved Array Int64), got %d"
             (List.length vs))
    | "os_kill", [ Int64 pid; Int64 sig_no ] ->
        (* The classic range rides ahead of the call, the signal_*
           discipline: an out-of-range number answers the same fixed
           reason on every target, not strerror's whim. *)
        if sig_no < 1L || sig_no > 31L then
          Tuple
            [
              EnumMember ("R", "error");
              String (Printf.sprintf "os: kill %Ld: invalid signal" sig_no);
            ]
        else
          os_result (fun () ->
              Unix.kill (Int64.to_int pid) (Int64.to_int sig_no);
              Int64 0L)
    | "os_kill", vs ->
        error "E3007"
          (Printf.sprintf "`os_kill` expects (pid Int64, sig Int64), got %d"
             (List.length vs))
    | "os_setpgid", [ Int64 pid; Int64 pgid ] ->
        os_result (fun () ->
            emo_stub_setpgid (Int64.to_int pid) (Int64.to_int pgid);
            Int64 0L)
    | "os_setpgid", vs ->
        error "E3007"
          (Printf.sprintf "`os_setpgid` expects (pid Int64, pgid Int64), got %d"
             (List.length vs))
    | "os_pipe", [] ->
        os_result (fun () ->
            let r, w = Unix.pipe () in
            Tuple
              [
                Int64 (Int64.of_int (Obj.magic r : int));
                Int64 (Int64.of_int (Obj.magic w : int));
              ])
    | "os_pipe", vs ->
        error "E3007"
          (Printf.sprintf "`os_pipe` expects no arguments, got %d"
             (List.length vs))
    | "os_execv", [ String path; Array items ] -> (
        (* Success never returns — the process is replaced. Failure is a
           data-driven value: the call returns Void, and the fork child
           follows it with `_exit` (the POSIX idiom; a raise here would
           run the parent's cleanup a second time). *)
        try
          let argv = Array.of_list (List.map to_string (Array.to_list items)) in
          Unix.execv path argv
        with Unix.Unix_error _ -> Void)
    | "os_execv", vs ->
        error "E3007"
          (Printf.sprintf
             "`os_execv` expects (path String, argv Array String), got %d \
              arguments"
             (List.length vs))
    | "os__exit", [ Int64 status ] ->
        let (_ : unit) = Unix._exit (Int64.to_int status) in
        raise Halt_signal
    | "os__exit", vs ->
        error "E3007"
          (Printf.sprintf "`os__exit` expects (status Int64), got %d"
             (List.length vs))
    | "os_open_read", [ String path ] ->
        os_result (fun () ->
            Int64
              (Int64.of_int
                 (Obj.magic (Unix.openfile path [ Unix.O_RDONLY ] 0) : int)))
    | "os_open_read", vs ->
        error "E3007"
          (Printf.sprintf "`os_open_read` expects (path String), got %d"
             (List.length vs))
    | "os_open_write", [ String path ] ->
        os_result (fun () ->
            Int64
              (Int64.of_int
                 (Obj.magic
                    (Unix.openfile path
                       [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_TRUNC ]
                       0o644)
                   : int)))
    | "os_open_write", vs ->
        error "E3007"
          (Printf.sprintf "`os_open_write` expects (path String), got %d"
             (List.length vs))
    | "os_open_append", [ String path ] ->
        os_result (fun () ->
            Int64
              (Int64.of_int
                 (Obj.magic
                    (Unix.openfile path
                       [ Unix.O_WRONLY; Unix.O_CREAT; Unix.O_APPEND ]
                       0o644)
                   : int)))
    | "os_open_append", vs ->
        error "E3007"
          (Printf.sprintf "`os_open_append` expects (path String), got %d"
             (List.length vs))
    | "os_lseek", [ Int64 fd; Int64 offset; Int64 whence ] ->
        if whence < 0L || whence > 2L then
          error "E3007" "`os_lseek` expects whence 0, 1, or 2"
        else
          os_result (fun () ->
              let mode =
                if whence = 0L then Unix.SEEK_SET
                else if whence = 1L then Unix.SEEK_CUR
                else Unix.SEEK_END
              in
              Int64
                (Int64.of_int
                   (Unix.lseek
                      (Obj.magic (Int64.to_int fd) : Unix.file_descr)
                      (Int64.to_int offset) mode)))
    | "os_lseek", vs ->
        error "E3007"
          (Printf.sprintf
             "`os_lseek` expects (fd Int64, offset Int64, whence Int64), got %d"
             (List.length vs))
    | "os_stat", [ String path ] ->
        os_result (fun () ->
            let s = Unix.stat path in
            let kind = if s.Unix.st_kind = Unix.S_DIR then 1L else 0L in
            let ms t = Int64.of_int (Float.to_int (t *. 1000.0)) in
            Tuple
              [
                Int64 kind;
                Int64 (Int64.of_int s.Unix.st_size);
                Int64 (ms s.Unix.st_atime);
                Int64 (ms s.Unix.st_mtime);
                Int64 (ms s.Unix.st_ctime);
              ])
    | "os_stat", vs ->
        error "E3007"
          (Printf.sprintf "`os_stat` expects (path String), got %d"
             (List.length vs))
    | "os_read", [ Int64 fd; Int64 n ] ->
        if n < 0L then error "E3007" "`os_read` expects a non-negative count"
        else
          os_result (fun () ->
              let buf = Bytes.create (Int64.to_int n) in
              let got =
                Unix.read
                  (Obj.magic (Int64.to_int fd) : Unix.file_descr)
                  buf 0 (Int64.to_int n)
              in
              String (Bytes.sub_string buf 0 got))
    | "os_read", vs ->
        error "E3007"
          (Printf.sprintf "`os_read` expects (fd Int64, n Int64), got %d"
             (List.length vs))
    | "rand_bytes", [ Int64 n ] ->
        if n < 0L then error "E3007" "`rand_bytes` expects a non-negative count"
        else rand_result (fun () -> Bytes (read_entropy (Int64.to_int n)))
    | "rand_bytes", vs ->
        error "E3007"
          (Printf.sprintf "`rand_bytes` expects (n Int64), got %d"
             (List.length vs))
    (* ---- the time package: the clock doors and the sleep park ---- *)
    | "time_now_ms", [] ->
        Int64 (Int64.of_float (Unix.gettimeofday () *. 1000.0))
    | "time_now_ms", vs ->
        error "E3007"
          (Printf.sprintf "`time_now_ms` expects no arguments, got %d"
             (List.length vs))
    | "time_mono_ns", [] -> Int64 (emo_stub_monotonic_ns ())
    | "time_mono_ns", vs ->
        error "E3007"
          (Printf.sprintf "`time_mono_ns` expects no arguments, got %d"
             (List.length vs))
    | "time_sleep_ms", [ Int64 ms ] ->
        if ms < 0L then
          error "E3007"
            "`time_sleep_ms` expects a non-negative millisecond count"
        else begin
          Effect.perform (Sleep ms);
          Void
        end
    | "time_sleep_ms", [ v ] ->
        error "E3001"
          (Printf.sprintf
             "`time_sleep_ms` expects an Int64 millisecond count, got %s"
             (type_name v))
    | "time_sleep_ms", vs ->
        error "E3007"
          (Printf.sprintf "`time_sleep_ms` expects (ms Int64), got %d arguments"
             (List.length vs))
    | "os_write", [ Int64 fd; String data ] ->
        os_result (fun () ->
            Int64
              (Int64.of_int
                 (Unix.write
                    (Obj.magic (Int64.to_int fd) : Unix.file_descr)
                    (Bytes.of_string data) 0 (String.length data))))
    | "os_write", vs ->
        error "E3007"
          (Printf.sprintf "`os_write` expects (fd Int64, data String), got %d"
             (List.length vs))
    | "os_close", [ Int64 fd ] ->
        os_result (fun () ->
            Unix.close (Obj.magic (Int64.to_int fd) : Unix.file_descr);
            Int64 0L)
    | "os_close", vs ->
        error "E3007"
          (Printf.sprintf "`os_close` expects (fd Int64), got %d"
             (List.length vs))
    | "os_list_dir", [ String path ] ->
        os_result (fun () ->
            (* opendir, not Sys.readdir: the failure rides the
               Unix_error branch, so the reason names the call
               (`os: opendir p: ...`) — the text the c runtime prints
               for the same miss. *)
            let dir = Unix.opendir path in
            let rec collect acc =
              match Unix.readdir dir with
              | "." | ".." -> collect acc
              | name -> collect (name :: acc)
              | exception End_of_file ->
                  Unix.closedir dir;
                  Array.of_list (List.rev acc)
            in
            let names = collect [] in
            Array.sort compare names;
            Array (Array.map (fun s -> String s) names))
    | "os_list_dir", vs ->
        error "E3007"
          (Printf.sprintf "`os_list_dir` expects (path String), got %d"
             (List.length vs))
    | "os_mkdir", [ String path ] ->
        os_result (fun () ->
            Unix.mkdir path 0o755;
            Int64 0L)
    | "os_mkdir", vs ->
        error "E3007"
          (Printf.sprintf "`os_mkdir` expects (path String), got %d"
             (List.length vs))
    | "os_rmdir", [ String path ] ->
        os_result (fun () ->
            Unix.rmdir path;
            Int64 0L)
    | "os_rmdir", vs ->
        error "E3007"
          (Printf.sprintf "`os_rmdir` expects (path String), got %d"
             (List.length vs))
    | "os_unlink", [ String path ] ->
        os_result (fun () ->
            Unix.unlink path;
            Int64 0L)
    | "os_unlink", vs ->
        error "E3007"
          (Printf.sprintf "`os_unlink` expects (path String), got %d"
             (List.length vs))
    | "os_rename", [ String old_path; String new_path ] ->
        os_result (fun () ->
            Unix.rename old_path new_path;
            Int64 0L)
    | "os_rename", vs ->
        error "E3007"
          (Printf.sprintf
             "`os_rename` expects (old_path String, new_path String), got %d"
             (List.length vs))
    | "os_getcwd", [] -> String (Sys.getcwd ())
    | "os_getcwd", vs ->
        error "E3007"
          (Printf.sprintf "`os_getcwd` expects no arguments, got %d"
             (List.length vs))
    | "os_chdir", [ String path ] ->
        os_result (fun () ->
            Unix.chdir path;
            Int64 0L)
    | "os_chdir", vs ->
        error "E3007"
          (Printf.sprintf "`os_chdir` expects (path String), got %d"
             (List.length vs))
    | "os_dup2", [ Int64 old_fd; Int64 new_fd ] ->
        os_result (fun () ->
            Unix.dup2
              (Obj.magic (Int64.to_int old_fd) : Unix.file_descr)
              (Obj.magic (Int64.to_int new_fd) : Unix.file_descr);
            Int64 0L)
    | "os_dup2", vs ->
        error "E3007"
          (Printf.sprintf
             "`os_dup2` expects (old_fd Int64, new_fd Int64), got %d"
             (List.length vs))
    | "os_execvp", [ String file; Array items ] -> (
        (* Success never returns — the process is replaced, the file
           found through PATH. Failure is a data-driven value: the
           errno reason, spelled without the file name so the text is
           byte-identical with the c runtime's emo_os_fail (Unix_error
           would carry the name as its argument) — the fork child's
           cue to `_exit`. *)
        try
          let argv = Array.of_list (List.map to_string (Array.to_list items)) in
          (Unix.execvp file argv : unit);
          Int64 0L
        with Unix.Unix_error (e, _, _) ->
          Tuple
            [
              EnumMember ("R", "error");
              String (Printf.sprintf "os: execvp: %s" (Unix.error_message e));
            ])
    | "os_execvp", vs ->
        error "E3007"
          (Printf.sprintf
             "`os_execvp` expects (file String, argv Array String), got %d \
              arguments"
             (List.length vs))
    | "os_isatty", [ Int64 fd ] ->
        Bool (Unix.isatty (Obj.magic (Int64.to_int fd) : Unix.file_descr))
    | "os_isatty", vs ->
        error "E3007"
          (Printf.sprintf "`os_isatty` expects (fd Int64), got %d"
             (List.length vs))
    | "os_argv", [] -> Array (Array.map (fun s -> String s) Sys.argv)
    | "os_argv", vs ->
        error "E3007"
          (Printf.sprintf "`os_argv` expects no arguments, got %d"
             (List.length vs))
    | "os_getenv", [ String name ] -> (
        (* The unset answer is written by hand, not ridden through
           os_result: the reason names the miss (`is not set`), the same
           text the c runtime prints for it. *)
        match Sys.getenv_opt name with
        | Some v -> Tuple [ EnumMember ("R", "ok"); String v ]
        | None ->
            Tuple
              [
                EnumMember ("R", "error");
                String (Printf.sprintf "os: getenv %s: is not set" name);
              ])
    | "os_getenv", vs ->
        error "E3007"
          (Printf.sprintf "`os_getenv` expects (name String), got %d"
             (List.length vs))
    | "os_shm_open", args when List.length args <> 1 ->
        error "E3007"
          (Printf.sprintf
             "`os_shm_open` expects (name String), got %d arguments"
             (List.length args))
    | "os_shm_open", [ String path ] ->
        (* The pool fd: a private regular file at `path`, unlinked at
           birth — seekable and mappable on both platforms (macOS's
           POSIX shm objects refuse read and pwrite outright), the
           shape the wl_shm pool accepts. The name's whole life is
           this call: a second open of it refuses (O_EXCL) instead of
           silently sharing. *)
        os_result (fun () ->
            let fd =
              Unix.openfile path
                [ Unix.O_CREAT; Unix.O_EXCL; Unix.O_RDWR ]
                0o600
            in
            (try Unix.unlink path with Unix.Unix_error _ -> ());
            Int64 (Int64.of_int (int_of_unix_fd fd)))
    | "os_shm_open", _ -> error "E3001" "`os_shm_open` expects (name String)"
    | "os_ftruncate", args when List.length args <> 2 ->
        error "E3007"
          (Printf.sprintf
             "`os_ftruncate` expects (fd Int64, size Int64), got %d arguments"
             (List.length args))
    | "os_ftruncate", [ Int64 fd; Int64 size ] ->
        os_result (fun () ->
            emo_stub_ftruncate (Int64.to_int fd) size;
            Int64 0L)
    | "os_ftruncate", _ ->
        error "E3001" "`os_ftruncate` expects (fd Int64, size Int64)"
    | "os_pwrite", args when List.length args <> 3 ->
        error "E3007"
          (Printf.sprintf
             "`os_pwrite` expects (fd Int64, data String, offset Int64), got \
              %d             arguments"
             (List.length args))
    | "os_pwrite", [ Int64 fd; String data; Int64 offset ] ->
        os_result (fun () ->
            let fd = Int64.to_int fd in
            let bytes = Bytes.of_string data in
            let len = Bytes.length bytes in
            let rec put off total =
              if off >= len then total
              else begin
                let n =
                  emo_stub_pwrite fd bytes (Int64.add offset (Int64.of_int off))
                in
                if n <= 0 then raise (Unix.Unix_error (Unix.EIO, "pwrite", ""))
                else put (off + n) (total + n)
              end
            in
            Int64 (Int64.of_int (put 0 0)))
    | "os_pwrite", _ ->
        error "E3001"
          "`os_pwrite` expects (fd Int64, data String, offset Int64)"
    | "os_setenv", [ String name; String value ] -> (
        (* The reason names `setenv` — the call the c runtime makes —
           not the OCaml putenv underneath. *)
        try
          Unix.putenv name value;
          Tuple [ EnumMember ("R", "ok"); Int64 0L ]
        with Unix.Unix_error (e, _, _) ->
          Tuple
            [
              EnumMember ("R", "error");
              String
                (Printf.sprintf "os: setenv %s: %s" name (Unix.error_message e));
            ])
    | "os_setenv", vs ->
        error "E3007"
          (Printf.sprintf
             "`os_setenv` expects (name String, value String), got %d"
             (List.length vs))
    | "os_unsetenv", [ String name ] -> (
        try
          Unix.unsetenv name;
          Tuple [ EnumMember ("R", "ok"); Int64 0L ]
        with Unix.Unix_error (e, _, _) ->
          Tuple
            [
              EnumMember ("R", "error");
              String
                (Printf.sprintf "os: unsetenv %s: %s" name
                   (Unix.error_message e));
            ])
    | "os_unsetenv", vs ->
        error "E3007"
          (Printf.sprintf "`os_unsetenv` expects (name String), got %d"
             (List.length vs))
    | "os_signal_ignore", [ Int64 sig_no ] ->
        os_signal_mode "signal_ignore" sig_no Sys.Signal_ignore
    | "os_signal_ignore", vs ->
        error "E3007"
          (Printf.sprintf "`os_signal_ignore` expects (sig Int64), got %d"
             (List.length vs))
    | "os_signal_default", [ Int64 sig_no ] ->
        os_signal_mode "signal_default" sig_no Sys.Signal_default
    | "os_signal_default", vs ->
        error "E3007"
          (Printf.sprintf "`os_signal_default` expects (sig Int64), got %d"
             (List.length vs))
    | "net_connect_unix", args when List.length args <> 2 ->
        error "E3007"
          (Printf.sprintf
             "`net_connect_unix` expects (path String, timeout Float64), got \
              %d arguments"
             (List.length args))
    | "net_connect_unix", [ String path; Float timeout ] ->
        Effect.perform (Net_connect_unix (path, timeout))
    | "net_connect_unix", _ ->
        error "E3001"
          "`net_connect_unix` expects (path String, timeout Float64)"
    | "net_listen_unix", args when List.length args <> 1 ->
        error "E3007"
          (Printf.sprintf
             "`net_listen_unix` expects (path String), got %d arguments"
             (List.length args))
    | "net_listen_unix", [ String path ] ->
        Effect.perform (Net_listen_unix path)
    | "net_listen_unix", _ ->
        error "E3001" "`net_listen_unix` expects (path String)"
    | "net_sendmsg_fd", args when List.length args <> 3 ->
        error "E3007"
          (Printf.sprintf
             "`net_sendmsg_fd` expects (conn TcpConn, data String, fd Int64), \
              got %d             arguments"
             (List.length args))
    | "net_sendmsg_fd", [ TcpConn c; String data; Int64 pass_fd ] ->
        Effect.perform (Net_sendmsg_fd (c, data, pass_fd))
    | "net_sendmsg_fd", _ ->
        error "E3001"
          "`net_sendmsg_fd` expects (conn TcpConn, data String, fd Int64)"
    | "net_recvmsg_fd", args when List.length args <> 2 ->
        error "E3007"
          (Printf.sprintf
             "`net_recvmsg_fd` expects (conn TcpConn, cap Int64), got %d \
              arguments"
             (List.length args))
    | "net_recvmsg_fd", [ TcpConn c; Int64 cap ] ->
        Effect.perform (Net_recvmsg_fd (c, cap))
    | "net_recvmsg_fd", _ ->
        error "E3001" "`net_recvmsg_fd` expects (conn TcpConn, cap Int64)"
    | "net_tls_connect", args when List.length args <> 3 ->
        error "E3007"
          (Printf.sprintf
             "`net_tls_connect` expects (host String, port Int64, timeout \
              Float64), got %d arguments"
             (List.length args))
    | "net_tls_connect", [ String host; Int64 port; Float timeout ] ->
        (* The handler resolves the host, then connects and shakes
           hands; failure rides back in the tuple. *)
        Effect.perform
          (Net_tls_connect
             (host, Int64.to_int port, timeout, default_tls_client_options))
    | "net_tls_connect", _ ->
        error "E3001"
          "`net_tls_connect` expects (host String, port Int64, timeout Float64)"
    | "net_tls_connect_insecure", args when List.length args <> 3 ->
        error "E3007"
          (Printf.sprintf
             "`net_tls_connect_insecure` expects (host String, port Int64, \
              timeout Float64), got %d arguments"
             (List.length args))
    | "net_tls_connect_insecure", [ String host; Int64 port; Float timeout ] ->
        Effect.perform
          (Net_tls_connect
             ( host,
               Int64.to_int port,
               timeout,
               { default_tls_client_options with tls_insecure = true } ))
    | "net_tls_connect_insecure", _ ->
        error "E3001"
          "`net_tls_connect_insecure` expects (host String, port Int64, \
           timeout Float64)"
    | "net_tls_connect_with", args when List.length args <> 8 ->
        error "E3007"
          (Printf.sprintf
             "`net_tls_connect_with` expects (host String, port Int64, timeout \
              Float64, ca_file String, client_cert_file String, \
              client_key_file String, server_name String, insecure Bool), got \
              %d arguments"
             (List.length args))
    | ( "net_tls_connect_with",
        [
          String host;
          Int64 port;
          Float timeout;
          String ca_file;
          String cert_file;
          String key_file;
          String server_name;
          Bool insecure;
        ] ) ->
        Effect.perform
          (Net_tls_connect
             ( host,
               Int64.to_int port,
               timeout,
               {
                 tls_ca_file = ca_file;
                 tls_client_cert_file = cert_file;
                 tls_client_key_file = key_file;
                 tls_server_name = server_name;
                 tls_insecure = insecure;
               } ))
    | "net_tls_connect_with", _ ->
        error "E3001"
          "`net_tls_connect_with` expects (host String, port Int64, timeout \
           Float64, ca_file String, client_cert_file String, client_key_file \
           String, server_name String, insecure Bool)"
    | "net_tls_wrap", args when List.length args <> 6 ->
        error "E3007"
          (Printf.sprintf
             "`net_tls_wrap` expects (conn TcpConn, server_name String, \
              ca_file String, client_cert_file String, client_key_file String, \
              insecure Bool), got %d arguments"
             (List.length args))
    | ( "net_tls_wrap",
        [
          TcpConn c;
          String server_name;
          String ca_file;
          String cert_file;
          String key_file;
          Bool insecure;
        ] ) ->
        Effect.perform
          (Net_tls_wrap
             ( c,
               {
                 tls_ca_file = ca_file;
                 tls_client_cert_file = cert_file;
                 tls_client_key_file = key_file;
                 tls_server_name = server_name;
                 tls_insecure = insecure;
               } ))
    | "net_tls_wrap", _ ->
        error "E3001"
          "`net_tls_wrap` expects (conn TcpConn, server_name String, ca_file \
           String, client_cert_file String, client_key_file String, insecure \
           Bool)"
    | "net_listen_tls", args when List.length args <> 4 ->
        error "E3007"
          (Printf.sprintf
             "`net_listen_tls` expects (host String, port Int64, cert_path \
              String, key_path String), got %d arguments"
             (List.length args))
    | "net_listen_tls", [ String host; Int64 port; String cert; String key ] ->
        Effect.perform
          (Net_tls_listen
             (host, Int64.to_int port, cert, key, default_tls_server_options))
    | "net_listen_tls", _ ->
        error "E3001"
          "`net_listen_tls` expects (host String, port Int64, cert_path \
           String, key_path String)"
    | "net_listen_tls_with", args when List.length args <> 6 ->
        error "E3007"
          (Printf.sprintf
             "`net_listen_tls_with` expects (host String, port Int64, \
              cert_path String, key_path String, ca_file String, \
              require_client_cert Bool), got %d arguments"
             (List.length args))
    | ( "net_listen_tls_with",
        [
          String host;
          Int64 port;
          String cert;
          String key;
          String ca_file;
          Bool require_client_cert;
        ] ) ->
        Effect.perform
          (Net_tls_listen
             ( host,
               Int64.to_int port,
               cert,
               key,
               {
                 tls_client_ca_file = ca_file;
                 tls_require_client_cert = require_client_cert;
               } ))
    | "net_listen_tls_with", _ ->
        error "E3001"
          "`net_listen_tls_with` expects (host String, port Int64, cert_path \
           String, key_path String, ca_file String, require_client_cert Bool)"
    | _ ->
        error "E3007"
          (Printf.sprintf "unknown runtime implementation `%s`" name)

  let call_builtin (name : string) (args : value list) : value =
    apply_builtin name args

  let call_runtime_impl (name : string) (args : value list) : value =
    apply_runtime_impl name args
end

module Emo_runtime = struct
  exception Return_signal of Emo_eval.value
  (* a non-tail [return] unwinds its function through this *)

  exception Arity_error of string

  let arity_error name expected got =
    raise
      (Arity_error
         (Printf.sprintf "`%s` expects %d argument%s, got %d" name expected
            (if expected = 1 then "" else "s")
            got))

  (* ---- Unboxing ---- *)

  let type_error v expected =
    Printf.sprintf "expected %s, got %s" expected (Emo_eval.type_name v)

  let check_param (v : Emo_eval.value) pname expected kind arity : Emo_eval.value =
    let is_tuple = arity >= 0 in
    let ok =
      if is_tuple then (
        match v with
        | Emo_eval.Tuple items -> List.length items = arity
        | _ -> false)
      else Emo_eval.type_name v = kind
    in
    if ok then v
    else
      let got =
        if is_tuple then (
          match v with
          | Emo_eval.Tuple items ->
              Printf.sprintf "a tuple of %d elements" (List.length items)
          | _ -> Emo_eval.type_name v)
        else Emo_eval.type_name v
      in
      Emo_eval.error "E3007"
        (Printf.sprintf "argument `%s` expects %s, got %s" pname expected got)

  (* A gradual operator on two values of different kinds refuses with the
     interpreter's own sentence (E3001): the operator, the rule, and both
     kinds. *)
  let type_mismatch op expects a b =
    failwith
      (Printf.sprintf "operator `%s` expects %s, got %s and %s" op expects
         (Emo_eval.type_name a) (Emo_eval.type_name b))

  let unbox_bool v =
    match v with
    | Emo_eval.Bool b -> b
    | other -> failwith (type_error other "Bool")

  let unbox_int64 v =
    match v with
    | Emo_eval.Int64 n -> n
    | other -> failwith (type_error other "Int64")

  let unbox_float64 v =
    match v with
    | Emo_eval.Float f -> f
    | other -> failwith (type_error other "Float64")

  let unbox_string v =
    match v with
    | Emo_eval.String s -> s
    | other -> failwith (type_error other "String")

  let unbox_pid v =
    match v with
    | Emo_eval.Pid p -> p
    | other -> failwith (type_error other "Pid")

  let unbox_conn v =
    match v with
    | Emo_eval.TcpConn c -> c
    | other -> failwith (type_error other "TcpConn")

  let box_int64 n = Emo_eval.Int64 n
  let box_float64 f = Emo_eval.Float f
  let box_bool b = Emo_eval.Bool b
  let box_string s = Emo_eval.String s
  let box_char c = Emo_eval.Char c

  let bytes_new (v : Emo_eval.value) : Emo_eval.value =
    match v with
    | Emo_eval.Int64 n when n >= 0L ->
        Emo_eval.Bytes (Bytes.make (Int64.to_int n) '\000')
    | Emo_eval.Int64 n ->
        failwith
          (Printf.sprintf "`Bytes.new` needs a non-negative length, got %Ld" n)
    | v -> failwith (type_error v "Int64")

  (* ---- The Map: a mutable, insertion-ordered hash table ---- *)

  let map_key_ok = function
    | Emo_eval.String _ | Emo_eval.Int64 _ | Emo_eval.Byte _ | Emo_eval.Bool _
    | Emo_eval.Char _ | Emo_eval.Float _ ->
        true
    | _ -> false

  let map_key_rule =
    "a map key must be a String, Int64, Byte, Bool, Char, or Float64"

  (* The sort's three-way compare. Floats answer `<` twice, then the
     NaN rule: a NaN sorts after every number, two NaNs equal — a
     total order, so every stable sort agrees on it. Strings answer
     byte order. *)
  let emo_scalar_compare (a : Emo_eval.value) (b : Emo_eval.value) : int =
    match (a, b) with
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Int64.compare x y
    | Emo_eval.Float x, Emo_eval.Float y ->
        if x < y then -1
        else if y < x then 1
        else if x <> x then if y <> y then 0 else 1
        else if y <> y then -1
        else 0
    | Emo_eval.String x, Emo_eval.String y -> String.compare x y
    | Emo_eval.Byte x, Emo_eval.Byte y -> Int.compare x y
    | Emo_eval.Char x, Emo_eval.Char y -> Int.compare x y
    | Emo_eval.Bool x, Emo_eval.Bool y ->
        Int.compare (if x then 1 else 0) (if y then 1 else 0)
    | _ -> 0

  let emo_array_sort (xs : Emo_eval.value array) : Emo_eval.value array =
    xs |> Array.to_list |> List.stable_sort emo_scalar_compare |> Array.of_list

  let map_insert (m : Emo_eval.emo_map) (k : Emo_eval.value)
      (v : Emo_eval.value) : unit =
    if not (map_key_ok k) then failwith map_key_rule;
    if Hashtbl.mem m.entries k then Hashtbl.replace m.entries k v
    else (
      Hashtbl.add m.entries k v;
      m.order <- k :: m.order)

  let map_new (pairs : Emo_eval.value list) : Emo_eval.value =
    let m = { Emo_eval.entries = Hashtbl.create 8; order = [] } in
    List.iter
      (fun p ->
        match p with
        | Emo_eval.Tuple [ k; v ] -> map_insert m k v
        | _ -> failwith "`Map.new` takes (key, value) pairs of two elements")
      pairs;
    Emo_eval.Map m

  (* ---- Operators (tag-checked, mirroring the evaluator) ---- *)

  (* The float answers: every float operation hands back a finite
     binary64 or the program refuses — an infinity or a NaN is not a
     value in Emo (the BEAM cannot hold one), so IEEE hardware never
     gets the last word. A zero divisor refuses with the evaluator's
     own sentence (E3005); arithmetic that leaves the range refuses
     with E3015. -0.0 compares equal to 0.0, the evaluator's own test. *)
  let fadd x y =
    let r = x +. y in
    if Float.is_finite r then r else Emo_eval.error "E3015" "float overflow"

  let fsub x y =
    let r = x -. y in
    if Float.is_finite r then r else Emo_eval.error "E3015" "float overflow"

  let fmul x y =
    let r = x *. y in
    if Float.is_finite r then r else Emo_eval.error "E3015" "float overflow"

  let fdiv x y =
    if y = 0.0 then Emo_eval.error "E3005" "division by zero";
    let r = x /. y in
    if Float.is_finite r then r else Emo_eval.error "E3015" "float overflow"

  let fmod x y =
    if y = 0.0 then Emo_eval.error "E3005" "division by zero";
    Float.rem x y
  (* the remainder never leaves the range *)

  (* Fixed-width arithmetic wraps in two's complement; Byte, being
     unsigned, wraps modulo 256 — the evaluator's rule, mirrored here. *)
  let add a b =
    match (a, b) with
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Int64 (Int64.add x y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Byte ((x + y) land 255)
    | Emo_eval.Float x, Emo_eval.Float y -> Emo_eval.Float (fadd x y)
    | Emo_eval.String x, Emo_eval.String y -> Emo_eval.String (x ^ y)
    | _ -> type_mismatch "+" "two numbers or two strings" a b

  let sub a b =
    match (a, b) with
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Int64 (Int64.sub x y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Byte ((x - y) land 255)
    | Emo_eval.Float x, Emo_eval.Float y -> Emo_eval.Float (fsub x y)
    | _ -> type_mismatch "-" "two numbers" a b

  let mul a b =
    match (a, b) with
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Int64 (Int64.mul x y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Byte (x * y land 255)
    | Emo_eval.Float x, Emo_eval.Float y -> Emo_eval.Float (fmul x y)
    | _ -> type_mismatch "*" "two numbers" a b

  let div a b =
    match (a, b) with
    | Emo_eval.Int64 _, Emo_eval.Int64 0L -> failwith "division by zero"
    | Emo_eval.Byte _, Emo_eval.Byte 0 -> failwith "division by zero"
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Int64 (Int64.div x y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Byte (x / y)
    | Emo_eval.Float x, Emo_eval.Float y -> Emo_eval.Float (fdiv x y)
    | _ -> type_mismatch "/" "two numbers" a b

  let modulo a b =
    match (a, b) with
    | Emo_eval.Int64 _, Emo_eval.Int64 0L -> failwith "division by zero"
    | Emo_eval.Byte _, Emo_eval.Byte 0 -> failwith "division by zero"
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Int64 (Int64.rem x y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Byte (x mod y)
    | Emo_eval.Float x, Emo_eval.Float y -> Emo_eval.Float (fmod x y)
    | _ -> type_mismatch "%" "two numbers" a b

  (* Bitwise work is integer work: no float coercion, and out-of-range
     shift counts are an error, never a silent platform wrap. *)
  let shift_count = function
    | Emo_eval.Int64 y when y >= 0L -> Int64.to_int y
    | v -> failwith (type_error v "non-negative shift count")

  let bit_and a b =
    match (a, b) with
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Int64 (Int64.logand x y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Byte (x land y)
    | _ -> type_mismatch "&" "two Int64s or two Bytes" a b

  let bit_or a b =
    match (a, b) with
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Int64 (Int64.logor x y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Byte (x lor y)
    | _ -> type_mismatch "|" "two Int64s or two Bytes" a b

  let bit_xor a b =
    match (a, b) with
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Int64 (Int64.logxor x y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Byte (x lxor y)
    | _ -> type_mismatch "^" "two Int64s or two Bytes" a b

  (* Fixed-width shift counts are their own width; the count saturates at
     the width, matching the evaluator. *)
  let shl a b =
    match (a, b) with
    | Emo_eval.Int64 x, Emo_eval.Int64 c ->
        if c < 0L then failwith "shift count must be non-negative"
        else if c >= 64L then Emo_eval.Int64 0L
        else Emo_eval.Int64 (Int64.shift_left x (Int64.to_int c))
    | Emo_eval.Byte x, Emo_eval.Byte c ->
        if c >= 8 then Emo_eval.Byte 0 else Emo_eval.Byte ((x lsl c) land 255)
    | _ -> type_mismatch "<<" "two Int64s or two Bytes" a b

  let shr a b =
    match (a, b) with
    | Emo_eval.Int64 x, Emo_eval.Int64 c ->
        if c < 0L then failwith "shift count must be non-negative"
        else if c >= 64L then Emo_eval.Int64 (if x < 0L then -1L else 0L)
        else Emo_eval.Int64 (Int64.shift_right x (Int64.to_int c))
    | Emo_eval.Byte x, Emo_eval.Byte c ->
        if c >= 8 then Emo_eval.Byte 0 else Emo_eval.Byte (x lsr c)
    | _ -> type_mismatch ">>" "two Int64s or two Bytes" a b

  let bit_not = function
    | Emo_eval.Int64 x -> Emo_eval.Int64 (Int64.lognot x)
    | Emo_eval.Byte x -> Emo_eval.Byte (lnot x land 255)
    | v ->
        failwith
          (Printf.sprintf "operator `~` expects an Int64, got %s"
             (Emo_eval.type_name v))

  (* Native-int shifts for the specialized path: the operands are already
     unboxed, so the guard must live here rather than in emitted code. *)
  let shl_int (x : int) (count : int) : int =
    if count < 0 then failwith "shift count must be non-negative"
    else if count >= 63 then 0
    else x lsl count

  (* 64-bit shifts for the specialized path's boxed Int64.t. *)
  let shl_i64 (x : int64) (count : int64) : int64 =
    let c = Int64.to_int count in
    if c < 0 then failwith "shift count must be non-negative"
    else if c >= 64 then 0L
    else Int64.shift_left x c

  let shr_i64 (x : int64) (count : int64) : int64 =
    let c = Int64.to_int count in
    if c < 0 then failwith "shift count must be non-negative"
    else if c >= 64 then if x < 0L then -1L else 0L
    else Int64.shift_right x c

  let shr_int (x : int) (count : int) : int =
    if count < 0 then failwith "shift count must be non-negative"
    else if count >= 63 then if x < 0 then -1 else 0
    else x asr count

  let lt a b =
    match (a, b) with
    | Emo_eval.String x, Emo_eval.String y ->
        Emo_eval.Bool (String.compare x y < 0)
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Bool (x < y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Bool (x < y)
    | Emo_eval.Float x, Emo_eval.Float y -> Emo_eval.Bool (x < y)
    | _ -> type_mismatch "<" "two numbers" a b

  let le a b =
    match (a, b) with
    | Emo_eval.String x, Emo_eval.String y ->
        Emo_eval.Bool (String.compare x y <= 0)
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Bool (x <= y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Bool (x <= y)
    | Emo_eval.Float x, Emo_eval.Float y -> Emo_eval.Bool (x <= y)
    | _ -> type_mismatch "<=" "two numbers" a b

  let gt a b =
    match (a, b) with
    | Emo_eval.String x, Emo_eval.String y ->
        Emo_eval.Bool (String.compare x y > 0)
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Bool (x > y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Bool (x > y)
    | Emo_eval.Float x, Emo_eval.Float y -> Emo_eval.Bool (x > y)
    | _ -> type_mismatch ">" "two numbers" a b

  let ge a b =
    match (a, b) with
    | Emo_eval.String x, Emo_eval.String y ->
        Emo_eval.Bool (String.compare x y >= 0)
    | Emo_eval.Int64 x, Emo_eval.Int64 y -> Emo_eval.Bool (x >= y)
    | Emo_eval.Byte x, Emo_eval.Byte y -> Emo_eval.Bool (x >= y)
    | Emo_eval.Float x, Emo_eval.Float y -> Emo_eval.Bool (x >= y)
    | _ -> type_mismatch ">=" "two numbers" a b

  let eq a b = Emo_eval.Bool (Emo_eval.equal_value a b)
  let ne a b = Emo_eval.Bool (not (Emo_eval.equal_value a b))

  (* `&&`/`||` short-circuit: the right operand rides a thunk, so a
     false guard never evaluates it — matching the interpreter and the
     other targets. Each side the run actually evaluates is checked:
     the interpreter's own sentence names the operator and the kind it
     met (a bare `expected Bool` read as a crash report before). *)
  let bool_checked op (v : Emo_eval.value) : bool =
    match v with
    | Emo_eval.Bool b -> b
    | other ->
        failwith
          (Printf.sprintf "operator `%s` expects two Bools, got %s" op
             (Emo_eval.type_name other))

  let and_l a (rb : unit -> Emo_eval.value) : Emo_eval.value =
    if bool_checked "&&" a then Emo_eval.Bool (bool_checked "&&" (rb ()))
    else Emo_eval.Bool false

  let or_l a (rb : unit -> Emo_eval.value) : Emo_eval.value =
    if bool_checked "||" a then Emo_eval.Bool true
    else Emo_eval.Bool (bool_checked "||" (rb ()))

  let not_ v =
    match v with
    | Emo_eval.Bool b -> Emo_eval.Bool (not b)
    | other ->
        failwith
          (Printf.sprintf "operator `!` expects a Bool, got %s"
             (Emo_eval.type_name other))

  let no_return () = failwith "reached the end of a function without `return`"

  let case_error v =
    failwith
      (Printf.sprintf "no `case` branch matched this %s value"
         (Emo_eval.type_name v))

  let neg v = Emo_eval.Int64 (Int64.neg (unbox_int64 v))

  let negf v =
    match v with
    | Emo_eval.Float f -> Emo_eval.Float (-.f)
    | Emo_eval.Int64 n -> Emo_eval.Int64 (Int64.neg n)
    | other ->
        failwith
          (Printf.sprintf "operator `-` expects a number, got %s"
             (Emo_eval.type_name other))

  (* ---- Objects and values ---- *)

  let new_obj name methods =
    (* Returns the [obj_handle] so the constructor can wrap it once; call
       [Emo_eval.Obj] on the result. *)
    Emo_eval.new_obj name methods

  let obj_set_field self name v =
    match self with
    | Emo_eval.Obj o -> Emo_eval.obj_set_field o name v
    | other -> failwith (type_error other "an object under construction")

  let field obj name =
    match obj with
    | Emo_eval.Obj o -> (
        match List.assoc_opt name o.Emo_eval.ofields with
        | Some v -> v
        | None ->
            failwith (Printf.sprintf "`%s` has no field `%s`" o.ocname name))
    | Emo_eval.Instance i -> (
        match List.assoc_opt name i.Emo_eval.ifields with
        | Some v -> v
        | None ->
            failwith
              (Printf.sprintf "`%s` has no field `%s`" i.Emo_eval.iclass.cname
                 name))
    | other -> failwith (type_error other "an instance")

  let exception_new (message : Emo_eval.value) (data : Emo_eval.value option) :
      Emo_eval.value =
    let exception_class =
      { Emo_eval.cname = "Exception"; cmethods = []; builtin_exception = true }
    in
    let data =
      match data with
      | Some v -> v
      | None -> Emo_eval.Map { Emo_eval.entries = Hashtbl.create 8; order = [] }
    in
    Emo_eval.Instance
      {
        iclass = exception_class;
        ifields = [ ("message", message); ("data", data) ];
      }

  let box_new v = Emo_eval.Box (ref v)

  (* Atomic.new(v): the synchronized cell. The OCaml runtime runs every
     Emo process on one scheduler domain (CHECK.md, the atomic memory
     model), so the cell is a `value Atomic.t` and the operations are
     exact on it; the fetch family is the compare-and-set loop the
     design note names, because the cell's payload is a boxed value. *)
  let atomic_new v = Emo_eval.Atomic (Atomic.make v)

  (* List.new(array): copies the elements into a fresh deque, front to
     back. The argument must be an Array — anything else is the E3001
     type error. *)
  let list_new (v : Emo_eval.value) : Emo_eval.value =
    match v with
    | Emo_eval.Array xs ->
        let l = Emo_eval.fresh_list () in
        Array.iter (Emo_eval.list_push_back l) xs;
        Emo_eval.List l
    | other ->
        Emo_eval.error "E3001"
          (Printf.sprintf "`List.new` expects an Array, got %s"
             (Emo_eval.type_name other))

  (* ArrayBuilder.new(): the builder is born empty. *)
  let builder_new () : Emo_eval.value =
    Emo_eval.Builder (Emo_eval.fresh_builder ())

  let index collection i =
    match (collection, i) with
    | Emo_eval.Array xs, Emo_eval.Int64 n ->
        if n >= 0L && n < Int64.of_int (Array.length xs) then
          xs.(Int64.to_int n)
        else failwith (Printf.sprintf "index %Ld is out of bounds" n)
    | Emo_eval.Tuple xs, Emo_eval.Int64 n ->
        if n >= 0L && n < Int64.of_int (List.length xs) then
          List.nth xs (Int64.to_int n)
        else failwith (Printf.sprintf "index %Ld is out of bounds" n)
    | _ -> failwith "indexing expects an Array or Tuple and an Int64"

  (* The element store behind `arr[i] = v`: the array mutates in place,
     every holder of the value seeing the write; the bounds rule is the
     read's own story, the interpreter's E3004 text. *)
  let array_set collection i v =
    match (collection, i) with
    | Emo_eval.Array xs, Emo_eval.Int64 n ->
        if n >= 0L && n < Int64.of_int (Array.length xs) then
          xs.(Int64.to_int n) <- v
        else
          failwith
            (Printf.sprintf "index %Ld is out of bounds for a length-%d Array" n
               (Array.length xs))
    | Emo_eval.Tuple _, _ -> failwith "a tuple is immutable; nothing to assign"
    | _, _ -> failwith "`a[i] = v` assigns into an Array"

  let interpolate parts =
    Emo_eval.String
      (String.concat "" (List.map (fun p -> Emo_eval.to_string p) parts))

  (* ---- Method dispatch: the shared native methods over values ---- *)

  let method_call self name args =
    let argc = List.length args in
    let none_expected () =
      if argc <> 0 then
        failwith (Printf.sprintf "`%s` expects no arguments, got %d" name argc)
    in
    let one_expected () =
      if argc <> 1 then
        failwith (Printf.sprintf "`%s` expects 1 argument, got %d" name argc)
    in
    match (self, name) with
    | Emo_eval.Bytes b, "to_string" ->
        none_expected ();
        Emo_eval.String (Bytes.to_string b)
    | Emo_eval.Bytes b, "length" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_int (Bytes.length b))
    | Emo_eval.Bytes b, "to_hex" ->
        none_expected ();
        let digits = "0123456789abcdef" in
        let out = Bytes.create (2 * Bytes.length b) in
        for i = 0 to Bytes.length b - 1 do
          let v = Char.code (Bytes.get b i) in
          Bytes.set out (2 * i) digits.[v lsr 4];
          Bytes.set out ((2 * i) + 1) digits.[v land 15]
        done;
        Emo_eval.String (Bytes.to_string out)
    | Emo_eval.Bytes b, "get" -> (
        one_expected ();
        match args with
        | [ Emo_eval.Int64 i ] when i >= 0L && i < Int64.of_int (Bytes.length b)
          ->
            Emo_eval.Int64
              (Int64.of_int (Char.code (Bytes.get b (Int64.to_int i))))
        | [ Emo_eval.Int64 i ] ->
            failwith
              (Printf.sprintf "index %Ld is out of bounds for a length-%d Bytes"
                 i (Bytes.length b))
        | [ v ] -> failwith (type_error v "Int64")
        | _ -> failwith "`get` expects 1 argument")
    | Emo_eval.Bytes b, "set" -> (
        if argc <> 2 then failwith "`set` expects 2 arguments";
        match args with
        | [ Emo_eval.Int64 i; Emo_eval.Int64 v ]
          when i >= 0L && i < Int64.of_int (Bytes.length b) ->
            if v < 0L || v > 255L then
              failwith
                (Printf.sprintf
                   "byte value %Ld is out of range for a byte (0-255)" v);
            Bytes.set b (Int64.to_int i) (Char.chr (Int64.to_int v));
            Emo_eval.Int64 v
        | [ Emo_eval.Int64 i; Emo_eval.Int64 _ ] ->
            failwith
              (Printf.sprintf "index %Ld is out of bounds for a length-%d Bytes"
                 i (Bytes.length b))
        | _ -> failwith "`set` expects (i Int64, v Int64)")
    | Emo_eval.Bytes b, (("get_u16_le" | "get_u32_le") as mname) -> (
        one_expected ();
        let width = if mname = "get_u16_le" then 2 else 4 in
        match args with
        | [ Emo_eval.Int64 i ]
          when i >= 0L
               && Int64.add i (Int64.of_int width)
                  <= Int64.of_int (Bytes.length b) ->
            let i = Int64.to_int i in
            let acc = ref 0 in
            for k = width - 1 downto 0 do
              acc := (!acc lsl 8) lor Char.code (Bytes.get b (i + k))
            done;
            Emo_eval.Int64 (Int64.of_int !acc)
        | [ Emo_eval.Int64 i ] ->
            failwith
              (Printf.sprintf
                 "index %Ld is out of bounds for a %s read on a length-%d Bytes"
                 i mname (Bytes.length b))
        | [ v ] -> failwith (type_error v "Int64")
        | _ -> failwith "`get_u16_le`/`get_u32_le` expects 1 argument")
    | Emo_eval.Bytes b, (("set_u16_le" | "set_u32_le") as mname) -> (
        if argc <> 2 then
          failwith "`set_u16_le`/`set_u32_le` expects 2 arguments";
        let width = if mname = "set_u16_le" then 2 else 4 in
        let max = if width = 2 then 0xFFFF else 0xFFFFFFFF in
        match args with
        | [ Emo_eval.Int64 i; Emo_eval.Int64 v ]
          when i >= 0L
               && Int64.add i (Int64.of_int width)
                  <= Int64.of_int (Bytes.length b) ->
            let i = Int64.to_int i in
            let v = Int64.to_int v land max in
            for k = 0 to width - 1 do
              Bytes.set b (i + k) (Char.chr ((v lsr (8 * k)) land 0xFF))
            done;
            Emo_eval.Int64 (Int64.of_int v)
        | [ Emo_eval.Int64 i; Emo_eval.Int64 _ ] ->
            failwith
              (Printf.sprintf
                 "index %Ld is out of bounds for a %s write on a length-%d \
                  Bytes"
                 i mname (Bytes.length b))
        | _ -> failwith "`set_u16_le`/`set_u32_le` expects (i Int64, v Int64)")
    | Emo_eval.Bytes b, "get_u64_le" -> (
        one_expected ();
        match args with
        | [ Emo_eval.Int64 i ]
          when i >= 0L && Int64.add i 8L <= Int64.of_int (Bytes.length b) ->
            let i = Int64.to_int i in
            let acc = ref 0L in
            for k = 7 downto 0 do
              acc :=
                Int64.logor (Int64.shift_left !acc 8)
                  (Int64.of_int (Char.code (Bytes.get b (i + k))))
            done;
            Emo_eval.Int64 !acc
        | [ Emo_eval.Int64 i ] ->
            failwith
              (Printf.sprintf
                 "index %Ld is out of bounds for a get_u64_le read on a \
                  length-%d Bytes"
                 i (Bytes.length b))
        | [ v ] -> failwith (type_error v "Int64")
        | _ -> failwith "`get_u64_le` expects 1 argument")
    | Emo_eval.Bytes b, "set_u64_le" -> (
        if argc <> 2 then failwith "`set_u64_le` expects 2 arguments";
        match args with
        | [ Emo_eval.Int64 i; Emo_eval.Int64 v ]
          when i >= 0L && Int64.add i 8L <= Int64.of_int (Bytes.length b) ->
            let i = Int64.to_int i in
            for k = 0 to 7 do
              Bytes.set b (i + k)
                (Char.chr
                   (Int64.to_int
                      (Int64.logand (Int64.shift_right_logical v (8 * k)) 0xFFL)))
            done;
            Emo_eval.Int64 v
        | [ Emo_eval.Int64 i; Emo_eval.Int64 _ ] ->
            failwith
              (Printf.sprintf
                 "index %Ld is out of bounds for a set_u64_le write on a \
                  length-%d Bytes"
                 i (Bytes.length b))
        | [ _; v ] -> failwith (type_error v "Int64")
        | _ -> failwith "`set_u64_le` expects (i Int64, v Int64)")
    | Emo_eval.String s, "to_bytes" ->
        none_expected ();
        Emo_eval.Bytes (Bytes.of_string s)
    | Emo_eval.TypeValue "Byte", "from_int64" -> (
        one_expected ();
        match List.hd args with
        | Emo_eval.Int64 n when n >= 0L && n <= 255L ->
            Emo_eval.Byte (Int64.to_int n)
        | Emo_eval.Int64 n ->
            failwith
              (Printf.sprintf
                 "`Byte.from_int64` needs a value in 0-255, got %Ld" n)
        | v -> failwith (type_error v "Int64"))
    | Emo_eval.TypeValue "Float64", "from_bits" -> (
        one_expected ();
        match List.hd args with
        | Emo_eval.Int64 b -> Emo_eval.Float (Int64.float_of_bits b)
        | v -> failwith (type_error v "Int64"))
    | Emo_eval.Int64 x, "to_byte" ->
        none_expected ();
        Emo_eval.Byte (Int64.to_int (Int64.logand x 255L))
    | Emo_eval.Byte n, "to_int64" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_int n)
    | Emo_eval.Char c, "to_int64" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_int c)
    | Emo_eval.Float f, "to_bits" ->
        none_expected ();
        Emo_eval.Int64 (Int64.bits_of_float f)
    | Emo_eval.Float f, "sqrt" ->
        none_expected ();
        Emo_eval.Float (Float.sqrt f)
    | Emo_eval.Float f, "floor" ->
        none_expected ();
        Emo_eval.Float (Float.floor f)
    | Emo_eval.Float f, "ceil" ->
        none_expected ();
        Emo_eval.Float (Float.ceil f)
    | Emo_eval.Float f, "trunc" ->
        none_expected ();
        Emo_eval.Float (Float.trunc f)
    | Emo_eval.Float f, "to_int64" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_float f)
    | Emo_eval.Int64 n, "to_float64" ->
        none_expected ();
        Emo_eval.Float (Int64.to_float n)
    | _, "to_string" -> (
        none_expected ();
        (* A compiled object's own to_string answers first — the catch-all
           below renders the debug form, and the method may be that very
           name. *)
        match self with
        | Emo_eval.Obj o -> (
            match Hashtbl.find_opt o.Emo_eval.omethods "to_string" with
            | Some (_arity, f) -> f [ self ]
            | None -> Emo_eval.String (Emo_eval.to_string self))
        | _ -> Emo_eval.String (Emo_eval.to_string self))
    | _, "is" ->
        one_expected ();
        let target = List.hd args in
        Emo_eval.Bool (Emo_eval.runtime_is self target)
    | Emo_eval.Array xs, "length" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_int (Array.length xs))
    | Emo_eval.Tuple xs, "length" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_int (List.length xs))
    | Emo_eval.String s, "length" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_int (String.length s))
    | Emo_eval.String s, "chars" ->
        none_expected ();
        Emo_eval.string_chars s
    | Emo_eval.String s, "substring" -> (
        match args with
        | [ Emo_eval.Int64 start; Emo_eval.Int64 len ]
          when start >= 0L && len >= 0L
               && Int64.add start len <= Int64.of_int (String.length s) ->
            Emo_eval.String
              (String.sub s (Int64.to_int start) (Int64.to_int len))
        | _ ->
            failwith "`substring` expects (start Int64, length Int64) in bounds"
        )
    | Emo_eval.String s, "split" -> (
        one_expected ();
        match List.hd args with
        | Emo_eval.String sep when sep <> "" ->
            let rec split_at from acc =
              match
                let rec find j =
                  if j + String.length sep > String.length s then None
                  else if String.sub s j (String.length sep) = sep then Some j
                  else find (j + 1)
                in
                find from
              with
              | Some j ->
                  split_at
                    (j + String.length sep)
                    (Emo_eval.String (String.sub s from (j - from)) :: acc)
              | None ->
                  List.rev
                    (Emo_eval.String
                       (String.sub s from (String.length s - from))
                    :: acc)
            in
            Emo_eval.Array (Array.of_list (split_at 0 []))
        | _ -> failwith "`split` expects a non-empty String separator")
    | Emo_eval.String s, "trim" ->
        none_expected ();
        Emo_eval.String (String.trim s)
    | Emo_eval.String s, "lower" ->
        none_expected ();
        Emo_eval.String (String.lowercase_ascii s)
    | Emo_eval.String s, "upper" ->
        none_expected ();
        Emo_eval.String (String.uppercase_ascii s)
    | Emo_eval.String s, "index_of" -> (
        one_expected ();
        match List.hd args with
        | Emo_eval.String needle ->
            let rec find i =
              if i + String.length needle > String.length s then None
              else if String.sub s i (String.length needle) = needle then Some i
              else find (i + 1)
            in
            Emo_eval.Int64
              (Int64.of_int (match find 0 with Some i -> i | None -> -1))
        | _ -> failwith "`index_of` expects a String")
    | Emo_eval.String s, "starts_with" -> (
        one_expected ();
        match List.hd args with
        | Emo_eval.String prefix -> Emo_eval.Bool (String.starts_with ~prefix s)
        | _ -> failwith "`starts_with` expects a String")
    | Emo_eval.String s, "replace" -> (
        match args with
        | [ Emo_eval.String needle; Emo_eval.String replacement ]
          when needle <> "" ->
            let seplen = String.length needle in
            let last = String.length s - seplen in
            let rec find j =
              if j > last then None
              else if String.sub s j seplen = needle then Some j
              else find (j + 1)
            in
            let rec go i acc =
              match find i with
              | Some j -> go (j + seplen) (String.sub s i (j - i) :: acc)
              | None ->
                  List.rev (String.sub s i (String.length s - i) :: acc)
            in
            Emo_eval.String (String.concat replacement (go 0 []))
        | [ Emo_eval.String _; Emo_eval.String _ ] ->
            failwith "the needle must not be empty"
        | _ -> failwith "`replace` expects (needle String, replacement String)")
    | Emo_eval.String s, "to_int64" -> (
        none_expected ();
        let body =
          if String.length s > 0 && s.[0] = '-' then
            String.sub s 1 (String.length s - 1)
          else s
        in
        if
          body = "" || not (String.for_all (fun c -> c >= '0' && c <= '9') body)
        then failwith (Printf.sprintf "cannot parse `%s` as an Int64" s)
        else
          match Int64.of_string_opt s with
          | Some n -> Emo_eval.Int64 n
          | None -> failwith (Printf.sprintf "cannot parse `%s` as an Int64" s))
    | Emo_eval.Array xs, "append" ->
        one_expected ();
        Emo_eval.Array (Array.append xs [| List.hd args |])
    | Emo_eval.Array xs, "sort" ->
        none_expected ();
        Emo_eval.Array (emo_array_sort xs)
    | Emo_eval.Map m, "get" -> (
        one_expected ();
        match List.hd args with
        | k when map_key_ok k -> (
            match Hashtbl.find_opt m.entries k with
            | Some v -> v
            | None ->
                failwith
                  (Printf.sprintf "no key %s in this Map"
                     (Emo_eval.debug_value k)))
        | _ -> failwith map_key_rule)
    | Emo_eval.Map m, "set" ->
        if argc <> 2 then failwith "`set` expects (key, value)";
        map_insert m (List.nth args 0) (List.nth args 1);
        Emo_eval.Map m
    | Emo_eval.Map m, "has" -> (
        one_expected ();
        match List.hd args with
        | k when map_key_ok k -> Emo_eval.Bool (Hashtbl.mem m.entries k)
        | _ -> Emo_eval.Bool false)
    | Emo_eval.Map m, "remove" -> (
        one_expected ();
        match List.hd args with
        | k when map_key_ok k && Hashtbl.mem m.entries k ->
            Hashtbl.remove m.entries k;
            m.order <-
              List.filter (fun kk -> not (Emo_eval.equal_value kk k)) m.order;
            Emo_eval.Map m
        | _ -> Emo_eval.Map m)
    | Emo_eval.Map m, "length" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_int (Hashtbl.length m.entries))
    | Emo_eval.Map m, "keys" ->
        none_expected ();
        Emo_eval.Array (Array.of_list (List.rev m.order))
    | Emo_eval.Map m, "values" ->
        none_expected ();
        Emo_eval.Array
          (Array.of_list
             (List.map (fun k -> Hashtbl.find m.entries k) (List.rev m.order)))
    | Emo_eval.Box r, "read" ->
        none_expected ();
        !r
    | Emo_eval.Box r, "replace" ->
        one_expected ();
        let v = List.hd args in
        r := v;
        v
    | Emo_eval.Atomic cell, "load" ->
        none_expected ();
        Atomic.get cell
    | Emo_eval.Atomic cell, "store" ->
        one_expected ();
        Atomic.set cell (List.hd args);
        Emo_eval.Void
    | Emo_eval.Atomic cell, "exchange" ->
        one_expected ();
        Atomic.exchange cell (List.hd args)
    | Emo_eval.Atomic cell, "compare_exchange" ->
        (* A mismatch is a value, not an error: the pair carries whether
           the swap happened and the value the cell held before the call.
           The structural contract is a get-equal-set here — the single
           cooperative domain makes the two steps exact. *)
        if argc <> 2 then
          failwith
            (Printf.sprintf "`compare_exchange` expects 2 arguments, got %d"
               argc);
        let expected = List.nth args 0 and fresh = List.nth args 1 in
        let old = Atomic.get cell in
        let swapped = Emo_eval.equal_value old expected in
        if swapped then Atomic.set cell fresh;
        Emo_eval.Tuple [ Emo_eval.Bool swapped; old ]
    | ( Emo_eval.Atomic cell,
        (("fetch_add" | "fetch_sub" | "fetch_and" | "fetch_or" | "fetch_xor") as
         mname) ) ->
        (* The compare-and-set loop the design note names: read, compute
           on the boxed payload, retry the swap. The arithmetic pair is
           Int64's, the bitwise family is Int64's and Bool's — the
           checker refuses the rest by name, and the loop refuses what a
           gradual call could still reach. *)
        one_expected ();
        let v = List.hd args in
        let rec loop () =
          let old = Atomic.get cell in
          let next =
            match (mname, old, v) with
            | ( ( "fetch_add" | "fetch_sub" | "fetch_and" | "fetch_or"
                | "fetch_xor" ),
                Emo_eval.Int64 a,
                Emo_eval.Int64 b ) ->
                Emo_eval.Int64
                  (match mname with
                  | "fetch_add" -> Int64.add a b
                  | "fetch_sub" -> Int64.sub a b
                  | "fetch_and" -> Int64.logand a b
                  | "fetch_or" -> Int64.logor a b
                  | _ -> Int64.logxor a b)
            | ( ("fetch_and" | "fetch_or" | "fetch_xor"),
                Emo_eval.Bool a,
                Emo_eval.Bool b ) ->
                Emo_eval.Bool
                  (match mname with
                  | "fetch_and" -> a && b
                  | "fetch_or" -> a || b
                  | _ -> a <> b)
            | _, cellv, v -> (
                match cellv with
                | Emo_eval.Bool _ ->
                    Emo_eval.error "E3001"
                      (Printf.sprintf "`%s` expects a Bool, got %s" mname
                         (Emo_eval.type_name v))
                | Emo_eval.Int64 _ ->
                    Emo_eval.error "E3001"
                      (Printf.sprintf "`%s` expects an Int64, got %s" mname
                         (Emo_eval.type_name v))
                | other ->
                    Emo_eval.error "E3001"
                      (Printf.sprintf
                         "`%s` expects an Int64 or Bool cell, got %s" mname
                         (Emo_eval.type_name other)))
          in
          if Atomic.compare_and_set cell old next then old else loop ()
        in
        loop ()
    | Emo_eval.List l, "push_front" ->
        one_expected ();
        Emo_eval.list_push_front l (List.hd args);
        Emo_eval.List l
    | Emo_eval.List l, "push_back" ->
        one_expected ();
        Emo_eval.list_push_back l (List.hd args);
        Emo_eval.List l
    | Emo_eval.List l, "pop_front" ->
        none_expected ();
        Emo_eval.list_pop_front l
    | Emo_eval.List l, "pop_back" ->
        none_expected ();
        Emo_eval.list_pop_back l
    | Emo_eval.List l, "to_array" ->
        none_expected ();
        Emo_eval.Array (Array.of_list (Emo_eval.list_values l))
    | Emo_eval.List l, "length" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_int l.Emo_eval.lsize)
    | Emo_eval.Builder b, "push" ->
        one_expected ();
        Emo_eval.builder_push b (List.hd args);
        Emo_eval.Builder b
    | Emo_eval.Builder b, "get" ->
        one_expected ();
        Emo_eval.builder_get b (List.hd args)
    | Emo_eval.Builder b, "to_array" ->
        none_expected ();
        Emo_eval.builder_to_array b
    | Emo_eval.Builder b, "length" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_int b.Emo_eval.bsize)
    | Emo_eval.TcpConn c, "read_line" ->
        none_expected ();
        Emo_eval.read_line_sync c
    | Emo_eval.TcpConn c, "read_exactly" -> (
        one_expected ();
        match List.hd args with
        | Emo_eval.Int64 n -> Emo_eval.read_exactly_sync c (Int64.to_int n)
        | _ -> failwith "`read_exactly` expects an Int64")
    | Emo_eval.TcpConn c, "read_all" ->
        none_expected ();
        Emo_eval.read_all_sync c
    | Emo_eval.TcpConn c, "write" -> (
        one_expected ();
        match List.hd args with
        | Emo_eval.String data -> Emo_eval.write_sync c data
        | _ -> failwith "`write` expects a String")
    | Emo_eval.TcpConn c, "close" ->
        none_expected ();
        Emo_eval.close_sync c
    | Emo_eval.TcpConn c, "set_timeout" -> (
        one_expected ();
        match List.hd args with
        | Emo_eval.Float f ->
            c.Emo_eval.ctimeout <- f;
            self
        | _ -> failwith "`set_timeout` expects a Float64")
    | Emo_eval.TcpListener l, "accept" ->
        none_expected ();
        Emo_eval.accept_sync l
    | Emo_eval.TcpListener l, "port" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_int l.Emo_eval.lport)
    | Emo_eval.TcpListener l, "close" ->
        none_expected ();
        Emo_eval.close_listener_sync l
    | Emo_eval.UdpSocket u, "send_to" -> (
        match args with
        | [ Emo_eval.String host; Emo_eval.Int64 port; Emo_eval.String data ] ->
            Emo_eval.udp_send_sync u host (Int64.to_int port) data
        | _ -> failwith "`send_to` expects (host, port, data)")
    | Emo_eval.UdpSocket u, "recv_from" ->
        none_expected ();
        Emo_eval.udp_recv_sync u
    | Emo_eval.UdpSocket u, "port" ->
        none_expected ();
        Emo_eval.Int64 (Int64.of_int u.Emo_eval.uport)
    | Emo_eval.UdpSocket u, "close" ->
        none_expected ();
        Emo_eval.udp_close_sync u
    | _ -> (
        (* Compiled objects dispatch through their table; everything else
           is NoMethodError. *)
        match self with
        | Emo_eval.Obj o -> (
            match Hashtbl.find_opt o.Emo_eval.omethods name with
            (* Compiled class methods take [self] first; the table's arity
               counts the declared parameters only. *)
            | Some (_arity, f) -> f (self :: args)
            | None ->
                failwith
                  (Printf.sprintf "NoMethodError: `%s` has no method `%s`"
                     o.ocname name))
        | _ ->
            failwith
              (Printf.sprintf "NoMethodError: `%s` has no method `%s`"
                 (Emo_eval.type_name self) name))

  (* First-class functions (compiled blocks and defs passed around). *)
  let apply_value f args =
    match f with
    | Emo_eval.CompiledFn c -> c.Emo_eval.fapply args
    | _ -> failwith "calling a non-function"

  (* ---- Process operations ---- *)

  let self_pid () =
    Emo_eval.Int64 (Int64.of_int (Effect.perform Emo_eval.Self_pid))

  (* Spawns a process whose arguments were evaluated eagerly in the
     spawning process — `do f(x)` reads x where the spawn appears, like
     the interpreter. *)
  let spawn_args (vals : Emo_eval.value list) (f : Emo_eval.value list -> unit)
      : Emo_eval.value =
    let thunk () = ignore (f vals) in
    Emo_eval.Pid (Effect.perform (Emo_eval.Spawn thunk))

  let spawn (thunk : unit -> unit) : Emo_eval.value =
    Emo_eval.Pid (Effect.perform (Emo_eval.Spawn thunk))

  let send (pid_value : Emo_eval.value) (message : Emo_eval.value) : unit =
    Effect.perform (Emo_eval.Send (unbox_pid pid_value, message))

  let receive
      (matchers : (Emo_eval.value -> (int * Emo_eval.value list) option) list) :
      int * Emo_eval.value list =
    (* Each branch matcher already tags its own index; the first branch
       that accepts the message decides. *)
    let matcher v =
      let rec try_branch = function
        | [] -> None
        | m :: rest -> (
            match m v with
            | Some picked -> Some picked
            | None -> try_branch rest)
      in
      try_branch matchers
    in
    Effect.perform (Emo_eval.Compiled_receive matcher)

  (* The items a receive branch's pattern binds against: tuple elements,
     array elements, or the value itself. *)
  let payload_items (v : Emo_eval.value) : Emo_eval.value list =
    match v with
    | Emo_eval.Tuple xs -> xs
    | Emo_eval.Array xs -> Array.to_list xs
    | other -> [ other ]

  (* Binds a receive payload's items: [f] receives the items as a list
     the emitter destructures with an exhaustive pattern. *)
  let bind_items (v : Emo_eval.value) (f : Emo_eval.value list -> 'a) : 'a =
    f (payload_items v)

  let raise_ v = raise (Emo_eval.Emo_raise v)
  let halt () = raise Emo_eval.Halt_signal

  (* ---- The scheduler ----

     The deterministic driver the compiled program runs on: one shallow
     handler per process step, an explicit run queue, and a seeded pick —
     the same seed replays the same interleaving. Only non-suspending
     effects continue a process inline, so a slice parked in `receive` or
     in a socket call returns to the loop and the stack stays flat across
     millions of message cycles.

     Networking rides the same loop: a socket operation that cannot
     finish immediately parks its continuation on the fd (read or write
     interest) and, where a deadline applies, on a timer. When the run
     queue empties, the loop polls readiness and fires due timers, so
     concurrent server and client processes interleave through real IO.
     When the root process has ended, the program ends with it —
     remaining processes are cancelled. *)

  (* A scheduled process is either a fresh body or a continuation parked
     in receive or in a socket operation. Interest in one fd's
     readability or writability re-queues the parked operation. The live
     socket behind a connection handle is its fd plus the bytes received
     but not yet consumed by a read operation. *)
  type runnable =
    | Fresh of Emo_eval.process * (unit -> unit)
    | (* a sender parked by its own send: resume past the send, no payload *)
      Continue of Emo_eval.process * (unit, unit) Effect.Shallow.continuation
    | CResumed of
        Emo_eval.process
        * int
        * Emo_eval.value list
        * (int * Emo_eval.value list, unit) Effect.Shallow.continuation
    | (* a parked socket operation: the step attempts progress and either
         rejoins the process or re-parks it *)
      Io of Emo_eval.process * (state -> Emo_eval.exit_info option)

  and io_interest = { iokind : [ `R | `W ]; iowake : unit -> unit }

  and live = {
    lfd : Unix.file_descr;
    ltls : Ssl.socket option; (* a TLS connection rides the same fd *)
    rbuf : Buffer.t;
  }

  and state = {
    runq : runnable Queue.t;
    cwaiters :
      ( int,
        Emo_eval.process
        * (Emo_eval.value -> (int * Emo_eval.value list) option)
        * (int * Emo_eval.value list, unit) Effect.Shallow.continuation )
      Hashtbl.t;
    io : (Unix.file_descr, io_interest list) Hashtbl.t;
    mutable timers : (float * (unit -> unit)) list; (* deadline, wake *)
    live : (int, live) Hashtbl.t; (* conn id → live socket *)
    listeners : (int, Unix.file_descr * Ssl.context option) Hashtbl.t;
        (* listener id → fd, and its TLS context when serving TLS *)
    udps : (int, Unix.file_descr) Hashtbl.t; (* udp id → socket *)
    mutable current : int; (* the pid performing effects right now *)
    rng : Random.State.t;
    root : Emo_eval.process;
  }

  (* The seeded pick: choose a random index among the runnable processes.
     Same seed, same choice, same interleaving. *)
  let pick_and_take state =
    let n = Queue.length state.runq in
    let i = Random.State.int state.rng n in
    let taken = ref None in
    let keep = Queue.create () in
    for j = 0 to n - 1 do
      let item = Queue.take state.runq in
      if j = i then taken := Some item else Queue.add item keep
    done;
    Queue.transfer keep state.runq;
    match !taken with Some item -> item | None -> assert false

  (* Wakes a parked receiver: rescanning its mailbox with its matcher,
     the first matching message is dequeued and the continuation rejoins
     the run queue. Nothing matching leaves the waiter parked. *)
  let wake state pid =
    match Hashtbl.find_opt state.cwaiters pid with
    | None -> ()
    | Some (proc, matcher, k) -> (
        match Emo_eval.take_compiled proc matcher with
        | None -> ()
        | Some (i, bindings) ->
            Hashtbl.remove state.cwaiters pid;
            Queue.add (CResumed (proc, i, bindings, k)) state.runq)

  (* ---- IO plumbing ---- *)

  let add_io state fd kind wake =
    let l =
      match Hashtbl.find_opt state.io fd with Some l -> l | None -> []
    in
    Hashtbl.replace state.io fd ({ iokind = kind; iowake = wake } :: l)

  let drop_io state fd kind =
    match Hashtbl.find_opt state.io fd with
    | None -> ()
    | Some l ->
        let rest = List.filter (fun w -> w.iokind <> kind) l in
        if rest = [] then Hashtbl.remove state.io fd
        else Hashtbl.replace state.io fd rest

  let add_timer state seconds wake =
    state.timers <- (Unix.gettimeofday () +. seconds, wake) :: state.timers

  (* Wraps a socket fd as a connection. The caller must have put [fd] in
     nonblocking mode: Linux does not inherit O_NONBLOCK across accept, so
     a blocking accepted socket would stall the whole scheduler. *)
  let make_conn state fd desc =
    let c =
      {
        Emo_eval.cid = Emo_eval.fresh_resource_id ();
        cdesc = desc;
        ctimeout = 0.0;
        cclosed = false;
      }
    in
    Hashtbl.replace state.live c.Emo_eval.cid
      { lfd = fd; ltls = None; rbuf = Buffer.create 0 };
    c

  (* A TLS connection: the same handle, with the SSL socket riding its fd.
     OpenSSL runs on the nonblocking fd; want_read / want_write park the
     continuation exactly like the plain paths. *)
  let make_tls_conn state fd ssl desc =
    let c =
      {
        Emo_eval.cid = Emo_eval.fresh_resource_id ();
        cdesc = desc;
        ctimeout = 0.0;
        cclosed = false;
      }
    in
    Hashtbl.replace state.live c.Emo_eval.cid
      { lfd = fd; ltls = Some ssl; rbuf = Buffer.create 0 };
    c

  let describe_sockaddr = function
    | Unix.ADDR_UNIX path -> Printf.sprintf "unix socket %s" path
    | Unix.ADDR_INET (addr, port) ->
        Printf.sprintf "%s:%d" (Unix.string_of_inet_addr addr) port

  (* A connect candidate: the socket family and address, as resolved. *)
  type candidate = { cfam : Unix.socket_domain; caddr : Unix.sockaddr }

  (* RFC 8305's ordering: alternate address families, preserving each
     family's own order, so the first attempt of each goes out early. The
     first candidate's family leads. *)
  let interleave_candidates addrs =
    let is4 a = a.cfam = Unix.PF_INET in
    let is6 a = a.cfam = Unix.PF_INET6 in
    let v6 = List.filter is6 addrs in
    let v4 = List.filter is4 addrs in
    let rest = List.filter (fun a -> (not (is4 a)) && not (is6 a)) addrs in
    let rec go first second acc =
      match (first, second) with
      | [], [] -> List.rev acc
      | a :: tail, _ -> go tail second (a :: acc)
      | [], b :: tail -> go [] tail (b :: acc)
    in
    let v6_first = match addrs with a :: _ -> not (is4 a) | [] -> false in
    (if v6_first then go v6 v4 [] else go v4 v6 []) @ rest

  (* Maps a Unix error onto the precise failure reason for [what]. *)
  let io_reason what desc (err : Unix.error) =
    Printf.sprintf "cannot %s on %s: %s" what desc (Unix.error_message err)

  (* OCaml's Sys_error message prefixes the path ("p: No such file or
     directory"); the reason states the failure once, after the path
     the call already names — the text the c runtime prints for the
     same miss. *)
  let file_reason verb path message =
    let prefix = path ^ ": " in
    let n = String.length prefix in
    let why =
      if n <= String.length message && String.sub message 0 n = prefix then
        String.sub message n (String.length message - n)
      else message
    in
    Printf.sprintf "file: cannot %s %s: %s" verb path why

  (* Consumes [n] bytes from the front of the live buffer. *)
  let buffer_take live n =
    let s = Buffer.contents live.rbuf in
    Buffer.reset live.rbuf;
    Buffer.add_string live.rbuf (String.sub s n (String.length s - n));
    String.sub s 0 n

  (* The next newline-terminated line in the buffer, without its
     terminator; the bytes are consumed. *)
  let line_in_buffer live =
    let s = Buffer.contents live.rbuf in
    match String.index_opt s '\n' with
    | None -> None
    | Some i ->
        let line = String.sub s 0 i in
        let n = String.length line in
        let line =
          if n > 0 && line.[n - 1] = '\r' then String.sub line 0 (n - 1)
          else line
        in
        ignore (buffer_take live (i + 1));
        Some line

  (* Resolves a host to candidate address strings — DNS resolves inline
     in the handler. *)
  let resolve_addrs host : string list =
    match Unix.getaddrinfo host "0" [ Unix.AI_SOCKTYPE Unix.SOCK_STREAM ] with
    | entries ->
        List.filter_map
          (fun e ->
            match e.Unix.ai_addr with
            | Unix.ADDR_INET (addr, _) -> Some (Unix.string_of_inet_addr addr)
            | Unix.ADDR_UNIX _ -> None)
          entries
    | exception Unix.Unix_error _ -> []

  (* Binds and listens; port 0 resolves to the assigned port in the
     returned description. Every candidate address is tried; failure is
     the reason string. *)
  let listen_on host port : (Unix.file_descr * int, string) result =
    let bind_addr ai =
      let fd = Unix.socket ai.Unix.ai_family Unix.SOCK_STREAM 0 in
      Unix.setsockopt fd Unix.SO_REUSEADDR true;
      match Unix.bind fd ai.Unix.ai_addr with
      | () ->
          Unix.listen fd 128;
          let bound =
            match (Unix.getsockname fd : Unix.sockaddr) with
            | Unix.ADDR_INET (_, p) -> p
            | Unix.ADDR_UNIX _ -> port
          in
          Ok (fd, bound)
      | exception e ->
          Unix.close fd;
          raise e
    in
    match
      Unix.getaddrinfo host (string_of_int port)
        [ Unix.AI_SOCKTYPE Unix.SOCK_STREAM ]
    with
    | [] -> Error (Printf.sprintf "cannot resolve host `%s`" host)
    | entries ->
        let rec try_all = function
          | [] -> Error (Printf.sprintf "cannot listen on %s:%d" host port)
          | ai :: rest -> (
              try bind_addr ai
              with Unix.Unix_error (err, _, _) ->
                if rest = [] then
                  Error
                    (Printf.sprintf "cannot listen on %s:%d: %s" host port
                       (Unix.error_message err))
                else try_all rest)
        in
        try_all entries

  (* One read against the live socket — plain or TLS. TLS runs OpenSSL on
     the nonblocking fd and reports the readiness it wants; plain sockets
     report EAGAIN the same way. [RFailed] means the error queue holds the
     detail. *)
  type read_result =
    | RData of int
    | RWant of [ `R | `W ]
    | REof
    | RFailed of string (* the reason, ready for the diagnostic *)

  let exit_name = function
    | Emo_eval.Exit_normal -> "normal"
    | Emo_eval.Exit_raised _ -> "raised"
    | Emo_eval.Exit_failed _ -> "failed"

  (* A peer that closes without close_notify is end of stream for a read;
     OpenSSL spells it SSL_R_UNEXPECTED_EOF_WHILE_READING. A
     close-delimited HTTP body depends on that close reading as EOF, not
     as a transport failure. *)
  let tls_read_eof detail =
    let detail = String.lowercase_ascii detail in
    let needle = "unexpected eof" in
    let n = String.length needle in
    let rec scan i =
      i + n <= String.length detail
      && (String.equal (String.sub detail i n) needle || scan (i + 1))
    in
    scan 0

  (* A TLS write to a peer that has already closed raises SIGPIPE, which
     would end the whole process; the runtime's green threads share one.
     Park SIGPIPE under SIG_IGN for the library call and restore the
     program's own disposition after, so the call answers its error
     instead of killing the process. *)
  let with_sigpipe_ignored f =
    let old = Sys.signal Sys.sigpipe Sys.Signal_ignore in
    Fun.protect
      ~finally:(fun () -> ignore (Sys.signal Sys.sigpipe old))
      f

  let rec handler state (proc : Emo_eval.process) () :
      (unit, Emo_eval.exit_info option) Effect.Shallow.handler =
    {
      Effect.Shallow.retc = (fun () -> Some Emo_eval.Exit_normal);
      exnc =
        (fun exn ->
          match exn with
          | Emo_eval.Halt_signal -> Some Emo_eval.Exit_normal
          | Emo_eval.Emo_raise v ->
              if proc == state.root then raise (Emo_eval.Emo_raise v)
              else Some (Emo_eval.Exit_raised v)
          | Emo_eval.Error (code, message) ->
              if proc == state.root then raise (Emo_eval.Error (code, message))
              else Some (Emo_eval.Exit_failed message)
          (* The runtime helpers' refusals ride `failwith`: a spawned
             process's ends only that process — the interpreter's own
             rule, the same scope `Emo_eval.Error` already answers —
             and the root's is the program's outcome. *)
          | Failure message ->
              if proc == state.root then raise exn
              else Some (Emo_eval.Exit_failed message)
          | e -> raise e);
      effc =
        (fun (type a) (eff : a Effect.t) ->
          match eff with
          | Emo_eval.Spawn thunk ->
              Some
                (fun (k : (a, _) Effect.Shallow.continuation) ->
                  let child = Emo_eval.spawn_record () in
                  Queue.add (Fresh (child, thunk)) state.runq;
                  Effect.Shallow.continue_with k child.Emo_eval.pid
                    (handler state proc ()))
          | Emo_eval.Send (pid, v) ->
              Some
                (fun (k : (a, _) Effect.Shallow.continuation) ->
                  let target = Emo_eval.find_process pid in
                  Emo_eval.deliver target v;
                  wake state pid;
                  (* Sending yields the sender's slice: the continuation
                     re-joins the run queue instead of nesting one frame
                     per message, so a process firing a million sends
                     never grows the stack. *)
                  Queue.add (Continue (proc, k)) state.runq;
                  None)
          | Emo_eval.Self_pid ->
              Some
                (fun (k : (a, _) Effect.Shallow.continuation) ->
                  Effect.Shallow.continue_with k state.current
                    (handler state proc ()))
          | Emo_eval.Net_resolve host ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  match resolve_addrs host with
                  | [] ->
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_error
                           (Printf.sprintf "cannot resolve host `%s`" host))
                        (handler state proc ())
                  | addresses ->
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_ok
                           (Emo_eval.Array
                              (Array.of_list
                                 (List.map
                                    (fun a -> Emo_eval.String a)
                                    addresses))))
                        (handler state proc ()))
          | Emo_eval.Net_connect (host, port, timeout) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  match resolve_addrs host with
                  | [] ->
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_error
                           (Printf.sprintf "cannot resolve host `%s`" host))
                        (handler state proc ())
                  | addrs ->
                      connect_entry state proc k ~host ~port ~timeout addrs)
          | Emo_eval.Net_listen (host, port) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  match listen_on host port with
                  | Error reason ->
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_error reason)
                        (handler state proc ())
                  | Ok (fd, bound) ->
                      Unix.set_nonblock fd;
                      let l =
                        {
                          Emo_eval.lid = Emo_eval.fresh_resource_id ();
                          ldesc = Printf.sprintf "%s:%d" host bound;
                          lport = bound;
                          lunix = false;
                          ltimeout = 0.0;
                          lclosed = false;
                        }
                      in
                      Hashtbl.replace state.listeners l.Emo_eval.lid (fd, None);
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_ok (Emo_eval.TcpListener l))
                        (handler state proc ()))
          | Emo_eval.Net_tls_listen (host, port, cert_path, key_path, options)
            ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  match
                    tls_listener ~host ~port ~cert_path ~key_path options
                  with
                  | Error reason ->
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_error reason)
                        (handler state proc ())
                  | Ok (fd, bound, ctx) ->
                      Unix.set_nonblock fd;
                      let l =
                        {
                          Emo_eval.lid = Emo_eval.fresh_resource_id ();
                          ldesc = Printf.sprintf "%s:%d" host bound;
                          lport = bound;
                          lunix = false;
                          ltimeout = 0.0;
                          lclosed = false;
                        }
                      in
                      Hashtbl.replace state.listeners l.Emo_eval.lid
                        (fd, Some ctx);
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_ok (Emo_eval.TcpListener l))
                        (handler state proc ()))
          | Emo_eval.Net_tls_connect (host, port, timeout, options) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  match resolve_addrs host with
                  | [] ->
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_error
                           (Printf.sprintf "cannot resolve host `%s`" host))
                        (handler state proc ())
                  | addrs ->
                      connect_tls_entry state proc k ~host ~port ~timeout
                        ~options addrs)
          | Emo_eval.Net_tls_wrap (c, options) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  conn_entry state proc k c (fun live ->
                      let finished = ref false in
                      let deadline = conn_deadline c in
                      let fail message =
                        finish_w finished state proc k
                          (Emo_eval.net_error message)
                      in
                      let name = options.Emo_eval.tls_server_name in
                      if Option.is_some live.ltls then
                        fail
                          (Printf.sprintf "the connection to %s is already TLS"
                             c.Emo_eval.cdesc)
                      else if
                        (not options.Emo_eval.tls_insecure)
                        && tls_name_is_ip_literal name
                      then
                        fail
                          (Printf.sprintf
                             "tls: cannot verify a certificate for the IP \
                              address `%s`; pass server_name with the \
                              certificate's DNS name"
                             name)
                      else if (not options.Emo_eval.tls_insecure) && name = ""
                      then
                        fail
                          "tls: verifying a certificate needs a DNS name; pass \
                           server_name"
                      else
                        match client_tls_ctx options with
                        | Error reason -> fail reason
                        | Ok ctx ->
                            let ssl = Ssl.embed_socket live.lfd ctx in
                            if not options.Emo_eval.tls_insecure then
                              Ssl.set_host ssl name;
                            if name <> "" && not (tls_name_is_ip_literal name)
                            then Ssl.set_client_SNI_hostname ssl name;
                            wrap_handshake state proc k finished c live ssl name
                              deadline))
          | Emo_eval.Net_accept l ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  let finished = ref false in
                  let deadline =
                    if l.Emo_eval.ltimeout > 0.0 then
                      Some (Unix.gettimeofday () +. l.Emo_eval.ltimeout)
                    else None
                  in
                  accept_loop state proc k finished l deadline)
          | Emo_eval.Net_read_line c ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  conn_entry state proc k c (fun live ->
                      let finished = ref false in
                      let deadline = conn_deadline c in
                      read_line_loop state proc k finished c live deadline))
          | Emo_eval.Net_read_exactly (c, n) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  conn_entry state proc k c (fun live ->
                      let finished = ref false in
                      let deadline = conn_deadline c in
                      read_exactly_loop state proc k finished c live deadline n))
          | Emo_eval.Net_read_all c ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  conn_entry state proc k c (fun live ->
                      let finished = ref false in
                      let deadline = conn_deadline c in
                      read_all_loop state proc k finished c live deadline))
          | Emo_eval.Net_write (c, data) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  conn_entry state proc k c (fun live ->
                      let finished = ref false in
                      let deadline = conn_deadline c in
                      write_loop state proc k finished c live deadline
                        (Bytes.of_string data) 0))
          | Emo_eval.File_read path ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  (* The data-driven file failures are values: the call
                     answers (R.ok, text) or (R.error, reason). *)
                  let ok v =
                    Effect.Shallow.continue_with k
                      (Tuple [ EnumMember ("R", "ok"); v ])
                      (handler state proc ())
                  in
                  let fail message =
                    Effect.Shallow.continue_with k
                      (Tuple [ EnumMember ("R", "error"); String message ])
                      (handler state proc ())
                  in
                  try
                    let ic = open_in_bin path in
                    let text = really_input_string ic (in_channel_length ic) in
                    close_in_noerr ic;
                    ok (String text)
                  with Sys_error message ->
                    fail (file_reason "read" path message))
          | Emo_eval.File_write (path, contents) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  (* Close before resuming: the resumption runs the rest
                     of the process, and a read-your-own-write race beats
                     descriptor hygiene. *)
                  let ok v =
                    Effect.Shallow.continue_with k
                      (Tuple [ EnumMember ("R", "ok"); v ])
                      (handler state proc ())
                  in
                  let fail message =
                    Effect.Shallow.continue_with k
                      (Tuple [ EnumMember ("R", "error"); String message ])
                      (handler state proc ())
                  in
                  try
                    let oc = open_out_bin path in
                    output_string oc contents;
                    let n = String.length contents in
                    close_out_noerr oc;
                    ok (Int64 (Int64.of_int n))
                  with Sys_error message ->
                    fail (file_reason "write" path message))
          | Emo_eval.Net_close_conn c ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  conn_entry state proc k c (fun live ->
                      (* Graceful: writes have already been delivered in
                         full; shut down our sending side, then close. *)
                      (try Unix.shutdown live.lfd Unix.SHUTDOWN_SEND
                       with Unix.Unix_error _ -> ());
                      (try Unix.close live.lfd with Unix.Unix_error _ -> ());
                      Hashtbl.remove state.live c.Emo_eval.cid;
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_ok (Emo_eval.TcpConn c))
                        (handler state proc ())))
          | Emo_eval.Net_connect_unix (path, timeout) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  connect_unix_entry state proc k ~path ~timeout)
          | Emo_eval.Net_listen_unix path ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  match bind_unix_listener path with
                  | Error reason ->
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_error reason)
                        (handler state proc ())
                  | Ok fd ->
                      Unix.set_nonblock fd;
                      let l =
                        {
                          Emo_eval.lid = Emo_eval.fresh_resource_id ();
                          ldesc = Printf.sprintf "unix socket %s" path;
                          lport = 0;
                          lunix = true;
                          ltimeout = 0.0;
                          lclosed = false;
                        }
                      in
                      Hashtbl.replace state.listeners l.Emo_eval.lid (fd, None);
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_ok (Emo_eval.TcpListener l))
                        (handler state proc ()))
          | Emo_eval.Net_sendmsg_fd (c, data, pass_fd) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  conn_entry state proc k c (fun live ->
                      let finished = ref false in
                      let deadline = conn_deadline c in
                      sendmsg_fd_loop state proc k finished c live deadline data
                        (Int64.to_int pass_fd)))
          | Emo_eval.Net_recvmsg_fd (c, cap) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  conn_entry state proc k c (fun live ->
                      let finished = ref false in
                      let deadline = conn_deadline c in
                      if cap <= 0L then
                        finish_w finished state proc k
                          (Emo_eval.net_error
                             "os: recvmsg capacity: Invalid argument")
                      else
                        recvmsg_fd_loop state proc k finished c live deadline
                          (Int64.to_int cap)))
          | Emo_eval.Net_udp_bind (host, port) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  match bind_udp_socket host port with
                  | Error reason ->
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_error reason)
                        (handler state proc ())
                  | Ok (fd, bound) ->
                      Unix.set_nonblock fd;
                      let u =
                        {
                          Emo_eval.uid = Emo_eval.fresh_resource_id ();
                          udesc = Printf.sprintf "%s:%d" host bound;
                          uport = bound;
                          utimeout = 0.0;
                          uclosed = false;
                        }
                      in
                      Hashtbl.replace state.udps u.Emo_eval.uid fd;
                      Effect.Shallow.continue_with k
                        (Emo_eval.net_ok (Emo_eval.UdpSocket u))
                        (handler state proc ()))
          | Emo_eval.Net_udp_send_to (u, addr, port, data) ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  udp_send_entry state proc k addr port data u)
          | Emo_eval.Net_udp_recv_from u ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  udp_recv_entry state proc k u)
          | Emo_eval.Net_udp_close u ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  if u.Emo_eval.uclosed then
                    Effect.Shallow.continue_with k
                      (Emo_eval.net_error
                         (Printf.sprintf
                            "the udp socket on %s is already closed"
                            u.Emo_eval.udesc))
                      (handler state proc ())
                  else (
                    u.Emo_eval.uclosed <- true;
                    (match Hashtbl.find_opt state.udps u.Emo_eval.uid with
                    | Some fd -> (
                        try Unix.close fd with Unix.Unix_error _ -> ())
                    | None -> ());
                    Hashtbl.remove state.udps u.Emo_eval.uid;
                    Effect.Shallow.continue_with k
                      (Emo_eval.net_ok (Emo_eval.UdpSocket u))
                      (handler state proc ())))
          | Emo_eval.Compiled_receive matcher ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  match Emo_eval.take_compiled proc matcher with
                  | Some (i, bindings) ->
                      Effect.Shallow.continue_with k (i, bindings)
                        (handler state proc ())
                  | None ->
                      Hashtbl.replace state.cwaiters proc.Emo_eval.pid
                        (proc, matcher, k);
                      None)
          | Emo_eval.Sleep ms ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  (* The timer list is the IO deadlines' own: the pump
                     fires due timers when the run queue empties, and the
                     wake re-queues the parked continuation. A message
                     queues in the process's mailbox and waits for the
                     wake — sleep is woken early by nothing. *)
                  add_timer state
                    (Int64.to_float ms /. 1000.0)
                    (fun () -> Queue.add (Continue (proc, k)) state.runq);
                  None)
          | Emo_eval.Net_close_listener l ->
              Some
                (fun (k : (a, unit) Effect.Shallow.continuation) ->
                  if l.Emo_eval.lclosed then
                    Effect.Shallow.continue_with k
                      (Emo_eval.net_error
                         (Printf.sprintf "the listener on %s is already closed"
                            l.Emo_eval.ldesc))
                      (handler state proc ())
                  else (
                    l.Emo_eval.lclosed <- true;
                    (match Hashtbl.find_opt state.listeners l.Emo_eval.lid with
                    | Some (fd, _ctx) -> (
                        try Unix.close fd with Unix.Unix_error _ -> ())
                    | None -> ());
                    Hashtbl.remove state.listeners l.Emo_eval.lid;
                    Effect.Shallow.continue_with k
                      (Emo_eval.net_ok (Emo_eval.TcpListener l))
                      (handler state proc ())))
          | _ -> None);
    }

  (* The connection's whole-operation deadline, computed when the
     operation starts so multi-park reads honor one budget. *)
  and conn_deadline c =
    if c.Emo_eval.ctimeout > 0.0 then
      Some (Unix.gettimeofday () +. c.Emo_eval.ctimeout)
    else None

  (* The closed-connection check every connection operation starts with. *)
  and conn_entry :
      state ->
      Emo_eval.process ->
      (Emo_eval.value, unit) Effect.Shallow.continuation ->
      Emo_eval.conn ->
      (live -> Emo_eval.exit_info option) ->
      Emo_eval.exit_info option =
   fun state proc k c body ->
    let closed =
      Emo_eval.net_error
        (Printf.sprintf "the connection to %s is closed" c.Emo_eval.cdesc)
    in
    if c.Emo_eval.cclosed then
      Effect.Shallow.continue_with k closed (handler state proc ())
    else
      match Hashtbl.find_opt state.live c.Emo_eval.cid with
      | Some live -> body live
      | None -> Effect.Shallow.continue_with k closed (handler state proc ())

  (* Parks on fd interest plus the deadline; the timeout message states
     the configured budget, which is what the operation was given. An
     operation whose fd dies with the timeout — the handshake parks,
     where no conn owns the fd until success — passes ~on_timeout to
     close it before the error answers. *)
  and park_fd :
      state ->
      Emo_eval.process ->
      (Emo_eval.value, unit) Effect.Shallow.continuation ->
      bool ref ->
      Unix.file_descr ->
      [ `R | `W ] ->
      deadline:float option ->
      timeout_message:string ->
      ?on_timeout:(state -> Emo_eval.exit_info option) ->
      (state -> Emo_eval.exit_info option) ->
      Emo_eval.exit_info option =
   fun state proc k finished fd kind ~deadline ~timeout_message ?on_timeout
       step ->
    (* A wake only re-runs the step when nothing has completed the
       operation yet; the completion itself goes through finish_w,
       which sets the flag — so a racing timer and readiness wake resume
       the parked continuation exactly once. *)
    let wake st = if !finished then None else step st in
    add_io state fd kind (fun () -> Queue.add (Io (proc, wake)) state.runq);
    (match deadline with
    | Some dl ->
        let remaining = max 0.001 (dl -. Unix.gettimeofday ()) in
        add_timer state remaining (fun () ->
            Queue.add
              (Io
                 ( proc,
                   fun st ->
                     if !finished then None
                     else
                       match on_timeout with
                       | Some step -> step st
                       | None ->
                           finish_w finished st proc k
                             (Emo_eval.net_error timeout_message) ))
              state.runq)
    | None -> ());
    None

  and finish :
      'x.
      state ->
      Emo_eval.process ->
      ('x, unit) Effect.Shallow.continuation ->
      'x ->
      Emo_eval.exit_info option =
   fun state proc k v ->
    Effect.Shallow.continue_with k v (handler state proc ())

  (* Guarded completions: the first of a readiness wake and a deadline
     wake wins; later ones observe the flag and do nothing. *)
  and finish_w :
      'x.
      bool ref ->
      state ->
      Emo_eval.process ->
      ('x, unit) Effect.Shallow.continuation ->
      'x ->
      Emo_eval.exit_info option =
   fun finished st proc k v ->
    if !finished then None
    else (
      finished := true;
      finish st proc k v)

  and connect_entry state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation) ~(host : string)
      ~(port : int) ~(timeout : float) (addresses : string list) :
      Emo_eval.exit_info option =
    let target = Printf.sprintf "%s:%d" host port in
    let addrs =
      List.map
        (fun a ->
          {
            cfam =
              (if String.contains a ':' then Unix.PF_INET6 else Unix.PF_INET);
            caddr = Unix.ADDR_INET (Unix.inet_addr_of_string a, port);
          })
        addresses
    in
    let deadline =
      if timeout > 0.0 then Some (Unix.gettimeofday () +. timeout) else None
    in
    let message =
      Printf.sprintf "timed out after %gs connecting to %s" timeout target
    in
    connect_next state proc k ~target ~deadline ~message ~tls:None ~tls_name:""
      ~tls_verify:false ~last_error:None addrs

  (* A TLS connect runs the same connect machinery; on a connected socket
     the TLS handshake takes over, parking through the scheduler. *)
  and connect_tls_entry state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation) ~(host : string)
      ~(port : int) ~(timeout : float) ~(options : Emo_eval.tls_client_options)
      (addresses : string list) : Emo_eval.exit_info option =
    let tls_name =
      if options.Emo_eval.tls_server_name = "" then host
      else options.Emo_eval.tls_server_name
    in
    if (not options.Emo_eval.tls_insecure) && tls_name_is_ip_literal tls_name
    then
      Effect.Shallow.continue_with k
        (Emo_eval.net_error
           (Printf.sprintf
              "tls: cannot verify a certificate for the IP address `%s`; pass \
               server_name with the certificate's DNS name"
              tls_name))
        (handler state proc ())
    else
      match client_tls_ctx options with
      | Error reason ->
          Effect.Shallow.continue_with k
            (Emo_eval.net_error reason)
            (handler state proc ())
      | Ok ctx ->
          let target = Printf.sprintf "%s:%d" host port in
          let addrs =
            List.map
              (fun a ->
                {
                  cfam =
                    (if String.contains a ':' then Unix.PF_INET6
                     else Unix.PF_INET);
                  caddr = Unix.ADDR_INET (Unix.inet_addr_of_string a, port);
                })
              addresses
          in
          let deadline =
            if timeout > 0.0 then Some (Unix.gettimeofday () +. timeout)
            else None
          in
          let message =
            Printf.sprintf "timed out after %gs connecting to %s" timeout target
          in
          connect_next state proc k ~target ~deadline ~message ~tls:(Some ctx)
            ~tls_name
            ~tls_verify:(not options.Emo_eval.tls_insecure)
            ~last_error:None addrs

  (* A unix-domain connect has one candidate address: the path itself. *)
  and connect_unix_entry state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation) ~(path : string)
      ~(timeout : float) : Emo_eval.exit_info option =
    let target = Printf.sprintf "unix socket %s" path in
    let deadline =
      if timeout > 0.0 then Some (Unix.gettimeofday () +. timeout) else None
    in
    let message =
      Printf.sprintf "timed out after %gs connecting to %s" timeout target
    in
    connect_next state proc k ~target ~deadline ~message ~tls:None ~tls_name:""
      ~tls_verify:false ~last_error:None
      [ { cfam = Unix.PF_UNIX; caddr = Unix.ADDR_UNIX path } ]

  and connect_next state proc k ~target ~deadline ~message
      ~(tls : Ssl.context option) ~(tls_name : string) ~(tls_verify : bool)
      ~(last_error : Unix.error option) addrs =
    (* Happy eyeballs: the first candidate starts at once, the next one
       every 250ms while nothing has connected, and a refused attempt
       starts the next immediately. The first socket to connect wins; the
       rest close. One overall deadline still bounds the race. *)
    let finished = ref false in
    let pending = ref 0 in
    let remaining = ref (interleave_candidates addrs) in
    let live_fds = ref [] in
    let last_error = ref last_error in
    let failure_reason () =
      match !last_error with
      | Some Unix.ECONNREFUSED ->
          Printf.sprintf "connection refused to %s" target
      | Some err ->
          Printf.sprintf "cannot connect to %s: %s" target
            (Unix.error_message err)
      | None -> Printf.sprintf "cannot connect to %s" target
    in
    let finish_failure st reason =
      if !finished then None
      else (
        List.iter
          (fun fd ->
            drop_io st fd `W;
            try Unix.close fd with Unix.Unix_error _ -> ())
          !live_fds;
        live_fds := [];
        finish_w finished st proc k (Emo_eval.net_error reason))
    in
    let rec attempt st addr =
      if !finished then None
      else begin
        let fd = Unix.socket addr.cfam Unix.SOCK_STREAM 0 in
        Unix.set_nonblock fd;
        live_fds := fd :: !live_fds;
        incr pending;
        let settled = ref false in
        let succeed st =
          if (not !settled) && not !finished then begin
            settled := true;
            decr pending;
            List.iter
              (fun other ->
                if other <> fd then (
                  drop_io st other `W;
                  try Unix.close other with Unix.Unix_error _ -> ()))
              !live_fds;
            live_fds := [ fd ];
            connect_tls_upgrade st proc k finished fd target tls tls_name
              tls_verify ~deadline
          end
          else None
        in
        let refuse st err =
          if (not !settled) && not !finished then begin
            settled := true;
            decr pending;
            last_error := Some err;
            drop_io st fd `W;
            (try Unix.close fd with Unix.Unix_error _ -> ());
            live_fds := List.filter (fun other -> other <> fd) !live_fds;
            start_next st
          end
          else None
        in
        let step st =
          match Unix.getsockopt_error fd with
          | Some err -> refuse st err
          | None -> succeed st
        in
        match Unix.connect fd addr.caddr with
        | () -> succeed st
        | exception Unix.Unix_error ((Unix.EINPROGRESS | Unix.EWOULDBLOCK), _, _)
          ->
            add_io st fd `W (fun () -> Queue.add (Io (proc, step)) st.runq);
            None
        | exception Unix.Unix_error (err, _, _) -> refuse st err
      end
    and start_next st =
      if !finished then None
      else if !remaining = [] && !pending = 0 then
        finish_failure st (failure_reason ())
      else
        match !remaining with
        | [] -> None
        | addr :: rest ->
            remaining := rest;
            if !remaining <> [] then stagger ();
            attempt st addr
    and stagger () =
      add_timer state 0.25 (fun () ->
          if not !finished then
            Queue.add (Io (proc, fun st -> start_next st)) state.runq)
    in
    (match deadline with
    | Some dl ->
        let budget = max 0.001 (dl -. Unix.gettimeofday ()) in
        add_timer state budget (fun () ->
            if not !finished then
              Queue.add
                (Io (proc, fun st -> finish_failure st message))
                state.runq)
    | None -> ());
    if addrs = [] then finish_failure state (failure_reason ())
    else start_next state

  (* One negotiate-all profile for both ends of a TLS connection: TLS 1.2
     up to 1.3. The two SSL-2.0/3.0-era constants of this binding are the
     only ones OpenSSL 4 refuses (`Failed to set protocol to SSLv3`), and
     1.2 is the floor OpenSSL 3 negotiates anyway. *)
  and tls_context (kind : Ssl.context_type) : Ssl.context =
    let ctx = Ssl.create_context Ssl.TLSv1_2 kind in
    Ssl.set_max_protocol_version ctx Ssl.TLSv1_3;
    ctx

  (* A verifying client context, or one that explicitly skips
     verification (`net_tls_connect_insecure` — visibly dangerous, never
     a default). The trust store is the configured CA file, or the
     system's when the option is empty; a client certificate turns the
     connect into mTLS. *)
  and client_tls_ctx (options : Emo_eval.tls_client_options) :
      (Ssl.context, string) result =
    let ctx = tls_context Ssl.Client_context in
    if options.Emo_eval.tls_insecure then (
      Ssl.set_verify ctx [] None;
      Ok ctx)
    else
      match
        if options.Emo_eval.tls_ca_file = "" then (
          ignore (Ssl.set_default_verify_paths ctx);
          Ok ())
        else
          try
            Ssl.load_verify_locations ctx options.Emo_eval.tls_ca_file "";
            Ok ()
          with Invalid_argument message ->
            Error
              (Printf.sprintf "cannot load the TLS CA file `%s`: %s"
                 options.Emo_eval.tls_ca_file message)
      with
      | Error reason -> Error reason
      | Ok () -> (
          try
            if options.Emo_eval.tls_client_cert_file <> "" then
              Ssl.use_certificate ctx options.Emo_eval.tls_client_cert_file
                options.Emo_eval.tls_client_key_file;
            Ssl.set_verify ctx
              [ Ssl.Verify_peer; Ssl.Verify_fail_if_no_peer_cert ]
              None;
            Ok ctx
          with
          | Ssl.Certificate_error message | Ssl.Private_key_error message ->
            Error
              (Printf.sprintf "cannot load the TLS client certificate `%s`: %s"
                 options.Emo_eval.tls_client_cert_file message))

  (* An address literal needs no SNI name; a hostname does. *)
  and tls_name_is_ip_literal (name : string) : bool =
    try
      ignore (Unix.inet_addr_of_string name);
      true
    with Failure _ -> false

  (* Upgrades a just-connected socket: plain connects finish
     immediately; TLS hands the socket to OpenSSL and shakes hands
     asynchronously. The verification name is set on the socket before
     the handshake, so a certificate for another host fails closed; SNI
     carries the same name unless it is an address literal. *)
  and connect_tls_upgrade state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (finished : bool ref) (fd : Unix.file_descr) (target : string)
      (tls : Ssl.context option) (tls_name : string) (tls_verify : bool)
      ~(deadline : float option) : Emo_eval.exit_info option =
    match tls with
    | None ->
        finish_w finished state proc k
          (Emo_eval.net_ok (Emo_eval.TcpConn (make_conn state fd target)))
    | Some ctx ->
        let ssl = Ssl.embed_socket fd ctx in
        if tls_verify then Ssl.set_host ssl tls_name;
        if not (tls_name_is_ip_literal tls_name) then
          Ssl.set_client_SNI_hostname ssl tls_name;
        handshake state proc k finished fd ssl target ~deadline Ssl.connect

  (* Drives a nonblocking TLS handshake to completion: want_read /
     want_write park the continuation on the fd, so both ends of a
     loopback handshake progress through the scheduler. Failure closes
     the fd — no conn owns it yet, the conn is minted only on success —
     the same close the c runtime runs here. *)
  and handshake state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (finished : bool ref) (fd : Unix.file_descr) (ssl : Ssl.socket)
      (desc : string) ~(deadline : float option) (once : Ssl.socket -> unit) :
      Emo_eval.exit_info option =
    match with_sigpipe_ignored (fun () -> once ssl) with
    | () ->
        finish_w finished state proc k
          (Emo_eval.net_ok (Emo_eval.TcpConn (make_tls_conn state fd ssl desc)))
    | exception
        ( Ssl.Connection_error (Ssl.Error_want_read as want)
        | Ssl.Accept_error (Ssl.Error_want_read as want) )
      when want = Ssl.Error_want_read ->
        park_and_handshake state proc k finished fd ssl desc ~deadline `R once
    | exception
        ( Ssl.Connection_error (Ssl.Error_want_write as want)
        | Ssl.Accept_error (Ssl.Error_want_write as want) )
      when want = Ssl.Error_want_write ->
        park_and_handshake state proc k finished fd ssl desc ~deadline `W once
    | exception
        (Ssl.Connection_error _ | Ssl.Accept_error _ | Ssl.Verify_error _) ->
        (* The failed handshake's fd stays unowned — make_tls_conn runs on
           the success path alone — so the failure closes it here, one
           bad client one fd spent, none left behind. *)
        (try Unix.close fd with Unix.Unix_error _ -> ());
        finish_w finished state proc k
          (Emo_eval.net_error
             (Printf.sprintf "the TLS handshake with %s failed: %s" desc
                ((Ssl.get_error_string [@alert "-deprecated"]) ())))

  and park_and_handshake state proc k finished fd ssl desc ~deadline kind once =
    (* The deadline kill closes the fd too, by the same unowned-fd rule;
       a readiness wake racing the timer observes the finished flag and
       touches nothing. *)
    let message = Printf.sprintf "timed out handshaking with %s" desc in
    park_fd state proc k finished fd kind ~deadline ~timeout_message:message
      ~on_timeout:(fun st ->
        (try Unix.close fd with Unix.Unix_error _ -> ());
        finish_w finished st proc k (Emo_eval.net_error message))
      (fun st -> handshake st proc k finished fd ssl desc ~deadline once)

  (* The TLS half of `net_tls_wrap`: shakes hands on an existing plain
     connection, then attaches the SSL socket to that same connection. *)
  and wrap_handshake state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (finished : bool ref) (c : Emo_eval.conn) (live : live) (ssl : Ssl.socket)
      (desc : string) (deadline : float option) : Emo_eval.exit_info option =
    match with_sigpipe_ignored (fun () -> Ssl.connect ssl) with
    | () ->
        Hashtbl.replace state.live c.Emo_eval.cid { live with ltls = Some ssl };
        finish_w finished state proc k (Emo_eval.net_ok (Emo_eval.TcpConn c))
    | exception
        ( Ssl.Connection_error (Ssl.Error_want_read as want)
        | Ssl.Accept_error (Ssl.Error_want_read as want) )
      when want = Ssl.Error_want_read ->
        park_fd state proc k finished live.lfd `R ~deadline
          ~timeout_message:(Printf.sprintf "timed out handshaking with %s" desc)
          (fun st -> wrap_handshake st proc k finished c live ssl desc deadline)
    | exception
        ( Ssl.Connection_error (Ssl.Error_want_write as want)
        | Ssl.Accept_error (Ssl.Error_want_write as want) )
      when want = Ssl.Error_want_write ->
        park_fd state proc k finished live.lfd `W ~deadline
          ~timeout_message:(Printf.sprintf "timed out handshaking with %s" desc)
          (fun st -> wrap_handshake st proc k finished c live ssl desc deadline)
    | exception
        (Ssl.Connection_error _ | Ssl.Accept_error _ | Ssl.Verify_error _) ->
        finish_w finished state proc k
          (Emo_eval.net_error
             (Printf.sprintf "the TLS handshake with %s failed: %s" desc
                ((Ssl.get_error_string [@alert "-deprecated"]) ())))

  (* The setup half of a TLS listener: TCP listen plus a server context
     holding the certificate. A client-CA file turns on peer
     verification; requiring it makes a peer without a certificate fail
     the handshake. *)
  and tls_listener ~(host : string) ~(port : int) ~(cert_path : string)
      ~(key_path : string) (options : Emo_eval.tls_server_options) :
      (Unix.file_descr * int * Ssl.context, string) result =
    if
      options.Emo_eval.tls_require_client_cert
      && options.Emo_eval.tls_client_ca_file = ""
    then Error "tls: require_client_cert needs a ca_file to verify against"
    else
      let ctx = tls_context Ssl.Server_context in
      let trusted =
        if options.Emo_eval.tls_client_ca_file = "" then Ok ()
        else
          try
            Ssl.set_client_CA_list_from_file ctx
              options.Emo_eval.tls_client_ca_file;
            Ssl.load_verify_locations ctx options.Emo_eval.tls_client_ca_file "";
            Ssl.set_verify ctx
              (if options.Emo_eval.tls_require_client_cert then
                 [ Ssl.Verify_peer; Ssl.Verify_fail_if_no_peer_cert ]
               else [ Ssl.Verify_peer ])
              None;
            Ok ()
          with Invalid_argument message ->
            Error
              (Printf.sprintf "cannot load the TLS client CA file `%s`: %s"
                 options.Emo_eval.tls_client_ca_file message)
      in
      match trusted with
      | Error reason -> Error reason
      | Ok () -> (
          match Ssl.use_certificate ctx cert_path key_path with
          | () -> (
              match listen_on host port with
              | Ok (fd, bound) -> Ok (fd, bound, ctx)
              | Error reason -> Error reason)
          | exception
              (Ssl.Certificate_error message | Ssl.Private_key_error message) ->
              Error
                (Printf.sprintf "cannot load the TLS certificate for %s:%d: %s"
                   host port message))

  and accept_loop state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (finished : bool ref) (l : Emo_eval.listener) (deadline : float option) :
      Emo_eval.exit_info option =
    if l.Emo_eval.lclosed then
      Effect.Shallow.continue_with k
        (Emo_eval.net_error
           (Printf.sprintf "the listener on %s is closed" l.Emo_eval.ldesc))
        (handler state proc ())
    else
      let fd, tls_ctx = Hashtbl.find state.listeners l.Emo_eval.lid in
      match Unix.accept fd with
      | client, sockaddr -> (
          (* Linux does not inherit O_NONBLOCK across accept (BSD does),
             so without this the accepted socket is blocking and its first
             read or write would block the whole single-threaded
             scheduler. *)
          Unix.set_nonblock client;
          let desc = describe_sockaddr sockaddr in
          match tls_ctx with
          | None ->
              finish_w finished state proc k
                (Emo_eval.net_ok
                   (Emo_eval.TcpConn (make_conn state client desc)))
          | Some ctx ->
              let ssl = Ssl.embed_socket client ctx in
              handshake state proc k finished client ssl desc ~deadline
                Ssl.accept)
      | exception Unix.Unix_error (Unix.EAGAIN, _, _) ->
          park_fd state proc k finished fd `R ~deadline
            ~timeout_message:
              (Printf.sprintf "timed out waiting to accept on %s"
                 l.Emo_eval.ldesc) (fun st ->
              accept_loop st proc k finished l deadline)
      | exception Unix.Unix_error (err, _, _) ->
          finish_w finished state proc k
            (Emo_eval.net_error (io_reason "accept" l.Emo_eval.ldesc err))

  (* The setup half of a unix-domain listener: bind and listen, reporting
     failure as the reason string. *)
  and bind_unix_listener path : (Unix.file_descr, string) result =
    let fd = Unix.socket Unix.PF_UNIX Unix.SOCK_STREAM 0 in
    match Unix.bind fd (Unix.ADDR_UNIX path) with
    | () ->
        Unix.listen fd 128;
        Ok fd
    | exception Unix.Unix_error (err, _, _) ->
        (try Unix.close fd with Unix.Unix_error _ -> ());
        Error
          (Printf.sprintf "cannot listen on unix socket %s: %s" path
             (Unix.error_message err))

  (* The setup half of a UDP socket: resolve, socket, bind; returns the
     fd and the bound port. *)
  and bind_udp_socket host port : (Unix.file_descr * int, string) result =
    match
      match Unix.getaddrinfo host "0" [ Unix.AI_SOCKTYPE Unix.SOCK_DGRAM ] with
      | entry :: _ -> Ok (entry.Unix.ai_family, entry.Unix.ai_addr)
      | [] -> Error (Printf.sprintf "cannot resolve host `%s`" host)
      | exception Unix.Unix_error _ ->
          Error (Printf.sprintf "cannot resolve host `%s`" host)
    with
    | Error reason -> Error reason
    | Ok (family, addr) -> (
        let fd = Unix.socket family Unix.SOCK_DGRAM 0 in
        match Unix.bind fd addr with
        | () ->
            let bound =
              match (Unix.getsockname fd : Unix.sockaddr) with
              | Unix.ADDR_INET (_, p) -> p
              | _ -> port
            in
            Ok (fd, bound)
        | exception Unix.Unix_error (err, _, _) ->
            (try Unix.close fd with Unix.Unix_error _ -> ());
            Error
              (Printf.sprintf "cannot bind udp on %s:%d: %s" host port
                 (Unix.error_message err)))

  (* Sends one datagram; a full buffer parks the send on write interest.
     The peer address arrives resolved. *)
  and udp_send_entry state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation) (addr : string)
      (port : int) (data : string) (u : Emo_eval.udp) :
      Emo_eval.exit_info option =
    if u.Emo_eval.uclosed then
      Effect.Shallow.continue_with k
        (Emo_eval.net_error
           (Printf.sprintf "the udp socket on %s is closed" u.Emo_eval.udesc))
        (handler state proc ())
    else
      let fd = Hashtbl.find state.udps u.Emo_eval.uid in
      let bytes = Bytes.of_string data in
      let finished = ref false in
      let deadline =
        if u.Emo_eval.utimeout > 0.0 then
          Some (Unix.gettimeofday () +. u.Emo_eval.utimeout)
        else None
      in
      (* The peer name rides in unresolved; the same lookup the bind
         used picks its address. *)
      match resolve_addrs addr with
      | [] ->
          Effect.Shallow.continue_with k
            (Emo_eval.net_error
               (Printf.sprintf "cannot resolve host `%s`" addr))
            (handler state proc ())
      | resolved :: _ ->
          let target =
            Unix.ADDR_INET (Unix.inet_addr_of_string resolved, port)
          in
          let rec send_step st =
            match Unix.sendto fd bytes 0 (Bytes.length bytes) [] target with
            | _n ->
                finish_w finished st proc k
                  (Emo_eval.net_ok (Emo_eval.UdpSocket u))
            | exception Unix.Unix_error (Unix.EAGAIN, _, _) ->
                park_fd state proc k finished fd `W ~deadline
                  ~timeout_message:
                    (Printf.sprintf "timed out sending on %s" u.Emo_eval.udesc)
                  send_step
            | exception Unix.Unix_error (err, _, _) ->
                finish_w finished st proc k
                  (Emo_eval.net_error (io_reason "send" u.Emo_eval.udesc err))
          in
          send_step state

  (* Waits for one datagram and returns it as (data, host, port). *)
  and udp_recv_entry state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (u : Emo_eval.udp) : Emo_eval.exit_info option =
    if u.Emo_eval.uclosed then
      Effect.Shallow.continue_with k
        (Emo_eval.net_error
           (Printf.sprintf "the udp socket on %s is closed" u.Emo_eval.udesc))
        (handler state proc ())
    else
      let fd = Hashtbl.find state.udps u.Emo_eval.uid in
      let buf = Bytes.create 65536 in
      match Unix.recvfrom fd buf 0 65536 [] with
      | n, sockaddr ->
          let data = Bytes.sub_string buf 0 n in
          let received =
            match sockaddr with
            | Unix.ADDR_INET (addr, port) ->
                Emo_eval.Tuple
                  [
                    Emo_eval.String data;
                    Emo_eval.String (Unix.string_of_inet_addr addr);
                    Emo_eval.Int64 (Int64.of_int port);
                  ]
            | Unix.ADDR_UNIX _ ->
                Emo_eval.Tuple
                  [
                    Emo_eval.String data; Emo_eval.String ""; Emo_eval.Int64 0L;
                  ]
          in
          Effect.Shallow.continue_with k (Emo_eval.net_ok received)
            (handler state proc ())
      | exception Unix.Unix_error (Unix.EAGAIN, _, _) ->
          let finished = ref false in
          let deadline =
            if u.Emo_eval.utimeout > 0.0 then
              Some (Unix.gettimeofday () +. u.Emo_eval.utimeout)
            else None
          in
          park_fd state proc k finished fd `R ~deadline
            ~timeout_message:
              (Printf.sprintf "timed out waiting to receive on %s"
                 u.Emo_eval.udesc) (fun st -> udp_recv_entry st proc k u)
      | exception Unix.Unix_error (err, _, _) ->
          Effect.Shallow.continue_with k
            (Emo_eval.net_error (io_reason "receive" u.Emo_eval.udesc err))
            (handler state proc ())

  and read_chunk live buf : read_result =
    match live.ltls with
    | None -> (
        match Unix.recv live.lfd buf 0 (Bytes.length buf) [] with
        | 0 -> REof
        | n -> RData n
        | exception Unix.Unix_error (Unix.EAGAIN, _, _) -> RWant `R
        | exception Unix.Unix_error (err, _, _) ->
            RFailed (Unix.error_message err))
    | Some ssl -> (
        match with_sigpipe_ignored (fun () -> Ssl.read ssl buf 0 (Bytes.length buf)) with
        | 0 -> REof
        | n -> RData n
        | exception Ssl.Read_error Ssl.Error_want_read -> RWant `R
        | exception Ssl.Read_error Ssl.Error_want_write -> RWant `W
        | exception Ssl.Read_error Ssl.Error_zero_return -> REof
        | exception (Ssl.Read_error _ | Ssl.Connection_error _) ->
            let detail = (Ssl.get_error_string [@alert "-deprecated"]) () in
            if tls_read_eof detail then REof else RFailed detail
        | exception Unix.Unix_error (Unix.EAGAIN, _, _) -> RWant `R)

  and read_line_loop state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (finished : bool ref) (c : Emo_eval.conn) (live : live)
      (deadline : float option) : Emo_eval.exit_info option =
    match line_in_buffer live with
    | Some line ->
        finish_w finished state proc k (Emo_eval.net_ok (Emo_eval.String line))
    | None ->
        read_more state proc k finished c live deadline
          ~timeout_what:"reading a line from"
          ~at_eof:(fun st rest ->
            (* A clean close completes with an empty line; a close
               mid-line is a failure, never a silent partial line. *)
            if rest = "" then
              finish_w finished st proc k (Emo_eval.net_ok (Emo_eval.String ""))
            else
              finish_w finished st proc k
                (Emo_eval.net_error
                   (Printf.sprintf "the connection to %s closed mid-line"
                      c.Emo_eval.cdesc)))
          ~again:(fun st -> read_line_loop st proc k finished c live deadline)

  and read_exactly_loop state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (finished : bool ref) (c : Emo_eval.conn) (live : live)
      (deadline : float option) (n : int) : Emo_eval.exit_info option =
    if Buffer.length live.rbuf >= n then
      finish_w finished state proc k
        (Emo_eval.net_ok (Emo_eval.String (buffer_take live n)))
    else
      read_more state proc k finished c live deadline
        ~timeout_what:"reading from"
        ~at_eof:(fun st rest ->
          finish_w finished st proc k
            (Emo_eval.net_error
               (Printf.sprintf
                  "the connection to %s closed after %d of %d bytes"
                  c.Emo_eval.cdesc (String.length rest) n)))
        ~again:(fun st ->
          read_exactly_loop st proc k finished c live deadline n)

  and read_all_loop state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (finished : bool ref) (c : Emo_eval.conn) (live : live)
      (deadline : float option) : Emo_eval.exit_info option =
    read_more state proc k finished c live deadline ~timeout_what:"reading from"
      ~at_eof:(fun st rest ->
        (* read_all delivers everything that arrived, empty included. *)
        finish_w finished st proc k (Emo_eval.net_ok (Emo_eval.String rest)))
      ~again:(fun st -> read_all_loop st proc k finished c live deadline)

  (* Pulls one chunk into the live buffer and re-runs [again]; the three
     read operations differ only in when their buffer satisfies them, so
     EOF and readiness handling is shared here. *)
  and read_more state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (finished : bool ref) (c : Emo_eval.conn) (live : live)
      (deadline : float option) ~(timeout_what : string)
      ~(at_eof : state -> string -> Emo_eval.exit_info option)
      ~(again : state -> Emo_eval.exit_info option) : Emo_eval.exit_info option
      =
    let buf = Bytes.create 16384 in
    match read_chunk live buf with
    | RData n ->
        Buffer.add_subbytes live.rbuf buf 0 n;
        again state
    | REof ->
        let rest = Buffer.contents live.rbuf in
        Buffer.reset live.rbuf;
        at_eof state rest
    | RWant kind ->
        park_fd state proc k finished live.lfd kind ~deadline
          ~timeout_message:
            (Printf.sprintf "timed out %s %s" timeout_what c.Emo_eval.cdesc)
          again
    | RFailed detail ->
        finish_w finished state proc k
          (Emo_eval.net_error
             (Printf.sprintf "cannot read on %s: %s" c.Emo_eval.cdesc detail))

  and write_loop state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (finished : bool ref) (c : Emo_eval.conn) (live : live)
      (deadline : float option) (bytes : Bytes.t) (off : int) :
      Emo_eval.exit_info option =
    let len = Bytes.length bytes in
    let sent, want =
      match live.ltls with
      | None -> (
          match
            with_sigpipe_ignored (fun () ->
                Unix.send live.lfd bytes off (len - off) [])
          with
          | n -> (n, None)
          | exception Unix.Unix_error (Unix.EAGAIN, _, _) -> (0, Some `W)
          | exception Unix.Unix_error (err, _, _) ->
              (0, Some (`Failed (io_reason "write" c.Emo_eval.cdesc err))))
      | Some ssl -> (
          match with_sigpipe_ignored (fun () -> Ssl.write ssl bytes off (len - off)) with
          | n -> (n, None)
          | exception Ssl.Write_error Ssl.Error_want_read -> (0, Some `R)
          | exception Ssl.Write_error Ssl.Error_want_write -> (0, Some `W)
          | exception (Ssl.Write_error _ | Ssl.Connection_error _) ->
              ( 0,
                Some
                  (`Failed
                     (Printf.sprintf "cannot write on %s: %s" c.Emo_eval.cdesc
                        ((Ssl.get_error_string [@alert "-deprecated"]) ()))) ))
    in
    let off = off + sent in
    let park kind =
      park_fd state proc k finished live.lfd kind ~deadline
        ~timeout_message:
          (Printf.sprintf "timed out writing to %s" c.Emo_eval.cdesc) (fun st ->
          write_loop st proc k finished c live deadline bytes off)
    in
    match want with
    | Some (`Failed reason) ->
        finish_w finished state proc k (Emo_eval.net_error reason)
    | Some `R -> park `R
    | Some `W -> park `W
    | None when off >= len ->
        finish_w finished state proc k (Emo_eval.net_ok (Emo_eval.TcpConn c))
    | None -> park `W

  (* The fd passage: one sendmsg carrying one SCM_RIGHTS name, one
     recvmsg reading the ancillary queue back. Would-block (-2) parks on
     the socket exactly like every conn read and write; the failure is a
     value, the det scheduler's own texts. The send answers the bytes
     sent (a partial send its own count); the read answers the flat
     (R, data, fd) triple, the fd -1 when the frame carried no name, a
     zero-byte frame data rather than EOF. *)
  and sendmsg_fd_loop state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (finished : bool ref) (c : Emo_eval.conn) (live : live)
      (deadline : float option) (data : string) (pass_fd : int) :
      Emo_eval.exit_info option =
    match Emo_eval.emo_stub_sendmsg_fd live.lfd data pass_fd with
    | put when put >= 0 ->
        finish_w finished state proc k
          (Emo_eval.net_ok (Emo_eval.Int64 (Int64.of_int put)))
    | _ ->
        park_fd state proc k finished live.lfd `W ~deadline
          ~timeout_message:
            (Printf.sprintf "timed out writing to %s" c.Emo_eval.cdesc)
          (fun st ->
            sendmsg_fd_loop st proc k finished c live deadline data pass_fd)
    | exception Unix.Unix_error (err, _, _) ->
        finish_w finished state proc k
          (Emo_eval.net_error
             (Printf.sprintf "sendmsg failed: %s" (Unix.error_message err)))

  and recvmsg_fd_loop state proc
      (k : (Emo_eval.value, unit) Effect.Shallow.continuation)
      (finished : bool ref) (c : Emo_eval.conn) (live : live)
      (deadline : float option) (cap : int) : Emo_eval.exit_info option =
    match Emo_eval.emo_stub_recvmsg_fd live.lfd cap with
    | got, data, passed when got >= 0 ->
        finish_w finished state proc k
          (Emo_eval.Tuple
             [
               Emo_eval.EnumMember ("R", "ok");
               Emo_eval.String data;
               Emo_eval.Int64 (Int64.of_int passed);
             ])
    | _ ->
        park_fd state proc k finished live.lfd `R ~deadline
          ~timeout_message:
            (Printf.sprintf "timed out reading from %s" c.Emo_eval.cdesc)
          (fun st -> recvmsg_fd_loop st proc k finished c live deadline cap)
    | exception Unix.Unix_error (err, _, _) ->
        finish_w finished state proc k
          (Emo_eval.net_error
             (Printf.sprintf "recvmsg failed: %s" (Unix.error_message err)))

  (* Fires due timers, then polls fd readiness once and wakes the parked
     operations whose fd is ready. Waiters that stay parked are
     untouched. A timer that fired and queued its wake ends the pass
     there: the loop runs the wake before the next poll, so a socket
     timeout answers at its deadline instead of a whole poll late. *)
  let pump_io state =
    let now = Unix.gettimeofday () in
    let due, later = List.partition (fun (d, _) -> d <= now) state.timers in
    state.timers <- later;
    List.iter (fun (_, wake) -> wake ()) due;
    let read_fds =
      Hashtbl.fold
        (fun fd l acc ->
          if List.exists (fun w -> w.iokind = `R) l then fd :: acc else acc)
        state.io []
    in
    let write_fds =
      Hashtbl.fold
        (fun fd l acc ->
          if List.exists (fun w -> w.iokind = `W) l then fd :: acc else acc)
        state.io []
    in
    if
      Queue.is_empty state.runq
      && (read_fds <> [] || write_fds <> [] || later <> [])
    then begin
      let timeout =
        List.fold_left
          (fun acc (d, _) -> min acc (max 0.001 (d -. now)))
          1.0 later
      in
      let readable, writable, _ =
        (* A fd closed out from under its wait — another process closing
           the connection — must not poison the whole select with EBADF:
           drop the stale registration and wake its waiters, whose next
           read or write observes the closure for itself. *)
        let sweep fds =
          let rec go acc = function
            | [] -> acc
            | fd :: rest -> (
                match Unix.fstat fd with
                | exception Unix.Unix_error (Unix.EBADF, _, _) ->
                    (match Hashtbl.find_opt state.io fd with
                    | Some l ->
                        Hashtbl.remove state.io fd;
                        List.iter (fun w -> w.iowake ()) l
                    | None -> ());
                    go acc rest
                | _ -> go (fd :: acc) rest)
          in
          List.rev (go [] fds)
        in
        let read_fds = sweep read_fds in
        let write_fds = sweep write_fds in
        Unix.select read_fds write_fds [] timeout
      in
      let take_ready fd kind =
        match Hashtbl.find_opt state.io fd with
        | None -> ()
        | Some l ->
            let ready, keep = List.partition (fun w -> w.iokind = kind) l in
            if keep = [] then Hashtbl.remove state.io fd
            else Hashtbl.replace state.io fd keep;
            List.iter (fun w -> w.iowake ()) ready
      in
      List.iter (fun fd -> take_ready fd `R) readable;
      List.iter (fun fd -> take_ready fd `W) writable
    end

  let rec loop state =
    (* The root process is the program: once it has ended the program ends
       with it, and every process still runnable or parked is dropped.
       Only a receiver parked while the root still lives can never be
       woken, which is the deadlock below. *)
    match state.root.Emo_eval.status with
    | `Done _ -> ()
    | `Running ->
        if Queue.is_empty state.runq then
          if Hashtbl.length state.io > 0 || state.timers <> [] then (
            (* A server parked in accept or a client parked in a socket call
               keeps the program alive — but only while its root lives. *)
            pump_io state;
            loop state)
          else if Hashtbl.length state.cwaiters > 0 then
            (* Every live process is parked in receive with nothing left to
               wake it: the program can never move again. *)
            raise
              (Emo_eval.Error
                 ( "E3012",
                   Printf.sprintf
                     "all %d waiting processes are blocked; no message will \
                      ever arrive"
                     (Hashtbl.length state.cwaiters) ))
          else ()
        else
          let item = pick_and_take state in
          let proc =
            match item with
            | Fresh (p, _) -> p
            | Continue (p, _) -> p
            | CResumed (p, _, _, _) -> p
            | Io (p, _) -> p
          in
          state.current <- proc.Emo_eval.pid;
          let h = handler state proc () in
          let outcome =
            match item with
            | Fresh (_, body) ->
                Effect.Shallow.continue_with (Effect.Shallow.fiber body) () h
            | Continue (_, k) -> Effect.Shallow.continue_with k () h
            | CResumed (_, i, bindings, k) ->
                Effect.Shallow.continue_with k (i, bindings) h
            | Io (_, step) -> step state
          in
          (match outcome with
          | None -> ()
          | Some info -> Emo_eval.mark_exit proc info);
          loop state

  (* ---- The scheduler hookup ---- *)

  (* Registers an interface for the runtime's structural is(). *)
  let register_interface name methods =
    Hashtbl.replace Emo_eval.interface_registry name methods

  (* Runs the program's root process on the own scheduler; output streams
     to stdout. Returns the process exit code. *)
  let run (body : unit -> unit) : int =
    Emo_eval.reset_conc ();
    let state =
      {
        runq = Queue.create ();
        cwaiters = Hashtbl.create 8;
        io = Hashtbl.create 8;
        timers = [];
        live = Hashtbl.create 8;
        listeners = Hashtbl.create 8;
        udps = Hashtbl.create 8;
        current = 0;
        rng = Random.State.make [| 0 |];
        root = Emo_eval.spawn_record ();
      }
    in
    Queue.add (Fresh (state.root, body)) state.runq;
    try
      loop state;
      0
    with
    | Emo_eval.Error (code, message) ->
        Printf.eprintf "error[%s]: %s\n%!" code message;
        70
    | Emo_eval.Emo_raise v ->
        Printf.eprintf "uncaught exception: %s\n%!" (Emo_eval.to_string v);
        1
    | Emo_eval.Halt_signal -> 0
end
