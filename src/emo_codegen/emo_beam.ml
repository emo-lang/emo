(* The BEAM target: emit Core Erlang text for `erlc` to assemble.

   The grammar facts this emitter relies on were probed against the
   pinned OTP 29 reader (plan/step-18-beam.md): every atom quoted, `do`
   sequences exactly two expressions with no comma and no end, fun
   bodies are one expression with no end, and binary literals are
   per-segment `#{...}#`. *)

type env = {
  buf : Buffer.t;
  module_name : string;
      (* The module atom, which erlc requires to equal the .core file's
         stem; the CLI derives it from the requested output *)
  loops_buf : Buffer.t;
      (* loop functions, emitted at module scope after main: a loop is
         a tail-recursive local function, discovered while bodies emit *)
  mutable fresh : int;
  mutable local_map : (string * string) list;
  mutable funcs : (string * int) list;
  mutable fname : string;
  mutable loops :
    (string * string list * string option * Emo_ir.stmt option) list;
      (* each enclosing loop's (function atom, threaded Emo variable
         names — the header first on a `for` —, the Core variable
         holding its unwind claim list when in scope, its post clause),
         innermost first: break/continue call the function with the
         current values, the unwind list and a done flag *)
  mutable classes : Emo_ir.class_ list;
  mutable iface_classes : (string * string list) list;
  mutable class_field : (string * (string * int) list) list;
  mutable current_class : string option;
  mutable fforeigns : string list;
      (* `foreign def` names: the binding is skipped, a call refuses *)
  mutable cells : string list;
      (* the Core variables that hold a cell key: a `var` a closure
         captures binds into one shared row of the cells table, the
         variable names the key, and every read and write of the
         binding — in the defining scope and in the closure body alike
         — dereferences it. Keyed by the variable, not the Emo name: a
         shadowing binding mints a plain variable and stops hitting the
         row with no bookkeeping of its own *)
  mutable captured : string list;
      (* the Emo names the closure literals of the body being emitted
         take free: a `var` binding whose name lands here becomes a
         cell *)
  mutable owned : string list;
      (* the Core variables whose keys this frame holds a claim on: a
         binding that retained its value, a claimed parameter. Released
         at the frame's exits (the wrapper's arms, a return site, an
         arm's scope end, a loop's thread leaf), carried across loop
         threading by transfer. The claim discipline is the c target's
         T49 model over ETS refcount rows. *)
  mutable unwind : string option;
      (* A generated helper frame (a loop, continuation, or receive gate)
         cannot name the enclosing frame's claims directly: it carries
         the list of values whose claims an enclosing frame still holds
         under this variable, and a `return` through the helper releases
         them with the list. None in a source frame, whose own [owned]
         covers its claims. *)
  mutable renames : (string * string) list;
      (* A join's continuation reads the site's bindings through its
         parameters: (the variable a live name wore at the `if` site,
         the parameter it wears inside the continuation), outermost
         first. The owned list speaks the space it is read in — the
         continuation's — so a rule holding names from further out (a
         threaded arm's pre-statement claims) reaches a variable
         through this chain. *)
  mutable recv_gates : int list;
      (* The receive gates being emitted, innermost first, each as the
         number of loops enclosing its site. A break or a continue
         written inside a gate cannot call its loop's function from
         there — the call would land its answer back at the receive's
         site, inside the very loop activation the jump has to leave —
         so it answers a jump marker the gate carries to the site (see
         jump_in_gate); a loop entered inside the gate is called from
         the gate itself, and its jumps stay direct. *)
  mutable drain_txt : string;
      (* The statement-boundary drain as text: the call itself, or
         nothing while a pool-free frame is being emitted (see
         pool_free_stmts) — every drain site prints this. *)
  mutable pool_free : bool;
      (* The frame being emitted touches no counted value: it pools no
         birth, so it drains nothing and cannot touch a caller's pooled
         births — its head skips the pool enter and its exits the
         restore. *)
  mutable borrow : bool;
      (* A `case` pattern binding is a borrowed view of its scrutinee
         with no claim of its own; while one is in scope the emitter
         will not let a self-append reuse an array in place (the
         borrowed binding would observe the old value change). *)
}

(* The class-member name behind a mangled method fname: the mangled
   form is `cname "__" member`. *)
let member_name (c : Emo_ir.class_) (m : Emo_ir.func) : string =
  let prefix = c.Emo_ir.cname ^ "__" in
  let n = m.Emo_ir.fname in
  if String.starts_with ~prefix n then
    String.sub n (String.length prefix) (String.length n - String.length prefix)
  else n

(* The checker's ClassType carries the display name; every emitted
   table keys on the mangled one. *)
let mangled_of_display (classes : Emo_ir.class_ list) (display : string) :
    string option =
  List.find_opt
    (fun (c : Emo_ir.class_) -> String.equal c.Emo_ir.cdisplay display)
    classes
  |> Option.map (fun c -> c.Emo_ir.cname)

(* A class's content fields, in init-assignment order (the IR's only
   field order). *)
let class_fields (c : Emo_ir.class_) : string list =
  match c.Emo_ir.cinit with
  | None -> []
  | Some init ->
      List.filter_map
        (fun (st : Emo_ir.stmt) ->
          match st with Emo_ir.Set_field { name; _ } -> Some name | _ -> None)
        init.Emo_ir.fbody

(* The emitter's own statement-local scratch names. Their `let`s
   close within the statement that mints them, so they never thread
   through loop functions or continuations — only real source
   bindings do. *)
let beam_temps =
  [
    "__recv";
    "__inst_recv";
    "__thread";
    "__field_recv";
    "_spawnarg";
    "_spawnn";
    "_spawnpid";
    "_spawnself";
    "_spawnres";
    "__ret";
    "__armv";
    "__gvar";
    "case";
  ]

(* Whether a local-map key names a temp in any of its forms. The usual
   key is the pre-sanitize name fresh_var pushes (`__inst_recv`), which
   the exact list above answers. A run-time dispatch binds its already-
   fresh name as the key instead — the arm resolves through that key —
   and that key is the fresh form: an underscore over the sanitized temp
   plus the fresh number. It must never thread any more than the temp
   itself would. *)
let temp_key (name : string) : bool =
  List.mem name beam_temps
  || List.exists
       (fun t ->
         let s = "_" ^ Emo_ir.sanitize_ident t in
         String.starts_with ~prefix:s name
         && String.for_all
              (fun c -> c >= '0' && c <= '9')
              (String.sub name (String.length s)
                 (String.length name - String.length s)))
       beam_temps

let fresh_var env name =
  env.fresh <- env.fresh + 1;
  let v = Printf.sprintf "_%s%d" (Emo_ir.sanitize_ident name) env.fresh in
  env.local_map <- (name, v) :: env.local_map;
  v

(* A Core temporary with no Emo name: not in the local map, so a helper's
   unwind parameter cannot be mistaken for a live binding. *)
let fresh_temp env prefix =
  env.fresh <- env.fresh + 1;
  Printf.sprintf "_%s%d" prefix env.fresh

(* Whether a static type can carry a cells key: the identity family the
   runtime refcounts (the c target's may_own, minus the kinds this
   target holds in plain terms — strings are binaries, instances
   tuples). Unknown stays counted: the retain and release shape-check
   at run time and pass scalars through. *)
let counted_type (ty : Emo_check.t) : bool =
  match ty with
  | Emo_check.ArrayType _ | Emo_check.MapType _ | Emo_check.ListType _
  | Emo_check.BuilderType _ | Emo_check.Bytes | Emo_check.BoxType _
  | Emo_check.Unknown ->
      true
  | _ -> false

(* Whether a frame's body touches no counted value: every expression
   types uncounted (the checker's types — Unknown counts as counted)
   and no `receive` sits in it. Such a frame pools no birth and drains
   nothing, so it cannot disturb a caller's pooled births either: its
   head skips the pool enter, its exits the restore, its boundaries the
   drain. Those nine process-dictionary operations per call were the
   whole cost of the discipline on fib's million-call countdown. The
   scan errs wide — a frame it clears by mistake only hands a birth's
   release to the caller's next boundary, the safe direction. *)
let rec pool_free_stmts (xs : Emo_ir.stmt list) : bool =
  List.for_all pool_free_stmt xs

and pool_free_stmt (s : Emo_ir.stmt) : bool =
  match s with
  | Emo_ir.Check_params _ -> true
  | Emo_ir.Effect x | Emo_ir.Raise x | Emo_ir.Return_stmt x -> pool_free_expr x
  | Emo_ir.Let { init; _ }
  | Emo_ir.Assign_var { value = init; _ }
  | Emo_ir.Set_global_var { value = init; _ } ->
      pool_free_expr init
  | Emo_ir.Set_field { self_; value; _ } ->
      pool_free_expr self_ && pool_free_expr value
  | Emo_ir.Assign_index { target; index; value } ->
      pool_free_expr target && pool_free_expr index && pool_free_expr value
  | Emo_ir.If { cond; then_; else_ } ->
      pool_free_expr cond && pool_free_stmts then_ && pool_free_stmts else_
  | Emo_ir.While { cond; body; _ } ->
      pool_free_expr cond && pool_free_stmts body
  | Emo_ir.For { init; cond; post; body } ->
      pool_free_stmt init && pool_free_expr cond && pool_free_stmt post
      && pool_free_stmts body
  | Emo_ir.Case { scrutinee; branches } ->
      pool_free_expr scrutinee && List.for_all pool_free_branch branches
  | Emo_ir.Receive _ -> false
  | Emo_ir.Send { target; message } ->
      pool_free_expr target && pool_free_expr message
  | Emo_ir.Break | Emo_ir.Continue -> true

and pool_free_branch (b : Emo_ir.branch) : bool =
  (match b.Emo_ir.guard with Some g -> pool_free_expr g | None -> true)
  && pool_free_stmts b.Emo_ir.body

and pool_free_expr (x : Emo_ir.expr) : bool =
  (not (counted_type x.Emo_ir.ety))
  &&
  match x.Emo_ir.desc with
  | Emo_ir.Tuple es
  | Emo_ir.Array_lit es
  | Emo_ir.Map_lit es
  | Emo_ir.Interpolate es ->
      List.for_all pool_free_expr es
  | Emo_ir.Unary (_, a) -> pool_free_expr a
  | Emo_ir.Binary (_, a, b) -> pool_free_expr a && pool_free_expr b
  | Emo_ir.Cond { c; t; e } ->
      pool_free_expr c && pool_free_expr t && pool_free_expr e
  | Emo_ir.Index (a, i) -> pool_free_expr a && pool_free_expr i
  | Emo_ir.Field_read { obj; _ } -> pool_free_expr obj
  | Emo_ir.Call { args; _ }
  | Emo_ir.Builtin { args; _ }
  | Emo_ir.Runtime_impl { args; _ }
  | Emo_ir.Do_spawn { args; _ } ->
      List.for_all pool_free_expr args
  | Emo_ir.Call_value { f; args }
  | Emo_ir.Method { self_ = f; args; _ }
  | Emo_ir.Spawn_value { f; args } ->
      pool_free_expr f && List.for_all pool_free_expr args
  | Emo_ir.Check_arg { arg; _ } -> pool_free_expr arg
  | Emo_ir.Box_new a
  | Emo_ir.Atomic_new a
  | Emo_ir.Bytes_new a
  | Emo_ir.List_new a ->
      pool_free_expr a
  | Emo_ir.Make_exception { message; data } -> (
      pool_free_expr message
      && match data with Some d -> pool_free_expr d | None -> true)
  | Emo_ir.Closure { cbody; _ } -> pool_free_stmts cbody
  | Emo_ir.Const _ | Emo_ir.Void_value | Emo_ir.Type_ref _ | Emo_ir.Var _
  | Emo_ir.Global _ | Emo_ir.Make_enum _ | Emo_ir.Global_var _
  | Emo_ir.Builder_new ->
      true

(* A string constant as a per-byte binary literal: UTF-8 bytes in,
   UTF-8 bytes out. *)
let binary_lit (s : string) : string =
  let seg c =
    Printf.sprintf "#<%d>(8,1,'integer',['unsigned'|['big']])" (Char.code c)
  in
  let n = String.length s in
  if n = 0 then "#{}#"
  else "#{" ^ String.concat "," (List.init n (fun i -> seg s.[i])) ^ "}#"

let atom s = "'" ^ s ^ "'"

(* A module-level `var`'s persistent_term key: the same shape the const
   memo's key takes, so two programs on one node keep separate slots.
   The slot is node-global shared storage — every process the program
   spawns reads and writes the same cell, the c target's static cell. *)
let global_key env g = Printf.sprintf "{%s, %s}" (atom env.module_name) (atom g)

(* Runs [body] for its emission and hands the text back, leaving the
   buffer as it was — the way an arm of a run-time dispatch is built
   from code written in the imperative style. *)
let capturing env (body : unit -> unit) : string =
  let mark = Buffer.length env.buf in
  body ();
  let text = Buffer.sub env.buf mark (Buffer.length env.buf - mark) in
  Buffer.truncate env.buf mark;
  text

(* The builtin method arms that fire on the name alone, with no static
   guard on the receiver's type. A class method of the same name and
   arity would be routed to the builtin — and fail on the shape match —
   unless the instance answers first, so [method_call] wraps these names
   in the instance-first dispatch. Kept in step with the arms of
   [builtin_method_call]. *)
let unguarded_builtin_arms =
  [
    ("to_string", 0);
    ("length", 0);
    ("get", 1);
    ("set", 2);
    ("substring", 2);
    ("starts_with", 1);
    ("index_of", 1);
    ("trim", 0);
    ("lower", 0);
    ("upper", 0);
    ("split", 1);
    ("replace", 2);
    ("chars", 0);
    ("append", 1);
    ("sort", 0);
    ("read", 0);
    ("replace", 1);
    ("push_front", 1);
    ("push_back", 1);
    ("pop_front", 0);
    ("pop_back", 0);
    ("to_bytes", 0);
    ("has", 1);
    ("remove", 1);
    ("keys", 0);
    ("values", 0);
    ("push", 1);
    ("to_array", 0);
    ("get_u16_le", 1);
    ("get_u32_le", 1);
    ("get_u64_le", 1);
    ("set_u16_le", 2);
    ("set_u32_le", 2);
    ("set_u64_le", 2);
    ("to_hex", 0);
    ("sqrt", 0);
    ("floor", 0);
    ("ceil", 0);
    ("trunc", 0);
    ("to_float64", 0);
    ("to_int64", 0);
    ("to_byte", 0);
    ("to_bits", 0);
    ("from_int64", 1);
    ("from_bits", 1);
    ("is", 1);
  ]

(* A float literal, normalized: `%F` writes 65535.0 as `65535.`, which
   Core Erlang reads as an integer followed by a stray dot, and `%.17g`
   writes 3.14159 as 3.1415899999999999. The shortest decimal that reads
   back as the same double always carries a fraction and an exponent the
   grammar accepts. *)
let float_lit (f : float) : string =
  let rec shortest p =
    if p >= 17 then Printf.sprintf "%.17g" f
    else
      let s = Printf.sprintf "%.*g" p f in
      if float_of_string s = f then s else shortest (p + 1)
  in
  let s = shortest 1 in
  let n = String.length s in
  let rec find i =
    if i >= n then None
    else match s.[i] with 'e' | 'E' -> Some i | _ -> find (i + 1)
  in
  let mantissa, exponent =
    match find 0 with
    | Some i -> (String.sub s 0 i, Some (String.sub s (i + 1) (n - i - 1)))
    | None -> (s, None)
  in
  let mantissa =
    if String.contains mantissa '.' then mantissa else mantissa ^ ".0"
  in
  match exponent with None -> mantissa | Some e -> mantissa ^ "E" ^ e

(* the instance pattern for a class: the tag, the class atom, then one
   wildcard per field (fields live inline in the tuple) *)
let instance_pattern (classes : Emo_ir.class_ list) (cname : string) : string =
  let n =
    match
      List.find_opt
        (fun (c : Emo_ir.class_) -> String.equal c.Emo_ir.cname cname)
        classes
    with
    | Some c -> List.length (class_fields c)
    | None -> 0
  in
  let wilds =
    String.concat ", " (List.init n (fun i -> "_f" ^ string_of_int i))
  in
  match n with
  | 0 -> Printf.sprintf "{'emo_inst', %s}" (atom cname)
  | _ -> Printf.sprintf "{'emo_inst', %s, %s}" (atom cname) wilds

(* A class's display name as the interpreter says it: the entry module
   renders bare — the interpreter names the entry file's module nothing
   — and a main/ subdirectory keeps its full path. The instance rendering
   and the runtime field refusal both speak it. *)
let entry_bare (d : string) =
  let drop = "main." in
  if
    String.starts_with ~prefix:drop d
    && not (String.contains (String.sub d 5 (String.length d - 5)) '.')
  then String.sub d 5 (String.length d - 5)
  else d

let put env s = Buffer.add_string env.buf s

(* A frame's head: the pool scope by the body's scan — the enter call
   and the drain text when the body touches a counted value, neither
   when it does not (pool_free_stmts). The caller saves and restores
   env.pool_free and env.drain_txt around the frame like its other
   scope fields. *)
let enter_pool_scope env (body : Emo_ir.stmt list) : unit =
  env.pool_free <- pool_free_stmts body;
  env.drain_txt <- (if env.pool_free then "" else "do apply 'emo_drain'/0 () ");
  if not env.pool_free then put env "do apply 'emo_pool_enter'/0 () "

(* A birth's claim rides the statement pool: the code answers the value,
   the pool owns the claim, the next statement boundary releases it.
   Anything the statement keeps beyond that (a binding, a container
   row) retains its own claim on top. *)
let pool_wrap_code (ty : Emo_check.t) (code : string) : string =
  if counted_type ty then Printf.sprintf "apply 'emo_pool_add'/1 (%s)" code
  else code

(* A keep-site's own claim: the binding or row retains what it stores. *)
let retain_wrap_code (ty : Emo_check.t) (code : string) : string =
  if counted_type ty then Printf.sprintf "apply 'emo_tag_retain'/1 (%s)" code
  else code

(* A list expression over [vars] with an optional existing list as its
   tail: what a helper frame's unwind parameter receives. *)
let unwind_list_code (vars : string list) (tail : string option) : string =
  match (vars, tail) with
  | [], None -> "[]"
  | [], Some u -> u
  | vs, None -> "[" ^ String.concat ", " vs ^ "]"
  | vs, Some u -> "[" ^ String.concat ", " vs ^ " | " ^ u ^ "]"

(* The builtin methods whose answers carry a claim of their own — a
   fresh key the runtime minted for the answer, or a row claim
   transferred out (the pops, the exchange). Methods answering a stored
   value (read, get, load — borrows) and methods answering the receiver
   (the pushes, set, remove) stay off the list: pooling those would
   release a claim nobody took. Under-listing only leaks, over-listing
   corrupts. *)
let pooled_method_answers =
  [
    "append";
    "sort";
    "to_array";
    "keys";
    "values";
    "pop_front";
    "pop_back";
    "exchange";
    "chars";
    "split";
    "to_bytes";
  ]

(* Is [v], or a name it wore further out (see env.renames), in [names]?
   A list minted outside a continuation speaks that outer space. *)
let rec reaches env (names : string list) (v : string) : bool =
  List.mem v names
  ||
  match List.find_opt (fun (_, inner) -> inner = v) env.renames with
  | Some (outer, _) -> reaches env names outer
  | None -> false

(* Release every claim the frame gained since [mark], then answer
   [next] — the leaf exits (a loop's thread case, a break's jump): the
   releases precede the call or tuple the leaf answers with. *)
let release_gained env (mark : string list) (next : string) : unit =
  let gained = List.filter (fun v -> not (reaches env mark v)) env.owned in
  List.iter
    (fun v -> put env (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v))
    gained;
  put env next;
  env.owned <- mark

(* An arm's scope end: the body's value is captured first, the claims
   the arm gained release around it, and the value answers last — the
   only order the case arm's single-expression shape takes. *)
(* An arm's scope end, as an exit: the claims the arm gained release
   at the chain's deepest tail — the one point where every arm binding
   is still in scope (a wrap around the captured text would name them
   outside their lets). Composes with the enclosing exit, so a def's
   frame_exit sees the arm's releases already settled and the arm's
   own releases see the frame's bindings still standing. *)
let release_gained_exit env (mark : string list) :
    ((unit -> unit) -> unit) -> (unit -> unit) -> unit =
 fun outer inner ->
  let before = Buffer.length env.buf in
  inner ();
  let text = Buffer.sub env.buf before (Buffer.length env.buf - before) in
  Buffer.truncate env.buf before;
  let gained = List.filter (fun v -> not (reaches env mark v)) env.owned in
  env.owned <- mark;
  match gained with
  | [] -> outer (fun () -> put env text)
  | _ ->
      let bv = fresh_var env "__armv" in
      let releases =
        gained
        |> List.map (fun v ->
            Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v)
        |> String.concat ""
      in
      outer (fun () ->
          put env ("let <" ^ bv ^ "> =\n" ^ text ^ "\nin " ^ releases ^ " " ^ bv))

(* The frame exit protocol, emitted at the body chain's tail — the one
   point where every frame binding is still in scope (a Core Erlang
   `try Exp of` arm cannot name variables bound in Exp, so the
   protocol cannot live in the wrapper): the tail's value binds, the
   answer's own claim is taken before anything drops (the answer may
   be a value the frame holds), the pool drains, the frame's claims
   release, and the value answers — the wrapper's arm passes it
   through. A raise skips the whole protocol (the claims ride the dead
   frame — the documented leak direction); a `return` ran the same
   protocol at its own site before the throw, and a helper frame (loop,
   continuation, receive gate) releases the enclosing frame's
   untransferred claims from its unwind list first. *)
let frame_exit ?(void = false) env (inner : unit -> unit) : unit =
  let owned = env.owned in
  let before = Buffer.length env.buf in
  inner ();
  let text = Buffer.sub env.buf before (Buffer.length env.buf - before) in
  Buffer.truncate env.buf before;
  let rv = fresh_var env "__framerv" in
  let releases =
    owned
    |> List.map (fun v -> Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v)
    |> String.concat ""
  in
  if void then
    put env
      (Printf.sprintf
         "let <%s> =\n%s\nin do apply 'emo_answer_retain'/1 ('ok') %s%s'ok'" rv
         text env.drain_txt releases)
  else
    put env
      (Printf.sprintf
         "let <%s> =\n%s\nin do apply 'emo_answer_retain'/1 (%s) %s%s%s" rv text
         rv env.drain_txt releases rv)

(* 'emo_inst_str'/1 over a whole program: every instance renders as its
   structure dump, the interpreter's rule; a class's own `to_string`
   answers only an explicit call. The display name and the field names
   ride into the dump as literals. The caller — emo_to_str's tuple arm —
   has already established the instance shape. *)
let inst_str_source (program : Emo_ir.program) : string =
  let arms =
    String.concat ""
      (List.map
         (fun (c : Emo_ir.class_) ->
           let body =
             Printf.sprintf "apply 'emo_inst_dump'/3 (%s, [%s], _v)"
               (binary_lit (entry_bare c.Emo_ir.cdisplay))
               (String.concat ", " (List.map binary_lit (class_fields c)))
           in
           Printf.sprintf "\t\t<%s> when 'true' ->\n\t\t    %s\n"
             (atom c.Emo_ir.cname) body)
         program.Emo_ir.pclasses)
  in
  Printf.sprintf
    "'emo_inst_str'/1 =\n\
    \    fun (_v) ->\n\
    \  case call 'erlang':'element'(2, _v) of\n\
     %s    <_c> when 'true' ->\n\
    \      call 'erlang':'error'({'emo_no_inst', _c})\n\
    \  end\n"
    arms

(* The names a pattern binds, in order — the receive's unpack lets run
   over them at the branch body's door, and the capture walk's `bound`
   set takes them at the branch. *)
let rec pattern_bound_names (p : Emo_ast.pattern) : string list =
  match p.Emo_ast.pattern_desc with
  | Emo_ast.Wildcard | Emo_ast.Pattern_literal _ | Emo_ast.Enum_member _
  | Emo_ast.Enum_member_shorthand _ ->
      []
  | Emo_ast.Pattern_binding name -> [ name ]
  | Emo_ast.Tuple_pattern ps -> List.concat_map pattern_bound_names ps

(* ---- Captures ----

   The free names of a closure body, and the union of them over every
   closure literal in a body: the walk that decides which `var`
   bindings become cells (a BEAM fun captures its enclosing variables
   by value, so a `var` a closure reads or writes must live in the
   shared rows for the binding and the closure to see one value). *)

(* The free names of one closure body: everything it references but
   does not bind itself, in reference order. An assignment's target is
   a reference like a read: the closure's write lands in the defining
   scope's binding (a cell), it binds nothing. A nested closure's own
   references descend into the same walk — its parameters are its
   own, but its outer reads are this closure's captures too. *)
let rec closure_free_names (cparams : (string * Emo_check.t) list)
    (body : Emo_ir.stmt list) : string list =
  let referenced = ref [] in
  let add n =
    if not (List.mem n !referenced) then referenced := n :: !referenced
  in
  let bound = ref (List.map fst cparams) in
  let rec ex (e : Emo_ir.expr) =
    match e.Emo_ir.desc with
    | Var n -> add n
    | Check_arg { arg; _ } -> ex arg
    | Unary (_, x) -> ex x
    | List_new x -> ex x
    | Builder_new | Void_value -> ()
    | Binary (_, l, r) ->
        ex l;
        ex r
    | Cond { c; t; e } ->
        ex c;
        ex t;
        ex e
    | Interpolate es -> List.iter ex es
    | Tuple es | Array_lit es -> List.iter ex es
    | Map_lit pairs -> List.iter ex pairs
    | Index (b, i) ->
        ex b;
        ex i
    | Field_read { obj; _ } -> ex obj
    | Call { args; _ } -> List.iter ex args
    | Call_value { f; args } ->
        ex f;
        List.iter ex args
    | Method { self_; args; _ } ->
        ex self_;
        List.iter ex args
    | Builtin { args; _ } | Runtime_impl { args; _ } -> List.iter ex args
    | Box_new x | Atomic_new x | Bytes_new x -> ex x
    | Make_exception { message; data } ->
        ex message;
        Option.iter ex data
    | Do_spawn { args; _ } -> List.iter ex args
    | Spawn_value { f; args } ->
        ex f;
        List.iter ex args
    | Closure { cbody; _ } -> List.iter st cbody
    | Make_enum _ -> ()
    | Const _ | Type_ref _ | Global _ | Global_var _ -> ()
  and st (s : Emo_ir.stmt) =
    match s with
    | Effect e -> ex e
    | Let { name; init; _ } ->
        ex init;
        bound := name :: !bound
    | Assign_var { name; value } ->
        add name;
        ex value
    | Set_global_var { value; _ } -> ex value
    | Set_field { self_; value; _ } ->
        ex self_;
        ex value
    | Assign_index { target; index; value } ->
        ex target;
        ex index;
        ex value
    | If { cond; then_; else_ } ->
        ex cond;
        List.iter st then_;
        List.iter st else_
    | Case { scrutinee; branches } ->
        ex scrutinee;
        List.iter
          (fun (b : Emo_ir.branch) ->
            Option.iter ex b.Emo_ir.guard;
            List.iter
              (fun n -> bound := n :: !bound)
              (pattern_bound_names b.Emo_ir.pattern);
            List.iter st b.Emo_ir.body)
          branches
    | Receive { branches } ->
        List.iter
          (fun (b : Emo_ir.branch) ->
            Option.iter ex b.Emo_ir.guard;
            List.iter
              (fun n -> bound := n :: !bound)
              (pattern_bound_names b.Emo_ir.pattern);
            List.iter st b.Emo_ir.body)
          branches
    | Send { target; message } ->
        ex target;
        ex message
    | Raise v -> ex v
    | Return_stmt e -> ex e
    | While { cond; body; _ } ->
        ex cond;
        List.iter st body
    | For { init; cond; post; body; _ } ->
        ex cond;
        List.iter st [ init; post ];
        List.iter st body
    | Check_params _ | Break | Continue -> ()
  in
  List.iter st body;
  let names = ref [] in
  List.iter
    (fun n ->
      if (not (List.mem n !bound)) && not (List.mem n !names) then
        names := n :: !names)
    !referenced;
  !names

(* The names every closure literal in [body] — at any depth — takes
   free: the pre-pass that decides which `var` bindings become cells.
   A name no binding of this body owns simply never matches a binding
   site here; the deeper body's own emission runs the same pass over
   its own statements and catches its own. *)
and captured_names (body : Emo_ir.stmt list) : string list =
  let acc = ref [] in
  let add n = if not (List.mem n !acc) then acc := n :: !acc in
  let rec ex (e : Emo_ir.expr) =
    match e.Emo_ir.desc with
    | Closure { cparams; cbody } ->
        List.iter add (closure_free_names cparams cbody);
        List.iter st cbody
    | Check_arg { arg; _ } -> ex arg
    | Unary (_, x) -> ex x
    | List_new x -> ex x
    | Builder_new | Void_value -> ()
    | Binary (_, l, r) ->
        ex l;
        ex r
    | Cond { c; t; e } ->
        ex c;
        ex t;
        ex e
    | Interpolate es -> List.iter ex es
    | Tuple es | Array_lit es -> List.iter ex es
    | Map_lit pairs -> List.iter ex pairs
    | Index (b, i) ->
        ex b;
        ex i
    | Field_read { obj; _ } -> ex obj
    | Call { args; _ } -> List.iter ex args
    | Call_value { f; args } ->
        ex f;
        List.iter ex args
    | Method { self_; args; _ } ->
        ex self_;
        List.iter ex args
    | Builtin { args; _ } | Runtime_impl { args; _ } -> List.iter ex args
    | Box_new x | Atomic_new x | Bytes_new x -> ex x
    | Make_exception { message; data } ->
        ex message;
        Option.iter ex data
    | Do_spawn { args; _ } -> List.iter ex args
    | Spawn_value { f; args } ->
        ex f;
        List.iter ex args
    | Make_enum _ -> ()
    | Const _ | Type_ref _ | Global _ | Global_var _ | Var _ -> ()
  and st (s : Emo_ir.stmt) =
    match s with
    | Effect e -> ex e
    | Let { init; _ } -> ex init
    | Assign_var { value; _ } -> ex value
    | Set_global_var { value; _ } -> ex value
    | Set_field { self_; value; _ } ->
        ex self_;
        ex value
    | Assign_index { target; index; value } ->
        ex target;
        ex index;
        ex value
    | If { cond; then_; else_ } ->
        ex cond;
        List.iter st then_;
        List.iter st else_
    | Case { scrutinee; branches } ->
        ex scrutinee;
        List.iter
          (fun (b : Emo_ir.branch) ->
            Option.iter ex b.Emo_ir.guard;
            List.iter st b.Emo_ir.body)
          branches
    | Receive { branches } ->
        List.iter
          (fun (b : Emo_ir.branch) ->
            Option.iter ex b.Emo_ir.guard;
            List.iter st b.Emo_ir.body)
          branches
    | Send { target; message } ->
        ex target;
        ex message
    | Raise v -> ex v
    | Return_stmt e -> ex e
    | While { cond; body; _ } ->
        ex cond;
        List.iter st body
    | For { init; cond; post; body; _ } ->
        ex cond;
        List.iter st [ init; post ];
        List.iter st body
    | Check_params _ | Break | Continue -> ()
  in
  List.iter st body;
  !acc

(* ---- Expressions ---- *)

let rec expr env (x : Emo_ir.expr) : unit =
  match x.Emo_ir.desc with
  | Emo_ir.Check_arg { arg; spec } -> emit_check_param_one env arg spec
  | Const (L_int n) -> put env (Int64.to_string n)
  | Const (L_byte n) -> put env (Printf.sprintf "{'emo_byte', %d}" n)
  | Const (L_float f) -> put env (float_lit f)
  | Const (L_bool b) -> put env (if b then "'true'" else "'false'")
  | Const (L_char c) -> put env (char_lit c)
  | Const (L_string s) -> put env (binary_lit s)
  | Type_ref a -> put env ("'" ^ a ^ "'")
  | Emo_ir.Global_var g ->
      (* No Emo value is ever the bare undefined atom (bools are
         'true'/'false', instances are tagged tuples), so 'undefined'
         stays the not-yet-initialized sentinel, the const memo's own
         rule — the root body fills every slot before any read runs. *)
      put env
        ("call 'persistent_term':'get'(" ^ global_key env g ^ ", 'undefined')")
  | Var name -> (
      match List.assoc_opt name env.local_map with
      | Some v when List.mem v env.cells ->
          (* a captured var reads through its cell: the key names one
             shared row, the read answers its current value *)
          put env "apply 'emo_cell_get'/1 (";
          put env v;
          put env ")"
      | Some v -> put env v
      | None -> failwith ("beam: unbound local " ^ name ^ " in " ^ env.fname))
  | Global name -> (
      if List.mem name env.fforeigns then
        raise
          (Emo_ir.Lower_error
             (Printf.sprintf
                "the beam target does not support taking the value of the \
                 foreign definition `%s`"
                name));
      (* A first-class def: a local closure over its function. The whole
         program lowers into one BEAM module and a def is not exported,
         so `fun 'mod':'name'/a` names a function the module does not
         export — erlc accepts it, but loading leaves every function
         uncallable (`undef`), so a bare def passed as a `Block` ran
         nowhere on this target. A lambda that applies the plain local
         function is always callable. *)
      match List.assoc_opt name env.funcs with
      | Some a ->
          let vs =
            List.init a (fun _ ->
                env.fresh <- env.fresh + 1;
                Printf.sprintf "_blk%d" env.fresh)
          in
          let args = String.concat ", " vs in
          put env
            (Printf.sprintf "fun (%s) -> apply '%s'/%d (%s)" args
               (Emo_ir.sanitize_ident name)
               a args)
      | None -> failwith ("beam: unbound global " ^ name))
  | Call { func; args } -> (
      if List.mem func env.fforeigns then
        raise
          (Emo_ir.Lower_error
             (Printf.sprintf
                "the beam target does not support a call to the foreign \
                 definition `%s`"
                func));
      match List.assoc_opt func env.funcs with
      | Some a ->
          put env
            (pool_wrap_code x.Emo_ir.ety
               (capturing env (fun () ->
                    put env
                      (Printf.sprintf "apply '%s'/%d "
                         (Emo_ir.sanitize_ident func)
                         a);
                    args_list env args)))
      | None -> failwith ("beam: unbound call " ^ func))
  | Call_value { f; args } ->
      (* a closure value is a BEAM fun: apply the expression itself.
         The fun's wrapper claimed its answer for the caller; the
         claim pools here. *)
      put env
        (pool_wrap_code x.Emo_ir.ety
           (capturing env (fun () ->
                put env "apply ";
                expr env f;
                args_list env args)))
  | Closure { cparams; cbody } ->
      (* a BEAM fun takes the parameters natively, one or many; each
         binds through the local map for the body's reads. The fun's
         environment captures the enclosing scope's variables by value
         — a cell key captured here still names one shared row, which
         is the whole mechanism: the closure pins the key, not the
         value. A captured plain value takes a claim of its own at
         creation (the VM term never dies audibly, so the claim pins —
         the documented leak class); the parameters claim at entry the
         way every frame's do, and the frame's exits release them. *)
      let frees = closure_free_names cparams cbody in
      let pin_vars =
        List.filter_map
          (fun n ->
            match List.assoc_opt n env.local_map with
            | Some v when not (List.mem v env.cells) -> Some v
            | _ -> None)
          frees
      in
      List.iter
        (fun v ->
          put env (Printf.sprintf "do apply 'emo_tag_retain'/1 (%s) " v))
        pin_vars;
      let vs = List.map (fun (pname, _) -> fresh_var env pname) cparams in
      put env ("fun (" ^ String.concat ", " vs ^ ") ->\n");
      let saved = env.local_map in
      let saved_cells = env.cells in
      let saved_captured = env.captured in
      let saved_owned = env.owned in
      let saved_unwind = env.unwind in
      let saved_pool_free = env.pool_free in
      let saved_drain_txt = env.drain_txt in
      enter_pool_scope env cbody;
      env.owned <- [];
      env.unwind <- None;
      env.captured <- captured_names cbody;
      let claimed =
        List.map2
          (fun (pname, pty) v ->
            if counted_type pty then (
              let r = fresh_var env pname in
              put env
                (Printf.sprintf "let <%s> = apply 'emo_tag_retain'/1 (%s) in\n"
                   r v);
              env.owned <- r :: env.owned;
              (pname, r))
            else (pname, v))
          cparams vs
      in
      env.local_map <- claimed @ env.local_map;
      let before = Buffer.length env.buf in
      stmts env cbody ~exit:(fun inner -> frame_exit ~void:true env inner);
      let body = Buffer.sub env.buf before (Buffer.length env.buf - before) in
      Buffer.truncate env.buf before;
      put env (body_wrapper ~pool:(not env.pool_free) body);
      env.local_map <- saved;
      env.cells <- saved_cells;
      env.captured <- saved_captured;
      env.owned <- saved_owned;
      env.unwind <- saved_unwind;
      env.pool_free <- saved_pool_free;
      env.drain_txt <- saved_drain_txt
  | Interpolate items ->
      (* every part renders through to_str, then the binaries concat *)
      let rec chain = function
        | [] -> put env "#{}#"
        | [ one ] ->
            put env "apply 'emo_to_str'/1 (";
            expr env one;
            put env ")"
        | first :: rest ->
            put env "apply 'emo_strcat'/2 (apply 'emo_to_str'/1 (";
            expr env first;
            put env "), ";
            chain rest;
            put env ")"
      in
      chain items
  | Cond { c; t; e = else_ } ->
      (* Emo conditions are Bool values: the atoms 'true'/'false' *)
      put env "case ";
      expr env c;
      put env " of\n  <'true'> when 'true' ->\n";
      expr env t;
      put env "\n  <'false'> when 'true' ->\n";
      expr env else_;
      put env "\nend"
  | Binary (((Emo_ast.And | Emo_ast.Or) as op), l, r) ->
      (* the other targets short-circuit these, so beam does too —
         Core Erlang has no `andalso` call, only the operator, and the
         operator is not a Core form; a case gives the same shape.
         Each side the run actually evaluates goes through the checked
         call first: a value that is not a Bool meets the
         interpreter's own sentence, the operator's words over the one
         kind it met — the unchecked case answered `false` for any
         non-Bool left before. *)
      let lcode = expr_block env l in
      let rcode = expr_block env r in
      let op_lit = binary_lit (if op = Emo_ast.And then "&&" else "||") in
      let check code =
        Printf.sprintf "apply 'emo_bool_checked'/2 (%s, %s)" code op_lit
      in
      if op = Emo_ast.And then
        put env
          (Printf.sprintf
             "case %s of\n\
              \t  <'false'> when 'true' ->\n\
             \    'false'\n\
              \t  <_other> when 'true' ->\n\
             \    %s\n\
              \tend"
             (check lcode) (check rcode))
      else
        put env
          (Printf.sprintf
             "case %s of\n\
              \t  <'true'> when 'true' ->\n\
             \    'true'\n\
              \t  <_other> when 'true' ->\n\
             \    %s\n\
              \tend"
             (check lcode) (check rcode))
  | Binary (op, l, r) ->
      (* Int64 is the target's own 64-bit wrapping integer — every
         integer operator already masks at 64 bits — so only Byte needs
         its own path, wrapping at 256. Every operator reaches its kind
         dispatch through its door (op_refusal_source), which names it
         when a mixed pair refuses. *)
      let name =
        match (op, x.Emo_ir.ety) with
        | Emo_ast.Add, Emo_check.Byte -> "byte_add"
        | Emo_ast.Sub, Emo_check.Byte -> "byte_sub"
        | Emo_ast.Mul, Emo_check.Byte -> "byte_mul"
        | Emo_ast.Shl, Emo_check.Byte -> "byte_shl"
        | _ -> (
            match op with
            | Emo_ast.Add -> "add"
            | Emo_ast.Sub -> "sub"
            | Emo_ast.Mul -> "mul"
            | Emo_ast.Div -> "div"
            | Emo_ast.Mod -> "mod"
            | Emo_ast.Lt -> "lt"
            | Emo_ast.Le -> "le"
            | Emo_ast.Gt -> "gt"
            | Emo_ast.Ge -> "ge"
            | Emo_ast.Eq -> "eq"
            | Emo_ast.Ne -> "ne"
            | Emo_ast.Bit_and -> "band"
            | Emo_ast.Bit_or -> "bor"
            | Emo_ast.Bit_xor -> "bxor"
            | Emo_ast.Shl -> "shl"
            | Emo_ast.Shr -> "shr"
            (* the logical operators lower through the case above *)
            | Emo_ast.And | Emo_ast.Or -> assert false)
      in
      (* `==`/`!=` are total — no kind ever refuses — so they alone go
         straight to their dispatch *)
      put env
        (Printf.sprintf "apply 'emo_%s%s'/2 "
           (if name = "eq" || name = "ne" then "" else "op_")
           name);
      args_list env [ l; r ]
  | Unary (Emo_ast.Neg, x) ->
      put env "apply 'emo_op_neg'/1 ";
      args_list env [ x ]
  | Unary (Emo_ast.Not, x) ->
      put env "apply 'emo_op_not'/1 ";
      args_list env [ x ]
  | Unary (Emo_ast.Bit_not, x) ->
      put env
        (if x.Emo_ir.ety = Emo_check.Byte then "apply 'emo_op_byte_bnot'/1 "
         else "apply 'emo_op_bnot'/1 ");
      args_list env [ x ]
  | Tuple es ->
      (* the tuple's tagged elements take their own claims — a VM term
         has no death hook, so a claim that rides into a tuple pins for
         as long as the term lives (the documented beam pin class, the
         one place the c target reclaims and this one does not) *)
      put env "{";
      List.iteri
        (fun i e ->
          if i > 0 then put env ", ";
          put env
            (retain_wrap_code x.Emo_ir.ety
               (capturing env (fun () -> expr env e))))
        es;
      put env "}"
  | Array_lit es ->
      (* the array is the {'emo_array', Key} tag over per-element rows
         in the root-owned ETS table: the element read is one
         lookup_element (the 19-minute lists:nth walk's fix, and the
         whole-row copy that would have re-created it), the store
         replaces one row, and the alias rule falls out of the shared
         rows — the interp's spawn-argument alias. The literal hands
         the runtime a plain list; the walk lays the rows. The birth's
         claim rides the statement pool. *)
      put env
        (pool_wrap_code x.Emo_ir.ety
           (capturing env (fun () ->
                put env "apply 'emo_array_lit'/1 ([";
                List.iteri
                  (fun i e ->
                    if i > 0 then put env ", ";
                    expr env e)
                  es;
                put env "])")))
  | Map_lit pairs ->
      (* the pairs lower as Erlang 2-tuples in the literal's order —
         the insertion order emo_map_new records *)
      put env
        (pool_wrap_code x.Emo_ir.ety
           (capturing env (fun () ->
                put env "apply 'emo_map_new'/1 ([";
                List.iteri
                  (fun i e ->
                    if i > 0 then put env ", ";
                    expr env e)
                  pairs;
                put env "])")))
  | Index (b, i) -> (
      (* a tuple is an Erlang tuple and answers element/2; an array is
         the {'emo_array', Inner} tag and answers element/2 on the
         inner tuple — one constant-time read where the old list
         answered lists:nth with a walk per read; a value whose static
         type is dynamic — an element of an array that started out as
         a bare `[]` — asks the runtime which it is *)
      match b.Emo_ir.ety with
      | Emo_check.TupleType _ ->
          put env "call 'erlang':'element'(call 'erlang':'+'(1, ";
          expr env i;
          put env "), ";
          expr env b;
          put env ")"
      | Emo_check.ArrayType _ ->
          put env "apply 'emo_array_elem'/2 (";
          expr env b;
          put env ", ";
          expr env i;
          put env ")"
      | _ ->
          put env "apply 'emo_index'/2 (";
          expr env b;
          put env ", ";
          expr env i;
          put env ")")
  | Field_read { obj; name } -> (
      (* a module reference: the alias's runtime value is never used —
         qualified calls resolve statically — so the qualified path as
         a binary stands in (the TypeScript target's inert value) *)
      match obj.Emo_ir.desc with
      | Emo_ir.Type_ref m -> put env (binary_lit (m ^ "__" ^ name))
      | _ -> (
          let known_class =
            match obj.Emo_ir.ety with
            | Emo_check.ClassType (c, _) -> (
                match mangled_of_display env.classes c with
                | Some cname -> Some cname
                | None -> (
                    (* The span type table keys on span start, so
                       `self.x` and the chain it opens share a start
                       and the receiver's type is lost; inside a class
                       member, self is the class. Any other open
                       receiver takes the runtime field walk — it was
                       read at self's class index here whatever it was,
                       another class's field or a build error *)
                    match (env.current_class, obj.Emo_ir.desc) with
                    | Some c, Emo_ir.Var "self" -> Some c
                    | _ -> None))
            | _ -> (
                match (env.current_class, obj.Emo_ir.desc) with
                | Some c, Emo_ir.Var "self" -> Some c
                | _ -> None)
          in
          match known_class with
          | Some class_name -> (
              match List.assoc_opt class_name env.class_field with
              | Some fields -> (
                  match List.assoc_opt name fields with
                  | Some fidx ->
                      put env
                        (Printf.sprintf "call 'erlang':'element'(%d, " (fidx + 3));
                      expr env obj;
                      put env ")"
                  | None ->
                      failwith ("beam: unknown field " ^ class_name ^ "." ^ name)
                  )
              | None -> failwith ("beam: unknown class " ^ class_name))
          | None -> gradual_field_read env obj name))
  | Make_enum { enum_name; member } ->
      put env
        (Printf.sprintf "{'emo_enum', %s, %s}" (atom enum_name) (atom member))
  | Box_new v ->
      (* the cell key lives in the root's shared cells table: a spawn's
         argument shares the Box (the interpreter's identity), a send
         packs the value and the receiver parks a fresh key. The birth
         claims one count for the key and one claim for the payload,
         and the claim rides the statement pool like every birth's. *)
      put env "apply 'emo_pool_add'/1 (apply 'emo_box_new'/1 (";
      expr env v;
      put env "))"
  | Atomic_new v ->
      put env "apply 'emo_atomic_new'/1 ";
      args_list env [ v ]
  | Bytes_new v ->
      put env
        (pool_wrap_code x.Emo_ir.ety
           (capturing env (fun () ->
                put env "apply 'emo_bytes_new'/1 ";
                args_list env [ v ])))
  | List_new v ->
      put env
        (pool_wrap_code x.Emo_ir.ety
           (capturing env (fun () ->
                put env "apply 'emo_list_new'/1 ";
                args_list env [ v ])))
  | Builder_new ->
      put env (pool_wrap_code x.Emo_ir.ety "apply 'emo_builder_new'/0 ()")
  | Void_value -> put env "'ok'"
  | Method { self_; name; args } ->
      method_call env ~ety:x.Emo_ir.ety self_ name args
  | Do_spawn { func; args } -> (
      (* the arguments evaluate in the spawner; the fun closes over
         them lexically. The wrapper turns a `halt` into a clean
         process end. *)
      if List.mem func env.fforeigns then
        raise
          (Emo_ir.Lower_error
             (Printf.sprintf
                "the beam target does not support a call to the foreign \
                 definition `%s`"
                func));
      match List.assoc_opt func env.funcs with
      | Some a ->
          let arg_locals = List.map (fun _ -> fresh_var env "_spawnarg") args in
          List.iter2
            (fun arg l ->
              put env ("let <" ^ l ^ "> =\n");
              (* the fun's environment is the crossing, and the cell
                 keys cross it by reference — the child's calls hit the
                 same ETS rows, the spawn-arg alias the interpreter's
                 own spawn has. (A send copies instead: emo_msg_pack
                 rides the send, the receiver re-registering the
                 contents under fresh keys.) The binding claims its
                 value; the crossing pins one more claim on it below,
                 the child's fun env has no death hook to release
                 through. The binding's own claim releases at the
                 spawn expression's tail. *)
              put env (retain_wrap_code arg.Emo_ir.ety (expr_block env arg));
              put env "\nin ")
            args arg_locals;
          List.iter
            (fun l ->
              put env (Printf.sprintf "do apply 'emo_tag_retain'/1 (%s) " l))
            arg_locals;
          spawn_registered env ~drop:arg_locals
            (Printf.sprintf "apply '%s'/%d (%s)"
               (Emo_ir.sanitize_ident func)
               a
               (String.concat ", " arg_locals))
      | None -> failwith ("beam: unbound spawn " ^ func))
  | Spawn_value { f; args } ->
      let arg_locals = List.map (fun _ -> fresh_var env "_spawnarg") args in
      List.iter2
        (fun arg l ->
          put env ("let <" ^ l ^ "> =\n");
          put env (retain_wrap_code arg.Emo_ir.ety (expr_block env arg));
          put env "\nin ")
        args arg_locals;
      List.iter
        (fun l ->
          put env (Printf.sprintf "do apply 'emo_tag_retain'/1 (%s) " l))
        arg_locals;
      let f_code = expr_block env f in
      spawn_registered env ~drop:arg_locals
        (Printf.sprintf "apply %s (%s)" f_code (String.concat ", " arg_locals))
  | Builtin { name; args } -> builtin env name args
  | Runtime_impl { name = "rand_bytes"; args = [ n ] } ->
      (* the rand package's entropy source: crypto:strong_rand_bytes
         answers a binary, parked under a fresh ref the way
         emo_bytes_new parks its own — the Bytes shape — and the
         answer rides the (R.ok, …) pair; a negative count is the
         package's own raise, upstream *)
      put env
        "let <_rand_k> = apply 'emo_rc_new'/0 () in do apply \
         'emo_bytes_install'/2 (_rand_k, call 'crypto':'strong_rand_bytes'(";
      expr env n;
      put env ")) { {'emo_enum', 'R', 'ok'}, {'emo_bytes', _rand_k} }"
  | Runtime_impl { name = "time_now_ms"; args = [] } ->
      (* the wall clock: the BEAM's own, UTC epoch milliseconds, the
         reading every other target answers *)
      put env "call 'os':'system_time'('millisecond')"
  | Runtime_impl { name = "time_mono_ns"; args = [] } ->
      (* the monotonic clock, nanoseconds: the BEAM's own *)
      put env "call 'erlang':'monotonic_time'('nanosecond')"
  | Runtime_impl { name = "time_sleep_ms"; args = [ ms ] } ->
      (* the sleep park: timer:sleep blocks the Erlang process, yielding
         to its peers exactly the way a park does *)
      put env "call 'timer':'sleep'(";
      expr env ms;
      put env ")"
  | Runtime_impl { name; _ } ->
      raise
        (Emo_ir.Lower_error
           ("beam: the runtime implementation `" ^ name
          ^ "` is not available yet (T18.1)"))
  | Make_exception { message; data } ->
      (* Exception.new's object is its message, and the construction
         never returns — the throw happens right here, so a Raise
         wrapping this never reaches its own wrapper. The data, when
         present, lowers like any expression — a Map literal goes
         through emo_map_new — and rides the throw tuple. *)
      put env "call 'erlang':'throw'({'emo_raise', ";
      expr env message;
      Option.iter
        (fun d ->
          put env ", ";
          expr env d)
        data;
      put env "})"

and method_call env ~ety self_ name args =
  (* Instances answer their own methods first, whatever the name — the
     interpreter's rule. A receiver whose class the static type names
     calls its method directly; a receiver the type left open (Unknown,
     an interface) dispatches at run time over the classes carrying the
     name, with the builtin arm as the fallback; a receiver the type
     settled as a builtin shape never reaches the chain. A class
     method's wrapper claims its answer for the caller, so those arms
     pool; the builtin fallback pools only for the names whose runtime
     answers a claim of their own. *)
  let mangled = Emo_ir.sanitize_ident name in
  let arity = List.length args in
  let matches =
    List.filter_map
      (fun (c : Emo_ir.class_) ->
        if
          List.exists
            (fun (m : Emo_ir.func) ->
              String.equal (member_name c m) mangled
              && List.length m.Emo_ir.fparams - 1 = arity)
            c.Emo_ir.cmethods
        then Some c.Emo_ir.cname
        else None)
      env.classes
  in
  let recv_class =
    match self_.Emo_ir.ety with
    | Emo_check.ClassType (c, _) -> mangled_of_display env.classes c
    | _ -> None
  in
  let open_receiver =
    match self_.Emo_ir.ety with
    | Emo_check.Unknown | Emo_check.ClassType _ | Emo_check.InterfaceType _ ->
        true
    | _ -> false
  in
  match
    ( recv_class,
      matches,
      List.mem (name, arity) unguarded_builtin_arms,
      open_receiver )
  with
  | Some c, _, _, _ when List.mem c matches ->
      put env
        (pool_wrap_code ety
           (capturing env (fun () ->
                put env
                  (Printf.sprintf "apply '%s'/%d "
                     (Emo_ir.sanitize_ident (c ^ "__" ^ mangled))
                     (arity + 1));
                args_list env (self_ :: args))))
  | None, _ :: _, true, true ->
      (* the run-time chain: each class carrying the name tests the
         receiver and calls its method; the builtin arm answers
         otherwise. The receiver is bound once — the tests must not
         re-run a side-effecting receiver — while the args ride inside
         each arm, exactly one of which runs. *)
      let recv = fresh_var env "__inst_recv" in
      (* The dispatch's binding answers under its own fresh name too —
         the default arm below names it directly, and `expr` resolves
         locals through this map. *)
      env.local_map <- (recv, recv) :: env.local_map;
      put env ("let <" ^ recv ^ "> =\n");
      expr env self_;
      put env ("\nin case " ^ recv ^ " of\n");
      List.iter
        (fun cname ->
          put env
            (Printf.sprintf "  <%s> when 'true' ->\n    "
               (instance_pattern env.classes cname));
          put env
            (pool_wrap_code ety
               (capturing env (fun () ->
                    put env
                      (Printf.sprintf "apply '%s'/%d ("
                         (Emo_ir.sanitize_ident (cname ^ "__" ^ mangled))
                         (arity + 1));
                    put env recv;
                    List.iter
                      (fun a ->
                        put env ", ";
                        expr env a)
                      args;
                    put env ")")));
          put env "\n")
        matches;
      put env "  <_> when 'true' ->\n    ";
      (* The dispatch's own fresh name, not the `"__inst_recv"` literal:
         the literal rides `local_map`, which a nested dispatch's
         `fresh_var` overwrites — a chain two deep then answers the
         builtin arm with the inner binding, out of scope, and erlc
         refuses the module on an unbound variable. *)
      let via_local = { self_ with Emo_ir.desc = Emo_ir.Var recv } in
      put env
        (capturing env (fun () ->
             if List.mem name pooled_method_answers then
               put env
                 (pool_wrap_code ety
                    (capturing env (fun () ->
                         builtin_method_call env via_local name args)))
             else builtin_method_call env via_local name args));
      put env "\nend"
  | _ ->
      if List.mem name pooled_method_answers then
        put env
          (pool_wrap_code ety
             (capturing env (fun () -> builtin_method_call env self_ name args)))
      else builtin_method_call env self_ name args

and builtin_method_call env self_ name args =
  let mangled = Emo_ir.sanitize_ident name in
  (* the Bytes method names are unambiguous, so dispatch goes by name;
     length and to_string serve several types and split at runtime on
     the {'emo_bytes', Key} tag *)
  let bytes_only arity fname =
    put env (Printf.sprintf "apply '%s'/%d " fname arity);
    args_list env (self_ :: args)
  in
  match (name, args) with
  | "get", [ i ] ->
      (* `get` names the Bytes accessor, the Builder accessor, Map's
         lookup, and a class method (the format packages' object types,
         say). The interpreter checks the receiver's class first, so
         dispatch at runtime: a Bytes, Builder, or Map receiver takes
         its builtin and every instance takes its class's method. When
         no class defines `get`, the builtins are the whole call. *)
      let candidates =
        List.filter_map
          (fun (c : Emo_ir.class_) ->
            if
              List.exists
                (fun (m : Emo_ir.func) ->
                  String.equal (member_name c m) mangled
                  && List.length m.Emo_ir.fparams - 1 = 1)
                c.Emo_ir.cmethods
            then Some c.Emo_ir.cname
            else None)
          env.classes
      in
      let recv = fresh_var env "__recv" in
      put env ("let <" ^ recv ^ "> =\n");
      expr env self_;
      put env ("\nin case " ^ recv ^ " of\n");
      List.iter
        (fun cname ->
          put env
            (Printf.sprintf "  <%s> when 'true' ->\n    apply '%s'/2 ("
               (instance_pattern env.classes cname)
               (Emo_ir.sanitize_ident (cname ^ "__" ^ mangled)));
          put env recv;
          put env ", ";
          expr env i;
          put env ")\n")
        candidates;
      put env
        (Printf.sprintf
           "  <{'emo_builder', _k}> when 'true' ->\n\
           \    apply 'emo_builder_get'/2 (%s, "
           recv);
      expr env i;
      put env ")\n";
      put env
        (Printf.sprintf
           "  <{'emo_map', _k}> when 'true' ->\n    apply 'emo_map_get'/2 (%s, "
           recv);
      expr env i;
      put env ")\n";
      put env "  <_> when 'true' ->\n    apply 'emo_bytes_get'/2 (";
      put env recv;
      put env ", ";
      expr env i;
      put env ")\nend"
  | "set", [ k; v ] ->
      (* `set` names both the Bytes writer and Map's insert; the tag
         picks at run time *)
      let recv = fresh_var env "__recv" in
      put env ("let <" ^ recv ^ "> =\n");
      expr env self_;
      put env ("\nin case " ^ recv ^ " of\n");
      put env
        "  <{'emo_bytes', _k}> when 'true' ->\n    apply 'emo_bytes_set'/3 (";
      put env recv;
      put env ", ";
      expr env k;
      put env ", ";
      expr env v;
      put env ")\n";
      put env "  <{'emo_map', _k}> when 'true' ->\n    apply 'emo_map_set'/3 (";
      put env recv;
      put env ", ";
      expr env k;
      put env ", ";
      expr env v;
      put env ")\nend"
  | "get_u16_le", [ _ ] -> bytes_only 2 "emo_bytes_u16_get"
  | "get_u32_le", [ _ ] -> bytes_only 2 "emo_bytes_u32_get"
  | "get_u64_le", [ _ ] -> bytes_only 2 "emo_bytes_u64_get"
  | "set_u16_le", [ _; _ ] -> bytes_only 3 "emo_bytes_u16_set"
  | "set_u32_le", [ _; _ ] -> bytes_only 3 "emo_bytes_u32_set"
  | "set_u64_le", [ _; _ ] -> bytes_only 3 "emo_bytes_u64_set"
  | "to_bytes", [] -> bytes_only 1 "emo_str_to_bytes"
  | "to_hex", [] -> bytes_only 1 "emo_bytes_to_hex"
  | "push_front", [ _ ] -> bytes_only 2 "emo_list_push_front"
  | "push_back", [ _ ] -> bytes_only 2 "emo_list_push_back"
  | "pop_front", [] -> bytes_only 1 "emo_list_pop_front"
  | "pop_back", [] -> bytes_only 1 "emo_list_pop_back"
  | "has", [ _ ] -> bytes_only 2 "emo_map_has"
  | "remove", [ _ ] -> bytes_only 2 "emo_map_remove"
  | "keys", [] -> bytes_only 1 "emo_map_keys"
  | "values", [] -> bytes_only 1 "emo_map_values"
  | "push", [ _ ] -> bytes_only 2 "emo_builder_push"
  | "to_array", [] ->
      (* A List and an ArrayBuilder share the spelling; the receiver's tag
         picks the copy, each through emo_array_lit over its elements. *)
      let recv = fresh_var env "__recv" in
      put env ("let <" ^ recv ^ "> =\n");
      expr env self_;
      put env ("\nin case " ^ recv ^ " of\n");
      put env
        (Printf.sprintf
           "  <{'emo_builder', _k}> when 'true' ->\n\
           \    apply 'emo_builder_to_array'/1 (%s)\n"
           recv);
      put env
        (Printf.sprintf
           "  <{'emo_list', _k}> when 'true' ->\n\
           \    apply 'emo_list_to_array'/1 (%s)\n"
           recv);
      put env
        (Printf.sprintf
           "  <_> when 'true' ->\n    apply 'emo_no_method'/2 (%s, %s)\nend"
           recv (binary_lit "to_array"))
  | "length", [] ->
      (* Instances answer their own `length` first — the interpreter's
         rule; the builtin length answers only when no class carries the
         name. The receiver is bound once, so a chained, side-effecting
         receiver is not re-evaluated. *)
      let recv = fresh_var env "__recv" in
      put env ("let <" ^ recv ^ "> =\n");
      expr env self_;
      put env ("\nin case " ^ recv ^ " of\n");
      let method_arms =
        List.filter_map
          (fun (c : Emo_ir.class_) ->
            if
              List.exists
                (fun (m : Emo_ir.func) ->
                  String.equal (member_name c m) "length"
                  && List.length m.Emo_ir.fparams - 1 = 0)
                c.Emo_ir.cmethods
            then
              Some
                (Printf.sprintf "  <%s> when 'true' ->\n    apply '%s'/1 (%s)\n"
                   (instance_pattern env.classes c.Emo_ir.cname)
                   (Emo_ir.sanitize_ident (c.Emo_ir.cname ^ "__length"))
                   recv)
            else None)
          env.classes
      in
      put env (String.concat "" method_arms);
      put env
        (Printf.sprintf
           "  <{'emo_bytes', _k}> when 'true' ->\n\
           \    apply 'emo_bytes_len'/1 (%s)\n"
           recv);
      put env
        (Printf.sprintf
           "  <{'emo_list', _k}> when 'true' ->\n\
           \    apply 'emo_list_len'/1 (%s)\n"
           recv);
      put env
        (Printf.sprintf
           "  <{'emo_map', _k}> when 'true' ->\n\
           \    apply 'emo_map_length'/1 (%s)\n"
           recv);
      put env
        (Printf.sprintf
           "  <{'emo_builder', _k}> when 'true' ->\n\
           \    apply 'emo_builder_len'/1 (%s)\n"
           recv);
      put env
        (Printf.sprintf
           "  <{'emo_array', _k}> when 'true' ->\n\
           \    apply 'emo_array_len'/1 (%s)\n"
           recv);
      put env
        "  <_str> when call 'erlang':'is_binary'(_str) ->\n\
        \    call 'erlang':'byte_size'(_str)\n";
      put env
        "  <_tup> when call 'erlang':'is_tuple'(_tup) ->\n\
        \    call 'erlang':'tuple_size'(_tup)\n";
      put env
        (Printf.sprintf
           "  <_> when 'true' ->\n    call 'erlang':'length'(%s)\nend" recv)
  | "to_string", [] ->
      (* Instances answer their own `to_string` first — the interpreter's
         rule; the builtin conversion answers only when no class carries
         the name. The receiver is bound once, so a chained,
         side-effecting receiver is not re-evaluated. *)
      let recv = fresh_var env "__recv" in
      put env ("let <" ^ recv ^ "> =\n");
      expr env self_;
      put env ("\nin case " ^ recv ^ " of\n");
      let method_arms =
        List.filter_map
          (fun (c : Emo_ir.class_) ->
            if
              List.exists
                (fun (m : Emo_ir.func) ->
                  String.equal (member_name c m) "to_string"
                  && List.length m.Emo_ir.fparams - 1 = 0)
                c.Emo_ir.cmethods
            then
              Some
                (Printf.sprintf "  <%s> when 'true' ->\n    apply '%s'/1 (%s)\n"
                   (instance_pattern env.classes c.Emo_ir.cname)
                   (Emo_ir.sanitize_ident (c.Emo_ir.cname ^ "__to_string"))
                   recv)
            else None)
          env.classes
      in
      put env (String.concat "" method_arms);
      put env
        (Printf.sprintf
           "  <{'emo_bytes', _k}> when 'true' ->\n\
           \    apply 'emo_bytes_to_str'/1 (%s)\n"
           recv);
      put env
        (Printf.sprintf
           "  <{'emo_list', _k}> when 'true' ->\n\
           \    apply 'emo_list_to_str'/1 (%s)\n"
           recv);
      put env
        (Printf.sprintf
           "  <{'emo_map', _k}> when 'true' ->\n\
           \    apply 'emo_map_str'/1 (%s)\n"
           recv);
      put env
        (Printf.sprintf
           "  <_> when 'true' ->\n    apply 'emo_to_str'/1 (%s)\nend" recv)
  (* The fixed-width conversions. Int64 and Byte are both plain Erlang
     integers here, so `to_int64` is the identity and the static constructors
     differ only in Byte's range check. *)
  | "from_int64", [ v ] -> (
      match self_.Emo_ir.desc with
      | Emo_ir.Type_ref "Int64" -> expr env v
      | _ ->
          put env "apply 'emo_byte_from_int64'/1 ";
          args_list env [ v ])
  | "from_bits", [ v ] ->
      put env "apply 'emo_from_bits'/1 ";
      args_list env [ v ]
  | "sqrt", [] ->
      put env "apply 'emo_float_sqrt'/1 (";
      expr env self_;
      put env ")"
  | (("floor" | "ceil") as mname), [] ->
      put env (Printf.sprintf "call 'math':'%s'(" mname);
      expr env self_;
      put env ")"
  | "trunc", [] ->
      (* the BIF answers an integer; the method answers a Float64 *)
      put env "call 'erlang':'float'(call 'erlang':'trunc'(";
      expr env self_;
      put env "))"
  | "to_float64", [] ->
      put env "call 'erlang':'float'(";
      expr env self_;
      put env ")"
  | "to_int64", [] when self_.Emo_ir.ety = Emo_check.Float64 ->
      put env "call 'erlang':'trunc'(";
      expr env self_;
      put env ")"
  | "to_int64", [] when self_.Emo_ir.ety = Emo_check.Char ->
      put env "apply 'emo_char_to_int'/1 ";
      args_list env [ self_ ]
  | "to_int64", [] when self_.Emo_ir.ety = Emo_check.String ->
      put env "apply 'emo_str_to_int64'/1 ";
      args_list env [ self_ ]
  | "to_int64", [] when self_.Emo_ir.ety = Emo_check.Int64 -> expr env self_
  | "to_int64", [] when self_.Emo_ir.ety = Emo_check.Byte ->
      put env "apply 'emo_byte_to_int'/1 ";
      args_list env [ self_ ]
  | "to_int64", [] ->
      (* the static type did not settle it: the runtime tells a binary
         (parsed), a float (truncated), and an integer (kept) apart *)
      put env "apply 'emo_to_int64'/1 ";
      args_list env [ self_ ]
  | "to_byte", [] ->
      put env "apply 'emo_to_byte'/1 ";
      args_list env [ self_ ]
  | "to_bits", [] ->
      put env "apply 'emo_to_bits'/1 ";
      args_list env [ self_ ]
  | _ -> (
      match (name, args) with
      | "append", [ v ] ->
          put env "apply 'emo_array_append'/2 ";
          args_list env [ self_; v ]
      | "sort", [] ->
          put env "apply 'emo_array_sort'/1 ";
          args_list env [ self_ ]
      | "substring", [ start; len ] ->
          put env "apply 'emo_str_substring'/3 ";
          args_list env [ self_; start; len ]
      | "starts_with", [ prefix ] ->
          put env "apply 'emo_str_starts_with'/2 ";
          args_list env [ self_; prefix ]
      | "index_of", [ needle ] ->
          put env "apply 'emo_str_index_of'/2 ";
          args_list env [ self_; needle ]
      | "trim", [] ->
          put env "apply 'emo_str_trim'/1 ";
          args_list env [ self_ ]
      | "lower", [] ->
          put env "apply 'emo_str_lower'/1 ";
          args_list env [ self_ ]
      | "upper", [] ->
          put env "apply 'emo_str_upper'/1 ";
          args_list env [ self_ ]
      | "split", [ sep ] ->
          put env "apply 'emo_str_split'/2 ";
          args_list env [ self_; sep ]
      | "replace", [ needle; replacement ] ->
          put env "apply 'emo_str_replace'/3 ";
          args_list env [ self_; needle; replacement ]
      | "chars", [] ->
          put env "apply 'emo_str_chars'/1 ";
          args_list env [ self_ ]
      | "read", [] ->
          put env "apply 'emo_cell_get'/1 (";
          expr env self_;
          put env ")"
      | "replace", [ v ] ->
          put env "apply 'emo_box_replace'/2 ";
          args_list env [ self_; v ]
      | "load", [] ->
          put env "apply 'emo_atomic_load'/1 ";
          args_list env [ self_ ]
      | "store", [ v ] ->
          put env "apply 'emo_atomic_store'/2 ";
          args_list env [ self_; v ]
      | "exchange", [ v ] ->
          put env "apply 'emo_atomic_exchange'/2 ";
          args_list env [ self_; v ]
      | "compare_exchange", [ expected; fresh ] ->
          put env "apply 'emo_atomic_compare_exchange'/3 ";
          args_list env [ self_; expected; fresh ]
      | ( (("fetch_add" | "fetch_sub" | "fetch_and" | "fetch_or" | "fetch_xor")
           as mname),
          [ v ] ) ->
          put env (Printf.sprintf "apply 'emo_atomic_%s'/2 " mname);
          args_list env [ self_; v ]
      | "is", [ target ] ->
          let tname =
            match target.Emo_ir.desc with
            | Emo_ir.Type_ref n -> n
            | _ -> failwith "beam: `is` expects a type name"
          in
          let impls =
            match List.assoc_opt tname env.iface_classes with
            | Some cs -> cs
            | None -> (
                match
                  List.find_opt
                    (fun c -> String.equal c.Emo_ir.cdisplay tname)
                    env.classes
                with
                | Some c -> [ c.Emo_ir.cname ]
                | None -> [])
          in
          (* a builtin kind name answers by the receiver's own shape — the
             interp's kind compare over the encodings the emitter itself
             builds (bare integer/float/binary/ref, the atoms 'true',
             'false', 'ok', and the {'emo_*', _} tags). The instances arms
             stay ahead of the guards, the order the interp checks in. *)
          let builtin = Emo_support.builtin_value_kind tname in
          let tag_arm name arity =
            let fields =
              String.concat ", "
                (List.init arity (fun _ -> fresh_var env "__iskind"))
            in
            Printf.sprintf "  <{'%s', %s}> when 'true' ->\n    'true'\n" name
              fields
          in
          let guard_arm test =
            let v = fresh_var env "__iskind" in
            Printf.sprintf "  <%s> when call 'erlang':'%s'(%s) ->\n    'true'\n"
              v test v
          in
          let kind_arms =
            match tname with
            | "Int64" -> [ guard_arm "is_integer" ]
            | "Byte" -> [ tag_arm "emo_byte" 1 ]
            | "Float64" -> [ guard_arm "is_float" ]
            | "Bool" ->
                [
                  "  <'true'> when 'true' ->\n    'true'\n";
                  "  <'false'> when 'true' ->\n    'true'\n";
                ]
            | "Char" -> [ tag_arm "emo_char" 1 ]
            | "String" -> [ guard_arm "is_binary" ]
            | "Bytes" -> [ tag_arm "emo_bytes" 1 ]
            | "Pid" -> [ tag_arm "emo_pid" 2 ]
            (* TcpConn, TcpListener, UdpSocket: the BEAM backend builds no
               socket value, so no arm can match — the fallthrough answers
               'false', the kind compare's own answer *)
            | "Void" -> [ "  <'ok'> when 'true' ->\n    'true'\n" ]
            | "Array" -> [ tag_arm "emo_array" 1 ]
            | "Map" -> [ tag_arm "emo_map" 1 ]
            | "Box" -> [ guard_arm "is_reference" ]
            | "Atomic" ->
                [ tag_arm "emo_atomic" 1; tag_arm "emo_atomic_bytes" 1 ]
            | "List" -> [ tag_arm "emo_list" 1 ]
            | "ArrayBuilder" -> [ tag_arm "emo_builder" 1 ]
            | _ -> []
          in
          if impls <> [] || builtin then (
            put env "case ";
            expr env self_;
            put env " of\n";
            List.iter
              (fun cname ->
                put env
                  (Printf.sprintf "  <%s> when 'true' ->\n    'true'\n"
                     (instance_pattern env.classes cname)))
              impls;
            List.iter (put env) kind_arms;
            put env "  <_> when 'true' ->\n    'false'\nend")
          else
            raise (Emo_ir.Lower_error ("beam: unknown type in `is`: " ^ tname))
      | _ -> (
          (* dispatch: statically on a class-typed receiver, otherwise one
         arm per class defining the method (the runtime value is one of
         them — the checker admitted the call) *)
          let candidates =
            match self_.Emo_ir.ety with
            | Emo_check.ClassType (c, _) -> (
                match mangled_of_display env.classes c with
                | Some cname -> [ cname ]
                | None -> [])
            | _ ->
                List.filter_map
                  (fun (c : Emo_ir.class_) ->
                    if
                      List.exists
                        (fun (m : Emo_ir.func) ->
                          String.equal (member_name c m) mangled
                          && List.length m.Emo_ir.fparams - 1 = List.length args)
                        c.Emo_ir.cmethods
                    then Some c.Emo_ir.cname
                    else None)
                  env.classes
          in
          match candidates with
          | [] ->
              raise
                (Emo_ir.Lower_error
                   (Printf.sprintf "beam: method `%s` has no dispatch (in %s)"
                      name env.fname))
          | _ ->
              (* Bind the receiver once: the arms below pass it, and
                 re-emitting it would run a side-effecting receiver (a
                 chained call, say) twice. *)
              let recv = fresh_var env "__recv" in
              put env ("let <" ^ recv ^ "> =\n");
              expr env self_;
              put env ("\nin case " ^ recv ^ " of\n");
              List.iter
                (fun cname ->
                  let full = cname ^ "__" ^ mangled in
                  let arity = List.length args + 1 in
                  put env
                    (Printf.sprintf "  <%s> when 'true' ->\n    apply '%s'/%d ("
                       (instance_pattern env.classes cname)
                       (Emo_ir.sanitize_ident full)
                       arity);
                  put env recv;
                  List.iter
                    (fun a ->
                      put env ", ";
                      expr env a)
                    args;
                  put env ")\n")
                candidates;
              put env
                "  <_> when 'true' ->\n\
                \    call 'erlang':'error'({'emo_no_method', ";
              put env (atom name);
              put env "})\nend"))

(* The runtime field walk: a receiver the checker could not type — a
   mailbox binding, most often — reads its field by the value's own
   class. An instance is {'emo_inst', ClassAtom, fields…}, so one
   pattern per class names the field's own slot: a class carrying the
   field reads it, a class without it refuses the way the interpreter
   does (E3007, "`C` has no field `x`"), and anything that is not an
   instance answers the interpreter's other sentence — on this target
   both ride the runtime-error envelope the operator doors opened. The
   read used to refuse the build with an internal error (exit 125). *)
and gradual_field_read env (obj : Emo_ir.expr) (name : string) : unit =
  let recv = fresh_var env "__field_recv" in
  let refuse text =
    Printf.sprintf "call 'erlang':'error'({'emo_runtime_error', %s})"
      (binary_lit text)
  in
  put env (Printf.sprintf "let <%s> = " recv);
  expr env obj;
  put env (Printf.sprintf "\nin case %s of\n" recv);
  let field_of (c : Emo_ir.class_) =
    List.assoc_opt name
      (Option.value ~default:[] (List.assoc_opt c.Emo_ir.cname env.class_field))
  in
  List.iter
    (fun (c : Emo_ir.class_) ->
      match field_of c with
      | Some fidx ->
          put env
            (Printf.sprintf "\t  <%s> when 'true' -> _f%d\n"
               (instance_pattern env.classes c.Emo_ir.cname)
               fidx)
      | None ->
          put env
            (Printf.sprintf "\t  <%s> when 'true' -> %s\n"
               (instance_pattern env.classes c.Emo_ir.cname)
               (refuse
                  (Printf.sprintf "`%s` has no field `%s`"
                     (entry_bare c.Emo_ir.cdisplay)
                     name))))
    env.classes;
  put env
    ("\t  <_other> when 'true' -> "
    ^ refuse "a member access must be a call, like `x.read()`"
    ^ "\nend")

and args_list env args =
  put env "(";
  List.iteri
    (fun i a ->
      if i > 0 then put env ", ";
      expr env a)
    args;
  put env ")"

and emit_check_param_one env (v_expr : Emo_ir.expr) (s : Emo_ir.param_check) :
    unit =
  let c s =
    Emo_ir.{ ety = Emo_check.String; desc = Const (Emo_ast.L_string s) }
  in
  let ic n =
    Emo_ir.
      { ety = Emo_check.Int64; desc = Const (Emo_ast.L_int (Int64.of_int n)) }
  in
  put env "apply 'emo_check_param'/5";
  args_list env
    [
      v_expr;
      c s.pc_name;
      c s.pc_expected;
      ic (Emo_ir.param_kind_code s.pc_kind);
      ic s.pc_arity;
    ]

and emit_check_param_list env (items : (Emo_ir.expr * Emo_ir.param_check) list)
    : unit =
  match items with
  | [] -> put env "'ok'"
  | [ (v, s) ] -> emit_check_param_one env v s
  | (v, s) :: rest ->
      put env "case ";
      emit_check_param_one env v s;
      put env " of <_pc_ok> when 'true' -> ";
      emit_check_param_list env rest;
      put env " end"

and builtin env name args =
  match (name, args) with
  | "println", [ v ] ->
      (* the interpreter's println appends a newline: the argument's
         bytes, then 10 *)
      put env "call 'io':'put_chars'(#{#<apply 'emo_to_str'/1 (";
      expr env v;
      put env ")>('all',8,'binary',['unsigned'|['big']]),";
      put env binary_lit_newline;
      put env "}#)"
  | "printf", [ fmt; data ] ->
      (* the emitted emo_printf walks the format bytes against the
         argument list and puts the rendering itself *)
      put env "apply 'emo_printf'/2 (";
      expr env fmt;
      put env ", ";
      expr env data;
      put env ")"
  | "self_pid", [] -> put env "apply 'emo_pid_self'/0 ()"
  | "halt", [] -> put env "call 'erlang':'throw'('emo_halt')"
  (* the exact no-op: a literal keeps the statement chain's `do` pair
     well-formed *)
  | "fence", [] -> put env "'ok'"
  | _ ->
      raise
        (Emo_ir.Lower_error
           ("beam: builtin `" ^ name ^ "` is not available yet (T18.1)"))

and binary_lit_newline = "#<10>(8,1,'integer',['unsigned'|['big']])"

(* A Char value is {'emo_char', its UTF-8 bytes as a binary} — one code
   point behind a tag, so the sentences can name the kind the way the
   interpreter does (the bytes alone read as a String everywhere). *)
and char_lit (cp : int) : string =
  "{'emo_char', " ^ binary_lit (Emo_support.Utf8.encode cp) ^ "}"

(* an expression's code as a string, without disturbing the buffer *)
and expr_block env (x : Emo_ir.expr) : string =
  let before = Buffer.length env.buf in
  expr env x;
  let code = Buffer.sub env.buf before (Buffer.length env.buf - before) in
  Buffer.truncate env.buf before;
  code

(* A self-append assignment `x = x.append(v)` over an Array-typed x: the
   binding being replaced no longer names the old value once the
   statement lands, so the runtime may append in place when the array
   is unshared (its rc row reads 1). Disabled while a `case` pattern
   binding — a claim-less borrow of its scrutinee — is in scope. *)
and assign_value_code env (name : string) (value : Emo_ir.expr) : string =
  match value.Emo_ir.desc with
  | Emo_ir.Method
      {
        self_ = { Emo_ir.desc = Emo_ir.Var rn; _ } as self_;
        name = "append";
        args = [ arg ];
        _;
      }
    when (not env.borrow) && String.equal rn name -> (
      match self_.Emo_ir.ety with
      | Emo_check.ArrayType _ ->
          let self_code = expr_block env self_ in
          let arg_code = expr_block env arg in
          pool_wrap_code value.Emo_ir.ety
            (Printf.sprintf "apply 'emo_array_append_own'/2 (%s, %s)" self_code
               arg_code)
      | _ -> expr_block env value)
  | _ -> expr_block env value

(* A binding site's head: `let <v> = <init>` through the binding's own
   semantics. A captured `var` — a name the body's closures take free —
   binds into a cell: every execution of the site births a fresh key,
   the value parks in one shared row of the cells table, and the
   binding's variable holds the key, so every read and write of the
   name — here and inside the closures — dereferences it (the
   interpreter's fresh binding record per frame, shared with the
   closures born in it). Answers the minted variable. *)
and emit_let_head env (name : string) (mutable_ : bool) (init : Emo_ir.expr) :
    string =
  let outer_map = env.local_map in
  let v = fresh_var env name in
  (* the binding is not in scope in its own initializer: a closure
     literal emitted here must not capture the variable its own let is
     binding (and thread that unbound variable through its loops and
     receive gates) *)
  env.local_map <- outer_map;
  put env ("let <" ^ v ^ "> =\n");
  if mutable_ && List.mem name env.captured then (
    (* the key mints first (its count row with it — the cell is pinned
       for as long as any closure names it), the value parks under it
       with its own claim, and the binding's variable holds the key. *)
    put env "let <_boxref> = apply 'emo_rc_new'/0 () in ";
    put env "let <_cellv> =\n";
    expr env init;
    put env "\nin do apply 'emo_tag_retain'/1 (_cellv) ";
    put env "do apply 'emo_cell_put'/2 (_boxref, _cellv) _boxref";
    env.cells <- v :: env.cells)
  else (
    (* the binding keeps the value past the statement, so it takes its
       own claim; the birth's pooled claim (if the init was a birth)
       drains at the next boundary *)
    put env (retain_wrap_code init.Emo_ir.ety (expr_block env init));
    env.owned <- v :: env.owned);
  env.local_map <- (name, v) :: env.local_map;
  v

(* An `Assign_var` statement through the binding's own semantics. The
   plain path shadows the old binding with the fresh value. The cell
   path reads the row first (the value's own reads still see the old
   value — a self-referencing `n = n + 1`), then the write lands in the
   row and answers the new value, where the shadow left the closures
   their captured copy and lost the write. *)
and emit_var_assign env (name : string) (value : Emo_ir.expr) : unit =
  match List.assoc_opt name env.local_map with
  | Some v when List.mem v env.cells ->
      let value_code = assign_value_code env name value in
      (* the value reads the row's old value first, then the barrier
         write lands in it — `emo_cell_swap` takes the new claim before
         the old drops; the chain's link ends in a bare variable's let,
         the only middle form Core Erlang's parser takes before another
         `in` *)
      put env "let <_cellv> =\n";
      put env value_code;
      put env "\nin let <_cellput> = apply 'emo_cell_swap'/2 (";
      put env v;
      put env ", _cellv) in _cellv"
  | _ ->
      let value_code = assign_value_code env name value in
      let v = fresh_var env name in
      put env ("let <" ^ v ^ "> =\n");
      put env (retain_wrap_code value.Emo_ir.ety value_code);
      env.owned <- v :: env.owned;
      put env "\nin ";
      put env v

(* The variable a threaded binding rebinds through — a loop function's
   parameter, a continuation's, a join tuple's element: the value
   crossing is whatever the local map holds, a cell key included, so
   the rebinding keeps the key's identity and the reads after the
   crossing keep dereferencing the shared row. *)
and thread_var env (name : string) : string =
  match List.assoc_opt name env.local_map with
  | Some v when List.mem v env.cells ->
      let p = fresh_var env name in
      env.cells <- p :: env.cells;
      p
  | _ -> fresh_var env name

(* A `do` spawns [call_text] and the child records itself in the root's
   table, so 'main'/0 can kill whatever is still alive when it ends. The
   child removes itself on the way out, so the table holds exactly the
   children still running. The expression's value is the pid: the emo
   number the spawner takes here — the step that numbers a spawn on
   every target — beside the BEAM's own, and the child keeps the number
   for its own `self_pid()`. *)
and spawn_registered env ~(drop : string list) (call_text : string) : unit =
  let n = fresh_var env "_spawnn" in
  let pid = fresh_var env "_spawnpid" in
  let self = fresh_var env "_spawnself" in
  put env (Printf.sprintf "let <%s> = apply 'emo_pid_next'/0 ()\n" n);
  put env (Printf.sprintf "in let <%s> =\n" pid);
  put env "apply 'emo_spawn_and_reg'/1 (fun () -> ";
  let saved = env.local_map in
  env.local_map <- [];
  put env "do apply 'emo_pool_enter'/0 () ";
  put env (Printf.sprintf "let <%s> = call 'erlang':'self'()\nin " self);
  put env (Printf.sprintf "do apply 'emo_spawn_reg'/1 (%s) " self);
  put env (Printf.sprintf "do apply 'emo_pid_reg'/1 (%s) " n);
  put env
    (body_wrapper ~halt:true
       ~on_exit:(Printf.sprintf "apply 'emo_unreg'/1 (%s)" self)
       call_text);
  env.local_map <- saved;
  put env ")";
  (* the spawner's own claims on the arguments release here — inside
     the arguments' let scope, which closes with this expression. The
     crossing pins hold the values for the child's fun env. *)
  let res = fresh_var env "_spawnres" in
  put env
    (Printf.sprintf "\nin let <%s> = apply 'emo_pid_make'/2 (%s, %s)\nin " res n
       pid);
  List.iter
    (fun l -> put env (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " l))
    drop;
  put env (Printf.sprintf " %s" res)

(* Every function/closure body runs under this wrapper: a `return`
   anywhere in the body throws the tagged result and the wrapper
   unwinds it as the function's value. A process wrapper also swallows
   `halt`: the spawned fun returns and the process ends. [on_exit] is
   the entry's: Core Erlang has no `after`, so the root process ending —
   by return, `halt`, or an uncaught raise — runs it on both ways out,
   killing every child that is still alive. [on_error] is the entry's
   too: the one arm it keeps for a runtime refusal, which the operator
   doors raise as {'emo_runtime_error', Bin}. *)
(* The frame exit protocol, inside the try body's scope (a Core Erlang
   `try Exp of` arm cannot name variables bound in Exp, so the
   protocol lives at the body's tail): the body's value binds, the
   answer's own claim is taken before anything drops (the answer may
   be a value the frame holds), the pool drains, the frame's claims
   release, and the value answers — the wrapper's arm passes it
   through. A raise skips the whole protocol (the claims ride the dead
   frame — the documented leak direction); a `return` ran the same
   protocol at its own site before the throw, and a helper frame
   releases its unwind list there too. *)
and body_wrapper ?(halt : bool = false) ?(on_exit : string = "")
    ?(on_error : string = "") ?(pool : bool = true) (body : string) : string =
  let restore = if pool then "do apply 'emo_pool_restore'/0 () " else "" in
  let halt_arm =
    if halt then "\n\t  <'emo_halt'> when 'true' -> " ^ restore ^ "'ok'" else ""
  in
  let exit_run = if on_exit = "" then "" else "do " ^ on_exit ^ " " in
  (* The leftover-throw arm ends the case — unless the caller's on_error
     already ends it with a catch-all of its own (the root's refusal
     tags), where a second arm could never match and erlc warns on every
     program. *)
  let leftover_arm =
    if on_error = "" then
      Printf.sprintf "\n\t  <_other> when 'true' -> %scall 'erlang':'throw'(_T)"
        restore
    else ""
  in
  Printf.sprintf
    {json|try
%s
of
    <_r> -> %s%s_r
catch
    <_C, _T, _S> ->
	%scase _T of
	  <{'emo_return', _rv}> when 'true' -> %s_rv%s%s%s
	end|json}
    body exit_run restore exit_run restore halt_arm on_error leftover_arm

(* ---- Statements ----

   A statement list becomes a left-nested `do` chain: `do E1 do E2 E3`.
   Core discards intermediate values naturally — no drops. *)

and unique_names (names : string list) : string list =
  let rec go seen acc = function
    | [] -> List.rev acc
    | n :: rest ->
        if List.mem n seen then go seen acc rest
        else go (n :: seen) (n :: acc) rest
  in
  go [] [] names

(* The outer bindings a statement rebinds: an `Assign_var` target, or
   `self` through a field set. A `Let` is a fresh binding and never
   escapes, and a loop's own threading already carries its
   reassignments out. *)
and assigned_names (s : Emo_ir.stmt) : string list =
  match s with
  | Emo_ir.Assign_var { name; _ } -> [ name ]
  | Emo_ir.Set_field _ -> [ "self" ]
  | Emo_ir.If { then_; else_; _ } ->
      assigned_names_list then_ @ assigned_names_list else_
  | Emo_ir.While { body; _ } | Emo_ir.For { body; _ } ->
      assigned_names_list body
  | Emo_ir.Case { branches; _ } | Emo_ir.Receive { branches } ->
      List.concat_map
        (fun (b : Emo_ir.branch) -> assigned_names_list b.Emo_ir.body)
        branches
  | _ -> []

and assigned_names_list (xs : Emo_ir.stmt list) : string list =
  List.concat_map assigned_names xs

and stmts env ?(exit : (unit -> unit) -> unit = fun f -> f ())
    (xs : Emo_ir.stmt list) : unit =
  match xs with
  | [] -> exit (fun () -> put env "'ok'")
  | ((Emo_ir.While _ | Emo_ir.For _) as loop) :: rest ->
      (* a loop rebinds its threaded bindings over the rest of the
         chain, so it consumes the rest like a let; the boundary before
         it drains the pool like every one *)
      put env env.drain_txt;
      emit_loop env ~tail:false loop rest
        ~leaf:(fun () -> exit (fun () -> put env "'ok'"))
        ~exit
  | (Emo_ir.Receive { branches } as s) :: rest
    when recv_moved env s <> [] || recv_jumps branches ->
      (* A branch that rebinds a binding live at the site threads the new
         bindings out of the receive, exactly like an `if` that does: the
         gate answers the names' final values, the site rebinds them over
         the rest of the block, and the rest rides inside the answer arm
         — the gate's call is not a `do` head now, because the rebinding
         has to scope over what follows (and a branch's jump needs the
         arm's tail for its call). The boundary after the receive drains
         the pool like every one. *)
      emit_recv_answering env s ~rest:(fun () ->
          put env env.drain_txt;
          stmts env rest ~exit)
  | [ s ] ->
      exit (fun () ->
          emit_scoped_stmt env s (fun () -> stmt env s ~exit:(fun f -> f ())))
  | Emo_ir.Let { name; init; mutable_; _ } :: rest ->
      (* a let scopes over everything after it *)
      let _v = emit_let_head env name mutable_ init in
      put env ("\nin " ^ env.drain_txt);
      stmts env rest ~exit
  | Emo_ir.Assign_var { name; value } :: rest -> (
      (* a var rebinding over the rest of the block: a plain binding
         shadows, a cell writes the shared row. The cell's chain closes
         inside a `do`'s first expression and the rest rides the second —
         the one continuation Core Erlang's parser takes after a
         put-answering chain *)
      match List.assoc_opt name env.local_map with
      | Some v when List.mem v env.cells ->
          let value_code = assign_value_code env name value in
          put env "do\nlet <_cellv> =\n";
          put env value_code;
          put env "\nin do apply 'emo_cell_swap'/2 (";
          put env v;
          put env (", _cellv) _cellv\n" ^ env.drain_txt);
          stmts env rest ~exit
      | _ ->
          let value_code = assign_value_code env name value in
          let v = fresh_var env name in
          put env ("let <" ^ v ^ "> =\n");
          put env (retain_wrap_code value.Emo_ir.ety value_code);
          env.owned <- v :: env.owned;
          put env ("\nin " ^ env.drain_txt);
          stmts env rest ~exit)
  | Emo_ir.Set_field { self_; name; value } :: rest ->
      (* the instance tuple is rebuilt with setelement; self rebinds
         over the rest of the block *)
      let call = set_field_call env self_ name value in
      let v = fresh_var env "self" in
      put env ("let <" ^ v ^ "> =\n");
      put env call;
      put env ("\nin " ^ env.drain_txt);
      stmts env rest ~exit
  | ((Emo_ir.If _ | Emo_ir.Case _) as s) :: rest
    when List.exists
           (fun n -> List.mem_assoc n env.local_map)
           (assigned_names s) ->
      (* A branch that rebinds an outer `var` threads the new bindings
         out of the `case`, exactly like a loop: the branches answer a
         tuple of the bindings' final values, and the names rebind from
         it over the rest of the block. The branch's claims on the
         threaded values ride the tuple — a transfer, so the rebinding
         takes them without a new claim. *)
      let assigned =
        unique_names
          (List.filter
             (fun n -> List.mem_assoc n env.local_map)
             (assigned_names s))
      in
      let slot = fresh_var env "__thread" in
      put env ("let <" ^ slot ^ "> =\n");
      emit_threaded_control env assigned s;
      put env "\nin ";
      List.iteri
        (fun i name ->
          let v = thread_var env name in
          put env
            (Printf.sprintf "let <%s> =\n  call 'erlang':'element'(%d, %s)\nin "
               v (i + 1) slot);
          env.local_map <- (name, v) :: env.local_map;
          env.owned <- v :: env.owned)
        assigned;
      put env env.drain_txt;
      stmts env rest ~exit
  | s :: rest ->
      put env "do\n";
      emit_scoped_stmt env s (fun () -> stmt env s);
      put env ("\n" ^ env.drain_txt);
      stmts env rest ~exit

(* An `if`/`case` statement's branch bindings die with their arms: the
   arms' Core lets close inside the `case`, so the names must leave the
   map with them — a later loop lifts with every map entry as a
   threaded parameter, and a dead name would be read at its call site
   after its let has closed. Names that existed before the statement
   stay (a rebinding `if` never reaches here; it threads through the
   assigned-names path above). *)
and emit_scoped_stmt env s k =
  match s with
  | Emo_ir.If _ | Emo_ir.Case _ ->
      let pre = List.map fst env.local_map in
      k ();
      env.local_map <- List.filter (fun (n, _) -> List.mem n pre) env.local_map
  | _ -> k ()

(* A branch body of a threaded `if`/`case`: run it, then answer the
   tuple of the threaded bindings' final values. The branch's own
   bindings are dropped; the caller rebinds the outer names. *)
and emit_threaded_body env ~(pre : string list) ~(replaced : string list)
    (assigned : string list) (body : Emo_ir.stmt list) : unit =
  (* The branch body as a tail chain whose fall-through leaf is the
     tuple of threaded bindings' final values — the same continuation
     trick the loop body uses, so the tuple lands inside the last
     binding's scope. The assigned values' claims ride the tuple (a
     transfer — dropped from the branch's owned); the branch's other
     gained claims release before the tuple answers, and so does the
     claim of an assigned name's previous value the branch replaced.
     The claims the frame held before the statement stay out of the
     leaf: the frame is still running when the join rebinds the names,
     and its own exit releases them — a leaf that released them too
     dropped parse_chain_rest's `data` twice (the update_counter badarg
     dom_demo died on). Every leaf leaves the same owned list behind —
     the frame's claims, named as they are where the leaf stands (a
     join's continuation hands them to its parameters) — so a nested arm
     scope (release_gained_exit restores its mark) and the join both
     start from the frame's claims minus the replaced values. *)
  let saved = env.local_map in
  emit_loop_body env ~tail:true body ~leaf:(fun () ->
      let current = List.map (fun n -> List.assoc n env.local_map) assigned in
      let dying =
        List.filter
          (fun v ->
            (not (List.mem v current))
            && ((not (reaches env pre v)) || reaches env replaced v))
          env.owned
      in
      List.iter
        (fun v ->
          put env (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v))
        dying;
      put env "{";
      put env (String.concat ", " current);
      put env "}";
      env.owned <-
        List.filter
          (fun v -> reaches env pre v && not (reaches env replaced v))
          env.owned);
  env.local_map <- saved

and emit_threaded_control env (assigned : string list) (s : Emo_ir.stmt) : unit
    =
  (* The frame's claims before the statement, and the assigned names'
     previous values: every arm starts from the first (a sibling arm's
     bindings do not exist on this path), and the join finds the second
     gone — replaced by a release in each arm, or riding the tuple. *)
  let pre = env.owned in
  let replaced = List.map (fun n -> List.assoc n env.local_map) assigned in
  let arm body =
    env.owned <- pre;
    emit_threaded_body env ~pre ~replaced assigned body
  in
  let settle () =
    env.owned <- List.filter (fun v -> not (List.mem v replaced)) pre
  in
  match s with
  | Emo_ir.If { cond; then_; else_ } ->
      put env "case ";
      expr env cond;
      put env " of\n";
      put env "  <'true'> when 'true' ->\n";
      arm then_;
      put env "\n  <'false'> when 'true' ->\n";
      arm else_;
      put env "\nend";
      settle ()
  | Emo_ir.Case { scrutinee; branches; binding_msg } ->
      let scratch = fresh_var env "case" in
      put env ("let <" ^ scratch ^ "> =\n");
      expr env scrutinee;
      put env "\nin case ";
      put env scratch;
      put env " of\n";
      let exhaustive =
        match List.rev branches with
        | last :: _ -> (
            last.Emo_ir.guard = None
            &&
            match last.Emo_ir.pattern.Emo_ast.pattern_desc with
            | Emo_ast.Wildcard | Emo_ast.Pattern_binding _ -> true
            | _ -> false)
        | [] -> false
      in
      let rec emit_branches bs =
        match bs with
        | [] ->
            if not exhaustive then (
              put env "  <_> when 'true' ->\n";
              match binding_msg with
              | Some msg ->
                  put env
                    (Printf.sprintf
                       "    call 'erlang':'error'({'emo_binding_mismatch', %s, "
                       (binary_lit msg));
                  put env scratch;
                  put env "})\n"
              | None ->
                  put env "    call 'erlang':'error'({'emo_no_match', ";
                  put env scratch;
                  put env "})\n")
        | b :: rest ->
            (* the pattern's bindings scope to the branch: the save
               rides ahead of `emit_pattern`, whose fresh names
               register, so a sibling arm never sees them *)
            let saved_arm = env.local_map in
            let saved_borrow = env.borrow in
            if pattern_bound_names b.Emo_ir.pattern <> [] then
              env.borrow <- true;
            put env "  <";
            emit_pattern env b.Emo_ir.pattern;
            put env "> ";
            (match b.Emo_ir.guard with
            | Some g ->
                put env "when ";
                guard_expr env g;
                put env " ->\n"
            | None -> put env "when 'true' ->\n");
            arm b.Emo_ir.body;
            put env "\n";
            env.local_map <- saved_arm;
            env.borrow <- saved_borrow;
            emit_branches rest
      in
      emit_branches branches;
      put env "end";
      settle ()
  | _ -> assert false

(* The instance tuple a field set rebuilds: `setelement(index, self,
   value)`. The class and the field index resolve from the receiver's
   type, falling back to the class whose body is being emitted. *)
and set_field_call env (self_ : Emo_ir.expr) name (value : Emo_ir.expr) : string
    =
  let class_name =
    match self_.Emo_ir.ety with
    | Emo_check.ClassType (c, _) -> (
        match mangled_of_display env.classes c with
        | Some cname -> cname
        | None -> (
            match env.current_class with
            | Some c -> c
            | None -> failwith "beam: field set without a known class"))
    | _ -> (
        match env.current_class with
        | Some c -> c
        | None -> failwith "beam: field set without a known class")
  in
  let fidx =
    match List.assoc_opt class_name env.class_field with
    | Some fields -> (
        match List.assoc_opt name fields with
        | Some i -> i
        | None -> failwith ("beam: unknown field " ^ class_name ^ "." ^ name))
    | None -> failwith ("beam: unknown class " ^ class_name)
  in
  let self_code = expr_block env self_ in
  (* the field's value takes its own claim — an instance is a plain VM
     tuple with no death hook, so the claim pins with it (the
     documented pin class) *)
  let value_code = retain_wrap_code value.Emo_ir.ety (expr_block env value) in
  Printf.sprintf "call 'erlang':'setelement'(%d, %s, %s)" (fidx + 3) self_code
    value_code

(* A module-level `var` slot's write: the slot owns its value's claim
   for the program's life, so the barrier takes the new claim before
   the old releases. The put's argument evaluates first (a
   self-referencing `n = n + 1` reads the old value), the same order
   the c target's write barrier keeps. *)
and emit_global_put env (g : string) (value_emit : unit -> unit) : unit =
  let gv = fresh_var env "__gvar" in
  put env ("let <" ^ gv ^ "> =\n");
  value_emit ();
  put env
    (Printf.sprintf
       "\n\
        in do apply 'emo_tag_retain'/1 (%s) case call \
        'persistent_term':'get'(%s, 'undefined') of\n\
       \     <'undefined'> when 'true' ->\n\
       \         do call 'persistent_term':'put'(%s, %s) 'ok'\n\
       \     <_gvar_old> when 'true' ->\n\
       \         do call 'persistent_term':'put'(%s, %s)\n\
       \            apply 'emo_tag_release'/1 (_gvar_old)\n\
       \   end"
       gv (global_key env g) (global_key env g) gv (global_key env g) gv)

and stmt env ?(exit : (unit -> unit) -> unit = fun f -> f ()) (s : Emo_ir.stmt)
    : unit =
  match s with
  | Emo_ir.Check_params specs ->
      emit_check_param_list env
        (List.map
           (fun (sp : Emo_ir.param_check) ->
             ( Emo_ir.{ ety = Emo_check.Unknown; desc = Emo_ir.Var sp.pc_name },
               sp ))
           specs)
  | Emo_ir.Effect x -> expr env x
  | Emo_ir.Let { name; init; mutable_; _ } ->
      (* a single-statement body: bind and produce the value *)
      let v = emit_let_head env name mutable_ init in
      put env "\nin ";
      put env v
  | Emo_ir.Assign_var { name; value } ->
      (* the value reads the old binding before the write, or a
         self-referencing assignment (`n = n + 1`) would read the
         value it is defining *)
      emit_var_assign env name value
  | Emo_ir.Set_global_var { name; value } ->
      (* The put's argument evaluates before the put runs, so a
         self-referencing write (`n = n + 1`) reads the slot's old
         value — the c target's write-barrier order, for free. *)
      emit_global_put env name (fun () -> expr env value)
  | Emo_ir.Set_field { self_; name; value } ->
      let call = set_field_call env self_ name value in
      let v = fresh_var env "self" in
      put env ("let <" ^ v ^ "> =\n");
      put env call;
      put env "\nin ";
      put env v
  | Emo_ir.Assign_index { target; index; value } ->
      (* the store mutates the dictionary tuple under the tag's key;
         the chain discards the answer *)
      put env "apply 'emo_array_store'/3 (";
      expr env target;
      put env ", ";
      expr env index;
      put env ", ";
      expr env value;
      put env ")"
  | Emo_ir.Return_stmt x ->
      (* the function-body try wrapper turns this into the result. The
         exit protocol runs here, before the throw: the answer's own
         claim (it travels to the caller through the wrapper's catch),
         the pool drain, the frame's claims — a raise path skips all of
         it, the documented leak direction. *)
      let rv = fresh_var env "__ret" in
      put env ("let <" ^ rv ^ "> =\n");
      expr env x;
      put env
        (Printf.sprintf "\nin do apply 'emo_answer_retain'/1 (%s) %s" rv
           env.drain_txt);
      List.iter
        (fun v ->
          put env (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v))
        env.owned;
      (* A helper frame (loop, continuation, receive gate) also carries
         the enclosing frame's non-transferred claims in a runtime list;
         the throw skips the enclosing frame's tail, so release them here
         before the throw. *)
      (match env.unwind with
      | Some u ->
          put env (Printf.sprintf "do apply 'emo_unwind_release'/1 (%s) " u)
      | None -> ());
      (* the owned list stays: the return path and the fall-through
         path are exclusive at run time, so each binding releases
         exactly once, and the enclosing arm's own tail still needs
         the full list to name its releases in scope *)
      put env (Printf.sprintf "call 'erlang':'throw'({'emo_return', %s})" rv)
  | Emo_ir.If { cond; then_; else_ } ->
      (* Emo conditions are Bool values: the atoms 'true'/'false'. Each
         arm starts from the scope before the `if`: a loop threads every
         name in scope, and a name the first arm bound is bound nowhere
         in the second. An arm's own bindings release their claims when
         the arm ends. *)
      put env "case ";
      expr env cond;
      put env " of\n";
      put env "  <'true'> when 'true' ->\n";
      let saved = env.local_map in
      let saved_owned = env.owned in
      stmts env then_ ~exit:(release_gained_exit env saved_owned exit);
      env.local_map <- saved;
      put env "\n  <'false'> when 'true' ->\n";
      stmts env else_ ~exit:(release_gained_exit env saved_owned exit);
      env.local_map <- saved;
      put env "\nend"
  | Emo_ir.Case { scrutinee; branches; binding_msg } ->
      let scratch = fresh_var env "case" in
      put env ("let <" ^ scratch ^ "> =\n");
      expr env scrutinee;
      put env "\nin case ";
      put env scratch;
      put env " of\n";
      (* a trailing wildcard or binding already covers every value, so
         the catch-all after it would be a clause erlc rejects *)
      let exhaustive =
        match List.rev branches with
        | last :: _ -> (
            last.Emo_ir.guard = None
            &&
            match last.Emo_ir.pattern.Emo_ast.pattern_desc with
            | Emo_ast.Wildcard | Emo_ast.Pattern_binding _ -> true
            | _ -> false)
        | [] -> false
      in
      let rec emit_branches bs =
        match bs with
        | [] ->
            if not exhaustive then (
              put env "  <_> when 'true' ->\n";
              match binding_msg with
              | Some msg ->
                  put env
                    (Printf.sprintf
                       "    call 'erlang':'error'({'emo_binding_mismatch', %s, "
                       (binary_lit msg));
                  put env scratch;
                  put env "})\n"
              | None ->
                  put env "    call 'erlang':'error'({'emo_no_match', ";
                  put env scratch;
                  put env "})\n")
        | b :: rest ->
            let saved = env.local_map in
            let saved_owned = env.owned in
            let saved_borrow = env.borrow in
            if pattern_bound_names b.Emo_ir.pattern <> [] then
              env.borrow <- true;
            put env "  <";
            emit_pattern env b.Emo_ir.pattern;
            put env "> ";
            (match b.Emo_ir.guard with
            | Some g ->
                put env "when ";
                guard_expr env g;
                put env " ->\n"
            | None -> put env "when 'true' ->\n");
            stmts env b.Emo_ir.body
              ~exit:(release_gained_exit env saved_owned exit);
            put env "\n";
            env.local_map <- saved;
            env.borrow <- saved_borrow;
            emit_branches rest
      in
      emit_branches branches;
      put env "end"
  | Emo_ir.Send { target; message } ->
      (* the message rides packed: every Bytes in it crosses as the raw
         buffer ({'emo_bytes_val', Bin}), because the tag's process-
         dictionary entry stays behind — the receiver's branch bindings
         unpack and re-register under their own keys *)
      put env "apply 'emo_send'/2 (";
      expr env target;
      put env ", apply 'emo_msg_pack'/1 (";
      expr env message;
      put env "))"
  | Emo_ir.Receive { branches }
    when recv_moved env s = [] && not (recv_jumps branches) ->
      (* the plain shape — no branch rebinds a binding live at the site
         and none holds a break or a continue, so the gate's answer
         carries nothing the site reads. Any other receive is consumed
         by its chain (stmts, emit_loop_body) and never reaches a `do`
         head, the way a loop never does. *)
      emit_recv_plain env branches
  | Emo_ir.Receive _ -> failwith "beam: a receive outside a statement chain"
  | Emo_ir.Raise x -> (
      (* an ordinary Emo exception: a throw the entry reports. The
         raised value is the exception object; Exception.new's object
         is its message, so the wrapping is the throw itself. *)
      match x.Emo_ir.desc with
      | Emo_ir.Make_exception { message; data } ->
          put env "call 'erlang':'throw'({'emo_raise', ";
          expr env message;
          Option.iter
            (fun d ->
              put env ", ";
              expr env d)
            data;
          put env "})"
      | _ ->
          put env "call 'erlang':'throw'({'emo_raise', ";
          expr env x;
          put env "})")
  | Emo_ir.While _ | Emo_ir.For _ ->
      failwith "beam: a loop outside a statement chain"
  | Emo_ir.Break -> (
      match env.loops with
      | (lname, var_names, _, _) :: _ ->
          (* the jump transfers the threaded values' claims; everything
             else the frame gained releases here — the jump skips the
             arm exits that would have run *)
          let keep =
            List.filter_map (fun n -> List.assoc_opt n env.local_map) var_names
          in
          List.iter
            (fun v ->
              if not (List.mem v keep) then
                put env (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v))
            env.owned;
          env.owned <- [];
          (* inside a receive gate the jump answers the marker and the
             receive's site makes the call (jump_in_gate) *)
          if jump_in_gate env then emit_loop_marker env "'true'" keep
          else emit_loop_jump_args env lname keep "'true'"
      | [] -> failwith "beam: `break` outside a loop")
  | Emo_ir.Continue -> (
      match env.loops with
      | (lname, var_names, _, post) :: _ -> (
          (* the post clause runs before the next test; the rebinding it
             creates lives only in the jump — the local map restores, or
             later body statements would read a variable bound inside
             this let *)
          match post with
          | Some (Emo_ir.Assign_var { name; value; _ }) ->
              let saved = env.local_map in
              let value_code = assign_value_code env name value in
              let v = fresh_var env name in
              put env ("let <" ^ v ^ "> =\n");
              put env (retain_wrap_code value.Emo_ir.ety value_code);
              env.owned <- v :: env.owned;
              let keep =
                v
                :: List.filter_map
                     (fun n -> List.assoc_opt n env.local_map)
                     var_names
              in
              (* the releases close inside the let's body: the post's
                 value evaluates first, the claims release after it *)
              put env "\nin ";
              List.iter
                (fun w ->
                  if not (List.mem w keep) then
                    put env
                      (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " w))
                env.owned;
              env.owned <- [];
              if jump_in_gate env then
                (* the header's slot reads the post's value: the marker
                   carries what the call would have passed *)
                emit_loop_marker env "'false'" (loop_jump_args env var_names)
              else emit_loop_jump env lname var_names "'false'";
              env.local_map <- saved
          | Some _ -> failwith "beam: this `for` post clause"
          | None ->
              let keep =
                List.filter_map
                  (fun n -> List.assoc_opt n env.local_map)
                  var_names
              in
              List.iter
                (fun v ->
                  if not (List.mem v keep) then
                    put env
                      (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v))
                env.owned;
              env.owned <- [];
              if jump_in_gate env then emit_loop_marker env "'false'" keep
              else emit_loop_jump_args env lname keep "'false'")
      | [] -> failwith "beam: `continue` outside a loop")

(* The free variables of a loop body: every outer binding it reads or
   assigns threads through the loop function's parameters — a module
   level function sees nothing of the enclosing scope, so a read of an
   outer variable (a nested loop's `col > row`) rides a parameter just
   like an assignment does. Over-collection is harmless: the value
   round-trips unchanged, and a shadowing binding only widens the set. *)
and free_expr env (e : Emo_ir.expr) (acc : string list) : string list =
  let add name acc = if List.mem name acc then acc else acc @ [ name ] in
  let xs es acc = List.fold_left (fun acc x -> free_expr env x acc) acc es in
  match e.Emo_ir.desc with
  | Emo_ir.Var name -> add name acc
  | Emo_ir.Check_arg { arg; _ } -> free_expr env arg acc
  | Emo_ir.Unary (_, x)
  | Emo_ir.Box_new x
  | Emo_ir.Atomic_new x
  | Emo_ir.Bytes_new x
  | Emo_ir.List_new x ->
      free_expr env x acc
  | Emo_ir.Builder_new -> acc
  | Emo_ir.Binary (_, l, r) -> free_expr env l (free_expr env r acc)
  | Emo_ir.Cond { c; t; e } ->
      free_expr env c (free_expr env t (free_expr env e acc))
  | Emo_ir.Index (b, i) -> free_expr env b (free_expr env i acc)
  | Emo_ir.Field_read { obj; _ } -> free_expr env obj acc
  | Emo_ir.Call { args; _ }
  | Emo_ir.Builtin { args; _ }
  | Emo_ir.Runtime_impl { args; _ }
  | Emo_ir.Do_spawn { args; _ } ->
      xs args acc
  | Emo_ir.Call_value { f; args } | Emo_ir.Spawn_value { f; args } ->
      xs (f :: args) acc
  | Emo_ir.Method { self_; args; _ } -> xs (self_ :: args) acc
  | Emo_ir.Interpolate es | Emo_ir.Tuple es | Emo_ir.Array_lit es -> xs es acc
  | Emo_ir.Map_lit es -> xs es acc
  | Emo_ir.Make_exception { message; data } ->
      free_expr env message
        (match data with Some d -> free_expr env d acc | None -> acc)
  | Emo_ir.Closure { cparams; cbody } ->
      let names = List.map fst cparams in
      List.fold_left
        (fun acc name -> List.filter (fun n -> n <> name) acc)
        (free_stmts env cbody acc) names
  | Emo_ir.Const _ | Emo_ir.Void_value | Emo_ir.Type_ref _ | Emo_ir.Global _
  | Emo_ir.Global_var _ | Emo_ir.Make_enum _ ->
      acc

and free_stmt env (s : Emo_ir.stmt) (acc : string list) : string list =
  match s with
  | Emo_ir.Effect e -> free_expr env e acc
  | Emo_ir.Let { init; _ } -> free_expr env init acc
  | Emo_ir.Assign_var { name; value } ->
      free_expr env value (if List.mem name acc then acc else acc @ [ name ])
  | Emo_ir.Set_global_var { value; _ } -> free_expr env value acc
  | Emo_ir.Set_field { self_; name = _; value } ->
      free_expr env self_ (free_expr env value acc)
  | Emo_ir.Assign_index { target; index; value } ->
      free_expr env target (free_expr env index (free_expr env value acc))
  | Emo_ir.If { cond; then_; else_ } ->
      free_expr env cond (free_stmts env then_ (free_stmts env else_ acc))
  | Emo_ir.While { cond; body; _ } ->
      free_expr env cond (free_stmts env body acc)
  | Emo_ir.For { init = Emo_ir.Let { init; _ }; cond; post; body; _ } ->
      free_expr env init
        (free_expr env cond (free_stmt env post (free_stmts env body acc)))
  | Emo_ir.For { init = _; _ } ->
      failwith "beam: the `for` header binds a `var`"
  | Emo_ir.Case { scrutinee; branches } ->
      List.fold_left
        (fun acc (b : Emo_ir.branch) ->
          let acc =
            match b.Emo_ir.guard with
            | Some g -> free_expr env g acc
            | None -> acc
          in
          free_stmts env b.Emo_ir.body acc)
        (free_expr env scrutinee acc)
        branches
  | Emo_ir.Receive { branches } ->
      List.fold_left
        (fun acc (b : Emo_ir.branch) ->
          let acc =
            match b.Emo_ir.guard with
            | Some g -> free_expr env g acc
            | None -> acc
          in
          free_stmts env b.Emo_ir.body acc)
        acc branches
  | Emo_ir.Send { target; message } ->
      free_expr env target (free_expr env message acc)
  | Emo_ir.Return_stmt e | Emo_ir.Raise e -> free_expr env e acc
  | Emo_ir.Check_params _ -> acc
  | Emo_ir.Break | Emo_ir.Continue -> acc

and free_stmts env (xs : Emo_ir.stmt list) (acc : string list) : string list =
  List.fold_left (fun acc s -> free_stmt env s acc) acc xs

(* The recursive jump a break or continue emits: the loop function
   called with the current values of its threaded bindings — the
   do-chain's shadowing means the local map holds the latest — and the
   done flag. *)
and emit_loop_jump env lname var_names done_atom =
  let args = loop_jump_args env var_names in
  emit_loop_jump_args env lname args done_atom

(* The loop function's threaded arguments as a jump reads them: each
   threaded name's current value, the header's first on a `for`. *)
and loop_jump_args env (var_names : string list) : string list =
  List.map
    (fun name ->
      match List.assoc_opt name env.local_map with
      | Some v -> v
      | None -> failwith ("beam: unbound loop var " ^ name))
    var_names

and loop_unwind_var env lname : string =
  match List.find_opt (fun (l, _, _, _) -> String.equal l lname) env.loops with
  | Some (_, _, Some u, _) -> u
  | _ -> failwith "beam: a loop jump with no unwind parameter in scope"

and emit_loop_jump_args env lname (args : string list) done_atom =
  let unwind = loop_unwind_var env lname in
  put env
    (Printf.sprintf "apply %s/%d (%s)" lname
       (List.length args + 2)
       (String.concat ", " (args @ [ unwind; done_atom ])))

(* The jump as a value: a break or a continue written inside a receive
   gate answers this instead of calling its loop's function, and the
   receive's site makes the call from the loop's own activation — or,
   itself inside a gate, hands the marker on (emit_recv_answering). The
   marker is a 3-tuple headed by its own atom, like the deadlock
   marker; no Emo value is a bare atom but 'true', 'false' and 'ok', so
   neither can collide with the answer tuple beside it. *)
and emit_loop_marker env (done_atom : string) (args : string list) : unit =
  put env ("{'emo_jump', " ^ done_atom ^ ", {" ^ String.concat ", " args ^ "}}")

(* Whether a break or a continue written right here has to answer the
   jump marker: the innermost enclosing receive gate was entered with no
   more loops around it than are on the stack now, so the jump's loop
   lies outside the gate. A loop entered inside the gate puts one more
   on the stack, and its own jumps stay direct. *)
and jump_in_gate env : bool =
  match env.recv_gates with g :: _ -> List.length env.loops <= g | [] -> false

(* Whether a statement holds a break/continue of the enclosing loop:
   nested loops' jumps bind to themselves and stop the walk. A `case`
   whose branches jump cannot weave into the tail chain (its arms emit
   through the plain statement path), so the body weaver refuses it
   rather than lower a jump that would return. *)
and has_direct_jump env (s : Emo_ir.stmt) : bool =
  match s with
  | Emo_ir.Break | Emo_ir.Continue -> true
  | Emo_ir.If { then_; else_; _ } ->
      List.exists (has_direct_jump env) then_
      || List.exists (has_direct_jump env) else_
  | Emo_ir.Case { branches; _ } ->
      List.exists
        (fun (b : Emo_ir.branch) ->
          List.exists
            (fun bs ->
              List.exists
                (fun inner ->
                  match inner with
                  | Emo_ir.While _ | Emo_ir.For _ -> false
                  | x -> has_direct_jump env x)
                bs)
            [ b.Emo_ir.body ])
        branches
  | _ -> false

(* The loop body as a tail chain: an if weaves the rest of the body
   into both arms (its fall-through continues there), a break or
   continue is the tail itself and truncates the dead rest, and plain
   statements sequence through `do`. Every fall-through path ends in
   [leaf] — the threaded jump, a genuine tail call — so a jump never
   sits in a scrutinee or a `do` head where it could return. *)
and emit_loop_body env ~(tail : bool) ~(leaf : unit -> unit)
    ?(exit : (unit -> unit) -> unit = fun f -> f ()) (xs : Emo_ir.stmt list) :
    unit =
  match xs with
  | [] -> leaf ()
  | Emo_ir.Break :: _ -> stmt env Emo_ir.Break
  | Emo_ir.Continue :: _ -> stmt env Emo_ir.Continue
  | (Emo_ir.Receive { branches } as s) :: rest
    when recv_moved env s <> [] || recv_jumps branches ->
      (* a branch that rebinds a binding live at the site, or holds a
         jump: the gate answers the names' final values or the jump's
         marker, the site rebinds the names or makes the jump's call
         inside its arm, and the rest of the body rides in the answer
         arm (stmts has the same arm); a last statement hands the arm's
         tail to the chain's own leaf or exit, as the plain statement
         would *)
      emit_recv_answering env s ~rest:(fun () ->
          match rest with
          | [] -> if tail then leaf () else exit (fun () -> put env "'ok'")
          | _ -> emit_loop_body env ~tail rest ~leaf ~exit)
  | [ ((Emo_ir.While _ | Emo_ir.For _) as loop) ] when not tail ->
      (* The loop is the last statement of a value chain: its value is
         the list's value, so no jump follows it. *)
      emit_loop env ~tail
        ~leaf:(fun () -> exit (fun () -> put env "'ok'"))
        loop []
  | [ s ] when not tail ->
      (* Outside a loop body the last statement's own value is the
         list's value; the tail chain's leaf does not follow it. *)
      exit (fun () -> stmt env s ~exit:(fun f -> f ()))
  | Emo_ir.If { cond; then_; else_ } :: rest when rest <> [] ->
      (* The branches join before the rest: the rest becomes a shared
         continuation that each branch tail-calls with every binding
         live at the join — nested joins and the enclosing loop's
         fall-through all read current values through the parameters,
         and the enclosing loop threads them (see `emit_loop`). One
         copy of the rest instead of one per branch, which a chain of
         ifs would otherwise multiply 2^ifs times. Emitter temporaries
         never thread: their lets close within their statement. *)
      let rec live_uniq acc = function
        | [] -> List.rev acc
        | name :: tl ->
            if List.mem name acc || temp_key name || List.mem name tl then
              live_uniq acc tl
            else live_uniq (name :: acc) tl
      in
      let live = live_uniq [] (List.map fst env.local_map) in
      let n2 = env.fresh + 1 in
      env.fresh <- n2;
      let cname = Printf.sprintf "'__cont_%d'" n2 in
      let saved_map = env.local_map in
      let saved_loops = env.loops in
      let saved_owned = env.owned in
      let saved_unwind = env.unwind in
      let saved_renames = env.renames in
      let before = Buffer.length env.buf in
      let param_of = List.map (fun name -> (name, thread_var env name)) live in
      let cont_unwind_param = fresh_temp env "unwind" in
      let loop_jump =
        match env.loops with
        | (lname, var_names, Some u, post) :: _ when not (jump_in_gate env) ->
            let jp = fresh_temp env "loopunwind" in
            Some (lname, var_names, u, jp, post)
        | _ -> None
      in
      let cont_loops =
        match loop_jump with
        | Some (lname, var_names, _, jp, post) -> (
            match saved_loops with
            | _ :: tl -> (lname, var_names, Some jp, post) :: tl
            | [] -> [ (lname, var_names, Some jp, post) ])
        | None -> saved_loops
      in
      let cont_params =
        List.map snd param_of @ [ cont_unwind_param ]
        @ match loop_jump with Some (_, _, _, jp, _) -> [ jp ] | None -> []
      in
      put env
        (Printf.sprintf "%s/%d =\n    fun (%s) ->\n" cname
           (List.length cont_params)
           (String.concat ", " cont_params));
      (* The continuation is the site's own chain read through the
         parameters. Every claim the site holds on a live binding rides
         the branch's tail call as a transfer and stays owned under the
         parameter's name, so the enclosing leaf — a loop's thread
         leaf, a threaded arm's tuple leaf — releases there exactly what
         dies at that boundary, as it would have at the site, and the
         frame's claims stay the frame's. The earlier bridge (retain at
         the branch, release at the continuation's end) handed back
         only its own +1: an iteration's bindings before the join
         outlived every iteration. Claims the enclosing frame holds
         outside the function ride [cont_unwind_param] so a `return`
         inside the continuation releases them too. *)
      let site_var_of =
        List.map
          (fun (name, p) ->
            match List.assoc_opt name saved_map with
            | Some v -> (v, p)
            | None -> failwith ("beam: unbound cont var " ^ name))
          param_of
      in
      env.renames <- site_var_of @ saved_renames;
      env.owned <-
        List.filter_map
          (fun (site, p) -> if List.mem site saved_owned then Some p else None)
          site_var_of;
      env.local_map <- param_of;
      env.unwind <- Some cont_unwind_param;
      env.loops <- cont_loops;
      emit_loop_body env ~tail rest ~leaf ~exit;
      env.renames <- saved_renames;
      env.local_map <- saved_map;
      env.loops <- saved_loops;
      env.owned <- saved_owned;
      env.unwind <- saved_unwind;
      let slice = Buffer.sub env.buf before (Buffer.length env.buf - before) in
      Buffer.truncate env.buf before;
      Buffer.add_string env.loops_buf slice;
      Buffer.add_string env.loops_buf "\n\n";
      let emit_branch (branch_body : Emo_ir.stmt list) =
        let saved = env.local_map in
        env.owned <- saved_owned;
        emit_loop_body env ~tail:true branch_body ~leaf:(fun () ->
            let args =
              List.map
                (fun (name, _) ->
                  match List.assoc_opt name env.local_map with
                  | Some v -> v
                  | None -> failwith ("beam: unbound cont var " ^ name))
                param_of
            in
            (* every claim this branch held releases except the live
               bindings' — those ride the tail call under their
               parameters' names (a resurrected pre-branch list would
               name bindings whose arms ended, the unbound the finished
               arm died on) *)
            List.iter
              (fun v ->
                if not (List.mem v args) then
                  put env
                    (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v))
              env.owned;
            env.owned <- [];
            (* resolved where the leaf lands, not where the if sat: a leaf
               cloned into a nested continuation or loop sees the current
               helper's unwind parameter, which carries the same list *)
            let cont_unwind_arg =
              match env.unwind with Some u -> u | None -> "[]"
            in
            let jump_args =
              match loop_jump with
              | Some (lname, _, _, _, _) -> [ loop_unwind_var env lname ]
              | None -> []
            in
            put env
              (Printf.sprintf "apply %s/%d (%s)" cname (List.length cont_params)
                 (String.concat ", " (args @ (cont_unwind_arg :: jump_args)))));
        env.local_map <- saved
      in
      put env "\t\tcase ";
      expr env cond;
      put env " of\n\t\t  <'true'> when 'true' ->\n\t\t";
      emit_branch then_;
      put env "\n\t\t  <'false'> when 'true' ->\n\t\t";
      emit_branch else_;
      put env "\n\t\tend"
  | Emo_ir.If { cond; then_; else_ } :: rest ->
      put env "\t\tcase ";
      expr env cond;
      put env " of\n\t\t  <'true'> when 'true' ->\n\t\t";
      let saved = env.local_map in
      let saved_owned = env.owned in
      emit_loop_body env ~tail (then_ @ []) ~leaf
        ~exit:(release_gained_exit env saved_owned exit);
      env.local_map <- saved;
      env.owned <- saved_owned;
      put env "\n\t\t  <'false'> when 'true' ->\n\t\t";
      emit_loop_body env ~tail (else_ @ []) ~leaf
        ~exit:(release_gained_exit env saved_owned exit);
      env.local_map <- saved;
      put env "\n\t\tend"
  | ((Emo_ir.While _ | Emo_ir.For _) as loop) :: rest ->
      emit_loop env ~tail loop rest ~leaf ~exit
  | (Emo_ir.Case { branches; _ } as s) :: rest ->
      if
        List.exists
          (fun (b : Emo_ir.branch) ->
            List.exists (has_direct_jump env) b.Emo_ir.body)
          branches
      then
        failwith "beam: a `case` branch jumps out of a loop — not supported yet"
      else if
        List.exists (fun n -> List.mem_assoc n env.local_map) (assigned_names s)
      then (
        (* A branch that rebinds an outer `var` threads the new bindings
           out of the `case`, exactly like one at statement level: without
           this a `while` whose exit a branch sets never sees it, because
           the branch's `let` shadows only inside the branch. *)
        let assigned =
          unique_names
            (List.filter
               (fun n -> List.mem_assoc n env.local_map)
               (assigned_names s))
        in
        let slot = fresh_var env "__thread" in
        put env ("let <" ^ slot ^ "> =\n");
        emit_threaded_control env assigned s;
        put env "\nin ";
        List.iteri
          (fun i name ->
            let v = thread_var env name in
            put env
              (Printf.sprintf
                 "let <%s> =\n  call 'erlang':'element'(%d, %s)\nin " v (i + 1)
                 slot);
            env.local_map <- (name, v) :: env.local_map;
            (* the threaded values' claims ride the tuple: the rebinding
               holds them now, no new claim taken *)
            env.owned <- v :: env.owned)
          assigned;
        emit_loop_body env ~tail rest ~leaf ~exit)
      else (
        put env "do\n";
        stmt env s;
        put env "\n";
        emit_loop_body env ~tail rest ~leaf ~exit)
  | Emo_ir.Let { name; init; mutable_; _ } :: rest ->
      (* the binding scopes over the rest of the body *)
      let _v = emit_let_head env name mutable_ init in
      put env "\nin ";
      emit_loop_body env ~tail rest ~leaf ~exit
  | Emo_ir.Assign_var { name; value } :: rest -> (
      (* the rebinding scopes over the rest: an accumulation
         (`line = line + ...`) must reach the later reads. The cell's
         write closes inside a `do`'s first expression, the rest rides
         the second — the same continuation the statement chain takes *)
      match List.assoc_opt name env.local_map with
      | Some v when List.mem v env.cells ->
          let value_code = assign_value_code env name value in
          put env "do\nlet <_cellv> =\n";
          put env value_code;
          put env "\nin do apply 'emo_cell_swap'/2 (";
          put env v;
          put env ", _cellv) _cellv\n";
          emit_loop_body env ~tail rest ~leaf ~exit
      | _ ->
          let value_code = assign_value_code env name value in
          let v = fresh_var env name in
          put env ("let <" ^ v ^ "> =\n");
          put env (retain_wrap_code value.Emo_ir.ety value_code);
          env.owned <- v :: env.owned;
          put env "\nin ";
          emit_loop_body env ~tail rest ~leaf ~exit)
  | Emo_ir.Set_field { self_; name; value } :: rest ->
      (* A field set rebinds `self` over the rest, exactly like a
         `var` rebinding: the rest rides the let's body. A `do` would
         not scope it, so the rebound `self` read unbound after the
         loop (the class-init shape). *)
      let call = set_field_call env self_ name value in
      let v = fresh_var env "self" in
      put env ("let <" ^ v ^ "> =\n");
      put env call;
      put env "\nin ";
      emit_loop_body env ~tail rest ~leaf ~exit
  | s :: rest ->
      put env "do\n";
      stmt env s;
      put env "\n";
      emit_loop_body env ~tail rest ~leaf ~exit

(* One loop statement: a tail-recursive module function. The site calls
   it with the header's init and the current threaded bindings; every
   exit returns them (the header included), and the site rebinds them
   over the rest of the chain. *)
and emit_loop env ~(tail : bool) ~(leaf : unit -> unit)
    ?(exit : (unit -> unit) -> unit = fun f -> f ()) (loop : Emo_ir.stmt)
    (rest : Emo_ir.stmt list) : unit =
  let header, init, cond, post, body =
    match loop with
    | Emo_ir.While { cond; body; _ } -> (None, None, cond, None, body)
    | Emo_ir.For
        {
          init = Emo_ir.Let { mutable_ = true; name; init };
          cond;
          post;
          body;
          _;
        } ->
        (Some name, Some (name, init), cond, Some post, body)
    | Emo_ir.For { init = _; _ } ->
        failwith "beam: the `for` header binds a `var`"
    | _ -> assert false
  in
  let frees =
    free_expr env cond
      (free_stmts env body
         (match post with Some p -> free_stmt env p [] | None -> []))
  in
  let frees =
    List.filter
      (fun n ->
        List.mem_assoc n env.local_map
        && match header with Some h -> n <> h | None -> true)
      frees
  in
  (* Every live binding threads, not just the loop's own reads: a join
     inside the body may need a binding the loop never reads (one that
     only the code after the loop uses), and the loop function's def is
     self-contained — whatever the body's continuations reference must
     ride the parameters. *)
  let rec live_uniq acc = function
    | [] -> List.rev acc
    | name :: tl ->
        if
          List.mem name acc || temp_key name || List.mem name frees
          || match header with Some h -> name = h | None -> false
        then live_uniq acc tl
        else live_uniq (name :: acc) tl
  in
  let live_names = live_uniq [] (List.map fst env.local_map) in
  let var_names =
    (match header with Some h -> [ h ] | None -> []) @ frees @ live_names
  in
  let n = env.fresh + 1 in
  env.fresh <- n;
  let lname = Printf.sprintf "'__loop_%d'" n in
  let arity = List.length var_names + 2 in
  let saved_map = env.local_map in
  let saved_loops = env.loops in
  let saved_owned = env.owned in
  let saved_unwind = env.unwind in
  let saved_renames = env.renames in
  let before = Buffer.length env.buf in
  let param_of = List.map (fun name -> (name, thread_var env name)) var_names in
  let done_param = fresh_temp env "done" in
  let unwind_param = fresh_temp env "unwind" in
  env.loops <- (lname, var_names, Some unwind_param, post) :: env.loops;
  (* The loop frame owns every claim its threaded parameters carry: a
     site claim transfers with the initial call, and a value the site
     holds no claim on (the `for` header's fresh init, a cell key, a
     borrowed binding) is retained once for the loop. The thread leaf
     carries the claims on to the next turn and the exit tuple returns
     them; the site takes every one back (below). Claims the enclosing
     frame holds outside the threading ride a runtime list in the loop's
     unwind parameter, released only when a `return` unwinds through the
     loop. *)
  let site_var_by_name =
    List.filter_map
      (fun (name, p) ->
        match List.assoc_opt name saved_map with
        | Some v -> Some (name, v, p)
        | None -> None)
      param_of
  in
  let site_var_of = List.map (fun (_, site, p) -> (site, p)) site_var_by_name in
  let transfer_vars =
    List.filter_map
      (fun (_, site, _) ->
        if List.mem site saved_owned then Some site else None)
      site_var_by_name
  in
  let loop_unwind_arg =
    unwind_list_code
      (List.filter (fun v -> not (List.mem v transfer_vars)) saved_owned)
      saved_unwind
  in
  env.owned <- List.map snd param_of;
  env.unwind <- Some unwind_param;
  env.renames <- site_var_of @ saved_renames;
  let exit_value =
    match var_names with
    | [] -> "'ok'"
    | ws ->
        "{"
        ^ String.concat "," (List.map (fun name -> List.assoc name param_of) ws)
        ^ "}"
  in
  put env
    (Printf.sprintf "%s/%d =\n    fun (%s) ->\n" lname arity
       (String.concat ", "
          (List.map snd param_of @ [ unwind_param; done_param ])));
  put env (Printf.sprintf "\tcase %s of\n" done_param);
  (* the done arm and the finished arm answer the exit tuple — the
     frame's own claims release first, the pool drains, the params'
     claims ride the tuple out *)
  put env
    (Printf.sprintf "\t  <'true'> when 'true' -> %s%s\n" env.drain_txt
       exit_value);
  put env ("\t  <'false'> when 'true' ->\n\t    " ^ env.drain_txt ^ "case ");
  expr env cond;
  put env " of\n";
  put env "\t      <'true'> when 'true' ->\n\t";
  let emit_thread_case () =
    (* the fall-through leaf: this iteration's final bindings ride the
       recursive call; its bindings scope to this case, so the map
       restores after. The body's claims release here — the iteration's
       boundary — except the ones a rebound threading carries (a
       shadowed `var` rebinds per iteration and its claim rides the
       tuple to the next iteration). *)
    let saved_leaf = env.local_map in
    let current =
      List.map
        (fun name ->
          match List.assoc_opt name env.local_map with
          | Some v -> v
          | None -> failwith ("beam: unbound loop var " ^ name))
        var_names
    in
    let carried = List.filter (fun v -> List.mem v env.owned) current in
    let rebound = List.map (fun name -> thread_var env name) var_names in
    env.owned <- List.filter (fun v -> not (List.mem v carried)) env.owned;
    List.iter
      (fun v -> put env (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v))
      env.owned;
    (* the carried claims ride the tuple into the next iteration's
       parameters — untracked from here, the loop frame's own list is
       empty again (the rebound variables live inside this arm's
       scope) *)
    env.owned <- [];
    put env ("\t\t" ^ env.drain_txt ^ "case {");
    put env (String.concat "," current);
    put env "} of\n\t          <{";
    put env (String.concat "," rebound);
    put env "}> when 'true' ->\n\t\t    ";
    (* the post reads the rebound header, not the parameter *)
    List.iter2
      (fun name r -> env.local_map <- (name, r) :: env.local_map)
      var_names rebound;
    let carried_post_var =
      match post with
      | Some (Emo_ir.Assign_var { name; _ }) ->
          let cur = List.assoc name (List.combine var_names current) in
          let rb = List.assoc name (List.combine var_names rebound) in
          if List.mem cur carried then Some rb else None
      | _ -> None
    in
    let rebound_written = match rebound with _ :: ws -> ws | [] -> [] in
    (match post with
    | Some (Emo_ir.Assign_var { name; value; _ }) ->
        let value_code = assign_value_code env name value in
        let v = fresh_var env name in
        put env (Printf.sprintf "let <%s> =\n" v);
        put env (retain_wrap_code value.Emo_ir.ety value_code);
        (* the post's value claims a ride to the next iteration: its
           claim transfers with the jump, the replaced header's carried
           claim releases here — inside the let's body, after the value *)
        put env "\nin ";
        (match carried_post_var with
        | Some old ->
            put env (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " old)
        | None -> ());
        List.iter
          (fun w ->
            if w <> v then
              put env (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " w))
          env.owned;
        env.owned <- [];
        emit_loop_jump_args env lname (v :: rebound_written) "'false'"
    | Some _ -> failwith "beam: this `for` post clause"
    | None -> emit_loop_jump_args env lname rebound "'false'");
    put env "\n\t        end";
    env.local_map <- saved_leaf
  in
  emit_loop_body env ~tail:true body ~leaf:emit_thread_case;
  put env "\n";
  (* the finished arm: the body's claims released at the leaf above;
     whatever the frame still holds releases before the exit tuple *)
  put env "\t      <'false'> when 'true' -> ";
  List.iter
    (fun v -> put env (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v))
    env.owned;
  put env (Printf.sprintf "%s\n" exit_value);
  put env "\t    end\n";
  put env "\tend";
  env.owned <- [];
  let slice = Buffer.sub env.buf before (Buffer.length env.buf - before) in
  Buffer.truncate env.buf before;
  Buffer.add_string env.loops_buf slice;
  Buffer.add_string env.loops_buf "\n\n";
  env.local_map <- saved_map;
  env.loops <- saved_loops;
  env.renames <- saved_renames;
  (* the enclosing frame's claims view comes back before the site: the
     initial call's transfers and the exit-tuple rebindings mutate the
     enclosing frame's own list, not the loop frame's (which ended
     empty above) *)
  env.owned <- saved_owned;
  env.unwind <- saved_unwind;
  (* the site: the initial call, its exit value rebound over the rest *)
  let emit_initial_call () =
    put env (Printf.sprintf "apply %s/%d (" lname arity);
    let sep = ref false in
    let comma () = if !sep then put env ", " else sep := true in
    (match init with
    | Some (_, e) ->
        comma ();
        (* the header's value claims at the site — the claim rides the
           call into the loop and comes back with the exit tuple *)
        put env (retain_wrap_code e.Emo_ir.ety (expr_block env e))
    | None -> ());
    List.iter
      (fun name ->
        comma ();
        match List.assoc_opt name env.local_map with
        | Some v ->
            if List.mem v transfer_vars then (
              (* a threaded value the site holds a claim on transfers:
                 the claim rides the call *)
              put env v;
              env.owned <- List.filter (fun w -> w <> v) env.owned)
            else
              (* a value the site holds no claim on — a cell key, a
                 borrowed binding, a fresh header — gets one for the
                 loop so the exit tuple always carries a claim back *)
              put env (Printf.sprintf "apply 'emo_tag_retain'/1 (%s)" v)
        | None -> failwith ("beam: unbound loop var " ^ name))
      (match header with Some _ -> List.tl var_names | None -> var_names);
    comma ();
    put env loop_unwind_arg;
    comma ();
    put env "'false')"
  in
  if var_names = [] then (
    put env "do\n";
    emit_initial_call ();
    put env "\n";
    if rest = [] then leaf () else emit_loop_body env ~tail rest ~leaf ~exit)
  else (
    put env "case ";
    emit_initial_call ();
    put env " of\n\t  <{";
    let saved_site = env.local_map in
    let rebound = List.map (fun name -> thread_var env name) var_names in
    put env (String.concat "," rebound);
    put env "}> when 'true' ->\n";
    (* the exit tuple hands every threaded claim back: each value the
       loop returns holds a claim — the transferred site claim, the
       header's, or the one minted at the call — so the site re-owns
       every rebound binding without a second retain. The additions
       scope to this arm — the rest chain (and the enclosing leaf)
       releases them inside it, so the enclosing frame's own view
       restores after. *)
    List.iter (fun r -> env.owned <- r :: env.owned) rebound;
    (* inside this arm each threaded name wears its rebound variable:
       a rule holding the site's names (a threaded arm's pre-statement
       claims) reaches the claim through this last hop — without it the
       leaf took `args` coming back from a nested loop for a binding the
       arm gained and released it (template_demo's parse_pipe_toks read
       the dropped builder's rows) *)
    let saved_site_renames = env.renames in
    List.iter2
      (fun name r ->
        match
          List.find_map
            (fun (n, site, _) -> if n = name then Some site else None)
            site_var_by_name
        with
        | Some site -> env.renames <- (site, r) :: env.renames
        | None -> ())
      var_names rebound;
    if rest = [] then leaf () else emit_loop_body env ~tail rest ~leaf ~exit;
    (* the additions' claims were released or carried by the leaf that
       fired inside the arm; drop them from this frame's view without
       resurrecting anything the leaf already settled *)
    env.owned <- List.filter (fun v -> not (List.mem v rebound)) env.owned;
    env.renames <- saved_site_renames;
    (* the pattern bindings scope to this arm *)
    env.local_map <- saved_site;
    put env "\nend")

(* ---- Receive gates ----

   BEAM's selective receive IS the semantics: non-matching messages stay
   in the mailbox. Each branch's bindings unpack at the body's door: the
   send packed every Bytes in the message as the raw buffer, because the
   tag's process-dictionary entry stayed behind in the sender — the
   unpack re-registers the buffer under this process's own keys. (A
   guard runs before the lets, so a guard dereferencing a sent Bytes's
   methods stays in the cannot-cross class's shadow — guards read
   patterns, not buffers, in practice.)

   The gate is one top-level function so the poll can re-enter it: its
   parameters carry every binding live at the receive (the loop
   continuations' threading), because the hoisted body leaves this
   function's scope. A parameter is in-only, so what a branch does to a
   binding stays inside the gate unless the gate answers it. When a
   branch rebinds a binding the site holds live, every branch's
   fall-through answers the tuple of those names' final values and the
   site rebinds the names from it — the threaded `if`'s protocol across
   the hoisted function. Without it the rebind never reached the site:
   a loop counting into a `var` inside its receive never saw the counter
   move and ran into the E3012 once the sender fell silent. A jump is the
   other thing a branch does that the site must see: a break or a
   continue answers a marker the gate carries out the same way, and the
   site makes the loop's call (emit_loop_marker, emit_recv_answering). *)

(* The names a receive's branches rebind and the site holds live — the
   walk an `if` takes too (assigned_names): a `var` a branch assigns,
   `self` through a field set. Each one threads out of the gate. *)
and recv_moved env (s : Emo_ir.stmt) : string list =
  unique_names
    (List.filter (fun n -> List.mem_assoc n env.local_map) (assigned_names s))

(* Whether a break or a continue in a branch would come back out through
   the receive's gate as a jump marker: one written right in the branch,
   under an `if`, or inside a nested receive (whose own site hands the
   marker on). A loop's jumps stay its own — a loop entered inside the
   gate is called from the gate itself. A `case` arm's jump counts too,
   so the receive takes the woven shape and the body weaver refuses it
   at the build by its own sentence (a `case` arm cannot weave the tail
   chain) — where the plain gate built it and ran into the E3012. *)
and recv_jumps (branches : Emo_ir.branch list) : bool =
  let rec goes (xs : Emo_ir.stmt list) =
    List.exists
      (fun s ->
        match s with
        | Emo_ir.Break | Emo_ir.Continue -> true
        | Emo_ir.If { then_; else_; _ } -> goes then_ || goes else_
        | Emo_ir.Case { branches; _ } | Emo_ir.Receive { branches } ->
            List.exists (fun (b : Emo_ir.branch) -> goes b.Emo_ir.body) branches
        | _ -> false)
      xs
  in
  List.exists (fun (b : Emo_ir.branch) -> goes b.Emo_ir.body) branches

(* One receive's gate fun, emitted into the loop functions' buffer (the
   poll re-enters it by name, so it lives at module scope). [moved]
   names the bindings the branches rebind; [weave] picks the branch
   body's weaver — the plain statement chain, or the tail chain whose
   leaf answers the moved names' tuple (empty when a branch only jumps).
   Answers the gate's atom, its arity, the site's argument text after
   the deadlock ref, and — per moved name — the variable the name wears
   at the site and whether the site's frame holds that variable's
   claim. *)
and emit_recv_gate env (branches : Emo_ir.branch list) (moved : string list)
    ~(weave : bool) : string * int * string * (string * string * bool) list =
  let rec live_uniq acc = function
    | [] -> List.rev acc
    | name :: tl ->
        if List.mem name acc || temp_key name || List.mem name tl then
          live_uniq acc tl
        else live_uniq (name :: acc) tl
  in
  let live = live_uniq [] (List.map fst env.local_map) in
  (* saved before the parameters are minted: fresh_var pushes its name
     onto the map, and the restore below must answer the enclosing
     function's own bindings, not the gate's *)
  let saved = env.local_map in
  let saved_owned = env.owned in
  let saved_unwind = env.unwind in
  let saved_loops = env.loops in
  let moved_here =
    List.map
      (fun name ->
        let v = List.assoc name env.local_map in
        (name, v, List.mem v saved_owned))
      moved
  in
  let param_of = List.map (fun name -> (name, thread_var env name)) live in
  let gate_unwind_param = fresh_temp env "unwind" in
  let n3 = env.fresh + 1 in
  env.fresh <- n3;
  let recv_gate = Printf.sprintf "'__recv_gate_%d'" n3 in
  let arity = 1 + List.length param_of + 1 in
  (* the claims the site holds on the moved names ride the call: the gate
     frame owns them under its parameters, so a branch's tail releases
     the value a rebind replaced and the answer carries the others back
     — the loop's own hand-off (emit_loop) *)
  let inherited =
    List.filter_map
      (fun (name, _, owns) ->
        if owns then List.assoc_opt name param_of else None)
      moved_here
  in
  let before_gate = Buffer.length env.buf in
  let gate_param_args =
    String.concat ""
      (List.map (fun (_, v) -> ", " ^ v) param_of @ [ ", " ^ gate_unwind_param ])
  in
  put env
    (Printf.sprintf "%s/%d =\n    fun (_dlref%s) ->\n" recv_gate arity
       gate_param_args);
  put env "receive\n";
  env.local_map <- param_of;
  (* a jump written in a branch answers the marker while the gate is on
     the stack (jump_in_gate) *)
  env.recv_gates <- List.length env.loops :: env.recv_gates;
  (* a gate's branch return must release the encompassing frame's
     non-transferred claims too; [gate_unwind_param] carries the value
     list, and an enclosing loop's unwind parameter is not in scope in
     this gate function (only a loop entered inside the gate keeps one) *)
  env.unwind <- Some gate_unwind_param;
  env.loops <-
    List.map (fun (l, vs, _, post) -> (l, vs, None, post)) saved_loops;
  List.iter
    (fun b ->
      (* each branch from the gate's own parameters, as the `if`'s arms,
         and from the gate frame's own claims — what its branches create
         and the moved names' transferred claims, nothing more: every
         other live parameter is the site's borrow, while
         [gate_unwind_param] carries the site's non-transferred claims
         for a `return`. The list re-arms per clause, because each
         clause's tail empties it. The unpack claims
         its value for the binding and the packed form's own claim
         releases right after — the pair that keeps a message's minted
         keys alive until the receiver holds them. *)
      env.owned <- inherited;
      env.local_map <- param_of;
      put env "  <";
      emit_pattern env b.Emo_ir.pattern;
      put env "> ";
      (match b.Emo_ir.guard with
      | Some g ->
          put env "when ";
          guard_expr env g;
          put env " ->\n"
      | None -> put env "when 'true' ->\n");
      put env "do apply 'emo_blocked_unmark'/1 (call 'erlang':'self'()) ";
      let bound = ref [] in
      List.iter
        (fun name ->
          match List.assoc_opt name env.local_map with
          | Some old ->
              let nv = fresh_var env name in
              put env
                (Printf.sprintf
                   "let <%s> = apply 'emo_tag_retain'/1 (apply \
                    'emo_msg_unpack'/1 (%s)) in\n\
                    do apply 'emo_msg_release_packed'/1 (%s) "
                   nv old old);
              (* the claim rides the gate frame's owned list, so a
                 `return` fired inside the arm — whose protocol releases
                 env.owned before the throw — releases it the same way the
                 normal arm end does *)
              bound := nv :: !bound;
              env.owned <- nv :: env.owned
          | None -> ())
        (pattern_bound_names b.Emo_ir.pattern);
      if weave then (
        (* the woven gate: the body is a tail chain whose fall-through
           leaf is the answer tuple, so the tuple lands inside the last
           binding's scope (emit_threaded_body's trick) — the moved
           names' final variables are the body's own lets, and a branch
           that only jumps answers the empty tuple. The leaf releases
           everything the gate frame owns except the riders: the
           unpacked bindings, what the body gained, and a rebound name's
           incoming value (the loop's thread-leaf rule); the riders'
           claims ride the tuple to the site. A `return`, a jump, or a
           raise leaves by its own path and never reaches a leaf. The
           tail chain is also what puts a jump in an arm's tail, where
           the marker it answers is the arm's own value. *)
        let saved_arm = env.local_map in
        emit_loop_body env ~tail:true b.Emo_ir.body ~leaf:(fun () ->
            let riders =
              List.map (fun name -> List.assoc name env.local_map) moved
            in
            List.iter
              (fun v ->
                if not (List.mem v riders) then
                  put env
                    (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v))
              env.owned;
            put env ("{" ^ String.concat ", " riders ^ "}");
            env.owned <- []);
        env.local_map <- saved_arm)
      else
        (* the plain gate: the branch's claims release at the chain's
           deepest tail, through the exit — a post-hoc `chain in releases`
           would be a second `in` for the chain's innermost let (Core
           Erlang gives a let exactly one), which erlc refuses. A `return`
           from inside the arm throws past the tail; its own protocol
           releases env.owned before the throw, and the unpacked bindings
           ride that list, so the branch's claims go either way; the
           enclosing frame's non-transferred claims ride the gate's
           unwind list and release there too. A raise skips everything
           the same way. *)
        stmts env b.Emo_ir.body ~exit:(fun inner ->
            let before_body = Buffer.length env.buf in
            inner ();
            let body_text =
              Buffer.sub env.buf before_body
                (Buffer.length env.buf - before_body)
            in
            Buffer.truncate env.buf before_body;
            (* the plain gate answers the body's value; the unpacked
               bindings' claims release before it *)
            match !bound with
            | [] -> put env body_text
            | _ ->
                let bv = fresh_var env "__armv" in
                let releases =
                  !bound
                  |> List.map (fun v ->
                      Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v)
                  |> String.concat ""
                in
                put env
                  ("let <" ^ bv ^ "> =\n" ^ body_text ^ "\nin " ^ releases ^ " "
                 ^ bv));
      (* the clause's claims died with its tail (or with a return's own
         protocol); the next clause starts clean *)
      env.owned <- [];
      put env "\n")
    branches;
  env.recv_gates <- List.tl env.recv_gates;
  env.local_map <- saved;
  env.owned <- saved_owned;
  env.unwind <- saved_unwind;
  env.loops <- saved_loops;
  (* the mark persists through the wait: it goes down only at a matching
     delivery (the send's unmark), a consumed branch (the door's
     unmark), or the process's exit (emo_unreg). The poll's false arm
     therefore re-enters the gate without unmarking — the re-entry
     rescans the mailbox first, so a message that landed in the wait is
     consumed, never declared dead. The recursion rides the gate's own
     parameters. *)
  put env
    "after 1 ->\n\
    \    case apply 'emo_blocked_mark'/0 () of\n\
     \t  <'true'> when 'true' -> {'emo_deadlock', _dlref, call \
     'ets':'info'('emo_blocked', 'size')}\n\
     \t  <'false'> when 'true' -> ";
  put env
    (Printf.sprintf "apply %s/%d (_dlref%s)" recv_gate arity gate_param_args);
  put env "\n\t     end";
  (* the gate's slice joins the loop functions at the top level; the
     statement's own position binds the deadlock ref, tail-calls the
     gate, and raises the E3012 in plain statement context *)
  let gate_slice =
    Buffer.sub env.buf before_gate (Buffer.length env.buf - before_gate)
  in
  Buffer.truncate env.buf before_gate;
  Buffer.add_string env.loops_buf gate_slice;
  Buffer.add_string env.loops_buf "\n\n";
  let moved_transfer_vars =
    List.filter_map
      (fun (_, sv, owns) -> if owns then Some sv else None)
      moved_here
  in
  let gate_unwind_arg =
    unwind_list_code
      (List.filter (fun v -> not (List.mem v moved_transfer_vars)) saved_owned)
      saved_unwind
  in
  let args =
    String.concat ""
      (List.map
         (fun name ->
           match List.assoc_opt name env.local_map with
           | Some v -> ", " ^ v
           | None -> failwith ("beam: unbound recv var " ^ name))
         live
      @ [ ", " ^ gate_unwind_arg ])
  in
  (recv_gate, arity, args, moved_here)

(* The site's head under either shape: the deadlock ref, the gate's
   call, and the deadlock arm — the E3012 raised in plain statement
   context, never inside the receive's after-arm (the operator doors'
   proven shape). The caller writes the arm that follows and the `end`. *)
and recv_site_head
    (gate : string * int * string * (string * string * bool) list) : string =
  let recv_gate, arity, args, _ = gate in
  Printf.sprintf
    "let <_dlref> = call 'erlang':'make_ref'()\n\
     in let <_recv_r> = apply %s/%d (_dlref%s)\n\
     in case _recv_r of\n\
     \t  <{'emo_deadlock', _r2, _n}> when call 'erlang':'=:='(_r2, _dlref) ->\n\
     \t      apply 'emo_runtime_fail'/1\n\
     \t\t(call 'erlang':'iolist_to_binary'\n\
     \t\t\t([\"all \",\n\
     \t\t\t  call 'erlang':'integer_to_binary'(_n),\n\
     \t\t\t  \" waiting processes are blocked; no message will ever arrive\"]))\n"
    recv_gate arity args

(* The plain shape: no branch rebinds a binding live at the site and
   none holds a jump, so the gate's answer carries nothing the site
   reads — the statement is an effect here and the answer arm answers
   'ok'. *)
and emit_recv_plain env (branches : Emo_ir.branch list) : unit =
  let gate = emit_recv_gate env branches [] ~weave:false in
  put env (recv_site_head gate);
  put env "\t  <_other> when 'true' -> 'ok'\nend"

(* The answering shape: a branch rebinds a binding live at the site, or
   holds a break or a continue, so the gate's answer carries something
   the site acts on. [rest] — the remainder of the statement chain —
   is emitted inside the answer arm, so a rebinding scopes over it and
   a jump's call sits in the arm's tail. The claims the site holds on
   the moved names transferred into the gate with its call
   (emit_recv_gate), so the arm takes back what the answer carries and
   nothing here releases the site's variables. *)
and emit_recv_answering env (s : Emo_ir.stmt) ~(rest : unit -> unit) : unit =
  let branches, moved =
    match s with
    | Emo_ir.Receive { branches } -> (branches, recv_moved env s)
    | _ ->
        failwith
          "beam: emit_recv_answering on a statement that is not a receive"
  in
  let jumps = recv_jumps branches in
  let ((_, _, _, moved_here) as gate) =
    emit_recv_gate env branches moved ~weave:true
  in
  put env (recv_site_head gate);
  let saved_map = env.local_map in
  let saved_renames = env.renames in
  (if jumps then
     (* a jump marker a branch answered: the loop's threaded values ride
       it, and this frame — the loop activation the jump leaves, or the
       gate a nested receive sits in — gives up every claim that does
       not ride before the marker goes on *)
     match env.loops with
     | (lname, var_names, _, _) :: _ ->
         let keep =
           List.filter_map (fun n -> List.assoc_opt n env.local_map) var_names
         in
         env.fresh <- env.fresh + 1;
         let jargs =
           List.init (List.length var_names) (fun i ->
               Printf.sprintf "_j%d_%d" i env.fresh)
         in
         put env
           (Printf.sprintf "\t  <{'emo_jump', _jdone, {%s}}> when 'true' ->\n"
              (String.concat ", " jargs));
         List.iter
           (fun v ->
             if not (List.mem v keep) then
               put env (Printf.sprintf "do apply 'emo_tag_release'/1 (%s) " v))
           env.owned;
         if jump_in_gate env then
           (* this site is inside a gate as well: the marker is the
             branch's answer here, and the site that has the loop makes
             the call *)
           put env "\t      _recv_r\n"
         else (
           put env "\t      ";
           emit_loop_jump_args env lname jargs "_jdone";
           put env "\n")
     | [] ->
         failwith
           "beam: a jump inside a receive with no loop around the receive");
  (* minted at the site, where each name still wears its site variable:
     a cell key's rebound variable joins the cells the same way *)
  let rebound = List.map (fun name -> thread_var env name) moved in
  put env ("\t  <{" ^ String.concat ", " rebound ^ "}> when 'true' ->\n");
  List.iter2
    (fun (_, sv, owns) r ->
      if owns then (
        (* the claim left the site's view with the call; the answer
           hands it back under the rebound variable *)
        env.owned <- List.filter (fun w -> w <> sv) env.owned;
        env.owned <- r :: env.owned);
      (* a rule minted further out that names the site's variable
         reaches the claim through the rebound one, the loop site's own
         last hop *)
      env.renames <- (sv, r) :: env.renames)
    moved_here rebound;
  rest ();
  (* the additions' claims were released or carried by the exit that ran
     inside the arm; drop them from this frame's view without
     resurrecting anything that exit already settled *)
  env.owned <- List.filter (fun v -> not (List.mem v rebound)) env.owned;
  env.renames <- saved_renames;
  (* the rebound variables scope to this arm *)
  env.local_map <- saved_map;
  put env "\n\tend"

(* ---- Guard expressions ----

   Core guards admit calls only (no apply/let/case), so a guard lowers
   through a restricted emitter: raw comparisons and boolean operators
   over variables and constants. Comparisons use the BEAM term order —
   for the numeric/string guards the checker admits, that is exactly
   the interpreter's result. *)

(* ---- Patterns ----

   Every Emo pattern maps directly onto a Core pattern: enum members
   become their tagged tuples, literals become literal patterns
   (strings as per-byte binary patterns), bindings become fresh
   variables. *)

and emit_pattern env (p : Emo_ast.pattern) : unit =
  match p.Emo_ast.pattern_desc with
  | Emo_ast.Wildcard ->
      (* Core Erlang has no wildcard: every `_` is a variable, so two in
         one pattern must carry distinct names *)
      put env (fresh_var env "_")
  | Emo_ast.Pattern_binding name ->
      let v = fresh_var env name in
      put env v
  | Emo_ast.Pattern_literal (L_int n) -> put env (Int64.to_string n)
  | Emo_ast.Pattern_literal (L_byte n) ->
      put env (Printf.sprintf "{'emo_byte', %d}" n)
  | Emo_ast.Pattern_literal (L_bool b) ->
      put env (if b then "'true'" else "'false'")
  | Emo_ast.Pattern_literal (L_char c) -> put env (char_lit c)
  | Emo_ast.Pattern_literal (L_string str) -> put env (binary_lit str)
  | Emo_ast.Pattern_literal (L_float f) -> put env (float_lit f)
  | Emo_ast.Enum_member (t, m) ->
      put env (Printf.sprintf "{'emo_enum', %s, %s}" (atom t) (atom m))
  | Emo_ast.Enum_member_shorthand _ ->
      failwith "an enum member shorthand reached beam unresolved"
  | Emo_ast.Tuple_pattern ps ->
      put env "{";
      List.iteri
        (fun i sub ->
          if i > 0 then put env ", ";
          emit_pattern env sub)
        ps;
      put env "}"

(* ---- The runtime ----

   Fixed Core Erlang defs prepended to every module: arithmetic with
   the interpreter's masked i64 wrap-around, numeric/string add,
   comparisons via structural equality on tagged values, and to_str/
   strcat for println and interpolation. Raw text — this code never
   varies per program. *)

and guard_expr env (x : Emo_ir.expr) : unit =
  match x.Emo_ir.desc with
  | Var name -> (
      match List.assoc_opt name env.local_map with
      | Some v when List.mem v env.cells ->
          put env "apply 'emo_cell_get'/1 (";
          put env v;
          put env ")"
      | Some v -> put env v
      | None -> failwith ("beam: unbound guard local " ^ name))
  | Const (L_int n) -> put env (Int64.to_string n)
  | Const (L_float f) -> put env (float_lit f)
  | Const (L_bool b) -> put env (if b then "'true'" else "'false'")
  | Const (L_char c) -> put env (char_lit c)
  | Const (L_string s) -> put env (binary_lit s)
  | Binary (op, l, r) ->
      let raw =
        match op with
        | Emo_ast.Lt -> "'<'"
        | Emo_ast.Le -> "'=<'"
        | Emo_ast.Gt -> "'>'"
        | Emo_ast.Ge -> "'>='"
        | Emo_ast.Eq -> "'=='"
        | Emo_ast.Ne -> "'/='"
        | Emo_ast.And -> "'andalso'"
        | Emo_ast.Or -> "'orelse'"
        | Emo_ast.Add -> "'+'"
        | Emo_ast.Sub -> "'-'"
        | Emo_ast.Mul -> "'*'"
        | Emo_ast.Div -> "'div'"
        | Emo_ast.Mod -> "'rem'"
        | Emo_ast.Bit_and -> "'band'"
        | Emo_ast.Bit_or -> "'bor'"
        | Emo_ast.Bit_xor -> "'bxor'"
        | Emo_ast.Shl -> "'bsl'"
        | Emo_ast.Shr -> "'bsr'"
      in
      put env ("call 'erlang':" ^ raw ^ "(");
      guard_expr env l;
      put env ", ";
      guard_expr env r;
      put env ")"
  | Unary (Emo_ast.Not, x) ->
      put env "call 'erlang':'not'(";
      guard_expr env x;
      put env ")"
  | Unary (Emo_ast.Neg, x) ->
      put env "call 'erlang':'-'(";
      guard_expr env x;
      put env ")"
  | Unary (Emo_ast.Bit_not, x) ->
      put env "call 'erlang':'bnot'(";
      guard_expr env x;
      put env ")"
  | _ ->
      raise
        (Emo_ir.Lower_error
           "beam: guard expressions are limited to comparisons, \
            boolean             operators, and constants on this target")

(* ---- The gradual operators' refusal ----

   The kind dispatches (emo_add, emo_band, emo_lt, …) raise the bare
   {'emo_bad_type', A, B} tag on a mixed pair — a dispatch has no operator
   to speak of — so every operator reaches its dispatch through a door
   that names it, and the door answers the interpreter's own sentence
   (E3001): the operator, the rule, and both kinds. The doors and the
   type names are written out here rather than by hand: one shape, twenty-
   one names, and every string rides as the per-byte binary literal the
   rest of the runtime takes.

   The sentence travels as an {'emo_runtime_error', Bin} error. The
   root's wrapper announces it the way the c target does — `runtime
   error: …` on standard error, exit 70 — and a spawned process dies on
   it as on any error, the root going on. The target had no clean
   runtime refusal before this: every one was an Erlang crash report,
   and the other refusals still are. *)

let gradual_op_doors : (string * int * string * string) list =
  [
    ("add", 2, "+", "two numbers or two strings");
    ("byte_add", 2, "+", "two numbers or two strings");
    ("sub", 2, "-", "two numbers");
    ("byte_sub", 2, "-", "two numbers");
    ("mul", 2, "*", "two numbers");
    ("byte_mul", 2, "*", "two numbers");
    ("div", 2, "/", "two numbers");
    ("mod", 2, "%", "two numbers");
    ("lt", 2, "<", "two numbers");
    ("le", 2, "<=", "two numbers");
    ("gt", 2, ">", "two numbers");
    ("ge", 2, ">=", "two numbers");
    ("band", 2, "&", "two Int64s or two Bytes");
    ("bor", 2, "|", "two Int64s or two Bytes");
    ("bxor", 2, "^", "two Int64s or two Bytes");
    ("shl", 2, "<<", "two Int64s or two Bytes");
    ("shr", 2, ">>", "two Int64s or two Bytes");
    ("byte_shl", 2, "<<", "two Int64s or two Bytes");
    ("not", 1, "!", "a Bool");
    ("neg", 1, "-", "a number");
    ("bnot", 1, "~", "an Int64");
    ("byte_bnot", 1, "~", "an Int64");
  ]

let param_check_fail (items : string) : string =
  Printf.sprintf
    "call 'erlang':'error'({'emo_runtime_error', call \
     'erlang':'iolist_to_binary'([%s])})"
    items

let param_check_source : string =
  let tag1 t = Printf.sprintf "<{'%s', _ka}> when 'true'" t in
  let kind_shapes : (string * string list) list =
    [
      ("Int64", [ "<_kp> when call 'erlang':'is_integer'(_kp)" ]);
      ("Byte", [ tag1 "emo_byte" ]);
      ("Float64", [ "<_kp> when call 'erlang':'is_float'(_kp)" ]);
      ("Bool", [ "<'true'> when 'true'"; "<'false'> when 'true'" ]);
      ("Char", [ tag1 "emo_char" ]);
      ("String", [ "<_kp> when call 'erlang':'is_binary'(_kp)" ]);
      ("Bytes", [ tag1 "emo_bytes" ]);
      ( "Pid",
        [
          "<{'emo_pid', _ka, _kb}> when 'true'";
          "<_kp> when call 'erlang':'is_pid'(_kp)";
        ] );
      ("Array", [ tag1 "emo_array"; "<_kp> when call 'erlang':'is_list'(_kp)" ]);
      ("List", [ tag1 "emo_list" ]);
      ("Map", [ tag1 "emo_map" ]);
      ("Box", [ "<_kp> when call 'erlang':'is_reference'(_kp)" ]);
      ("Atomic", [ tag1 "emo_atomic"; tag1 "emo_atomic_bytes" ]);
      ("ArrayBuilder", [ tag1 "emo_builder" ]);
      ("TcpConn", []);
      ("TcpListener", []);
      ("UdpSocket", []);
    ]
  in
  let prefix =
    String.concat ", "
      [
        binary_lit "argument `";
        "_pname";
        binary_lit "` expects ";
        "_expected";
        binary_lit ", got ";
      ]
  in
  let fail_generic = param_check_fail (prefix ^ ", _got") in
  let fail_tup =
    let tup_prefix =
      String.concat ", "
        [
          binary_lit "argument `";
          "_pname";
          binary_lit "` expects ";
          "_expected";
          binary_lit ", got a tuple of ";
        ]
    in
    param_check_fail
      (tup_prefix
     ^ ", call 'erlang':'integer_to_binary'(call 'erlang':'tuple_size'(_v)), "
     ^ binary_lit " elements")
  in
  let tuple_branch =
    String.concat "\n"
      [
        "  <-1> when 'true' ->";
        "      case _got of";
        "        <" ^ binary_lit "Tuple" ^ "> when 'true' ->";
        "            case call 'erlang':'=:='(call 'erlang':'tuple_size'(_v), \
         _arity) of";
        "              <'true'> when 'true' -> _v";
        "              <'false'> when 'true' -> " ^ fail_tup;
        "            end";
        "        <_got_other> when 'true' -> " ^ fail_generic;
        "      end";
      ]
  in
  let kind_branches =
    List.mapi
      (fun code name ->
        let shapes = List.assoc name kind_shapes in
        if shapes = [] then
          Printf.sprintf "  <%d> when 'true' -> %s" code fail_generic
        else
          String.concat "\n"
            (Printf.sprintf "  <%d> when 'true' ->" code
             :: "      case _v of"
             :: List.map (fun sh -> "        " ^ sh ^ " -> _v") shapes
            @ [
                "        <_kp_other> when 'true' -> " ^ fail_generic;
                "      end";
              ]))
      Emo_ir.param_kind_names
  in
  String.concat "\n"
    ([
       "'emo_check_param'/5 =";
       "    fun (_v, _pname, _expected, _code, _arity) ->";
       "\tlet <_got> =";
       "\t\tcase _v of";
       "\t\t  <{'emo_atomic_bytes', _ka}> when 'true' -> " ^ binary_lit "Atomic";
       "\t\t  <_gv> when 'true' -> apply 'emo_type_name'/1 (_v)";
       "\t\tend";
       "\tin case _code of";
     ]
    @ [ tuple_branch ] @ kind_branches @ [ "\tend" ])

(* The bounded value rendering the destructured-binding refusal shows:
   the interpreter's brief_value — strings quoted, containers past four
   elements collapsed to their size, enum members qualified. *)
let brief_source : string =
  let lit = binary_lit in
  String.concat "\n"
    [
      "%% Bounded value rendering for binding-mismatch diagnostics.";
      "'emo_brief'/1 =";
      "    fun (_v) ->";
      "\tcase _v of";
      "\t  <{'emo_enum', _n, _m}> when 'true' ->";
      "\t      call 'erlang':'iolist_to_binary'";
      "\t\t([call 'erlang':'atom_to_binary'(_n, 'utf8'), 46, call \
       'erlang':'atom_to_binary'(_m, 'utf8')])";
      "\t  <{'emo_array', _k}> when 'true' ->";
      "\t      apply 'emo_brief_seq'/4 (apply 'emo_array_elems'/1 (_v), [91], \
       [93], " ^ lit "Array" ^ ")";
      "\t  <{'emo_list', _k}> when 'true' ->";
      "\t      apply 'emo_brief_seq'/4 (apply 'emo_list_elems'/1 (_v), \
       [76,105,115,116,91], [93], " ^ lit "List" ^ ")";
      "\t  <{'emo_builder', _k}> when 'true' ->";
      "\t      apply 'emo_brief_seq'/4 (apply 'emo_builder_elems'/1 (_v), \
       [65,114,114,97,121,66,117,105,108,100,101,114,91], [93], " ^ lit "ArrayBuilder"
      ^ ")";
      "\t  <{'emo_bytes', _k}> when 'true' -> " ^ lit "Bytes";
      "\t  <{'emo_atomic', _r}> when 'true' -> " ^ lit "Atomic";
      "\t  <{'emo_atomic_bytes', _r}> when 'true' -> " ^ lit "Atomic";
      "\t  <{'emo_map', _k}> when 'true' -> " ^ lit "Map";
      "\t  <{'emo_pid', _n, _p}> when 'true' -> " ^ lit "Pid";
      "\t  <{'emo_byte', _x}> when 'true' -> call \
       'erlang':'integer_to_binary'(_x)";
      "\t  <{'emo_char', _b}> when 'true' -> _b";
      "\t  <_s> when call 'erlang':'is_binary'(_s) ->";
      "\t      call 'erlang':'iolist_to_binary' (apply 'emo_map_quote'/1 (_s))";
      "\t  <'true'> when 'true' -> " ^ lit "true";
      "\t  <'false'> when 'true' -> " ^ lit "false";
      "\t  <'ok'> when 'true' -> " ^ lit "void";
      "\t  <_i> when call 'erlang':'is_integer'(_i) ->";
      "\t      call 'erlang':'integer_to_binary'(_i)";
      "\t  <_f> when call 'erlang':'is_float'(_f) ->";
      "\t      apply 'emo_float_to_str'/1 (_f)";
      "\t  <_r> when call 'erlang':'is_reference'(_r) -> " ^ lit "Box";
      "\t  <_fn> when call 'erlang':'is_function'(_fn) -> " ^ lit "an arrow block";
      "\t  <_p> when call 'erlang':'is_pid'(_p) -> " ^ lit "Pid";
      "\t  <_l> when call 'erlang':'is_list'(_l) ->";
      "\t      apply 'emo_brief_seq'/4 (_l, [91], [93], " ^ lit "Array" ^ ")";
      "\t  <_t> when call 'erlang':'is_tuple'(_t) ->";
      "\t      case call 'erlang':'tuple_size'(_t) of";
      "\t\t<0> when 'true' -> call 'erlang':'iolist_to_binary'([40, 41])";
      "\t\t<_> when 'true' ->";
      "\t\t    case call 'erlang':'element'(1, _t) of";
      "\t\t      <'emo_inst'> when 'true' -> " ^ lit "an instance";
      "\t\t      <_> when 'true' ->";
      "\t\t\t  apply 'emo_brief_seq'/4";
      "\t\t\t    (call 'erlang':'tuple_to_list'(_t), [40], [41], " ^ lit "Tuple"
      ^ ")";
      "\t\t    end";
      "\t      end";
      "\t  <_other> when 'true' -> apply 'emo_type_name'/1 (_v)";
      "\tend";
      "";
      "'emo_brief_seq'/4 =";
      "    fun (_elems, _open, _close, _what) ->";
      "\tlet <_n> = call 'erlang':'length'(_elems)";
      "\tin case call 'erlang':'>'(_n, 4) of";
      "\t     <'true'> when 'true' ->";
      "\t\t call 'erlang':'iolist_to_binary'";
      "\t\t   ([97, 32, call 'erlang':'integer_to_binary'(_n),";
      "\t\t     45, 101, 110, 100, 45, 101, 108, 101, 109, 101, 110, 116, 32,";
      "\t\t     _what])";
      "\t     <'false'> when 'true' ->";
      "\t\t call 'erlang':'iolist_to_binary'";
      "\t\t   ([_open | apply 'emo_brief_join'/3 (_elems, _close, 1)])";
      "\t   end";
      "";
      "'emo_brief_join'/3 =";
      "    fun (_elems, _close, _first) ->";
      "\tcase _elems of";
      "\t  <[_e | _rest]> when 'true' ->";
      "\t      let <_piece> = apply 'emo_brief'/1 (_e)";
      "\t      in case _first of";
      "\t\t   <1> when 'true' ->";
      "\t\t       [_piece | apply 'emo_brief_join'/3 (_rest, _close, 0)]";
      "\t\t   <_> when 'true' ->";
      "\t\t       [[44, 32], _piece";
      "\t\t\t| apply 'emo_brief_join'/3 (_rest, _close, 0)]";
      "\t\t end";
      "\t  <[]> when 'true' -> _close";
      "\tend";
      "";
    ]

let op_refusal_source : string =
  let lit s = binary_lit s in
  (* (pattern, the name it answers); a Char wears its UTF-8 bytes here,
     so it reads as a String — the target has no Char of its own *)
  let name_arms =
    [
      ("<'true'> when 'true'", "Bool");
      ("<'false'> when 'true'", "Bool");
      ("<'ok'> when 'true'", "Void");
      ("<{'emo_char', _x}> when 'true'", "Char");
      ("<{'emo_byte', _x}> when 'true'", "Byte");
      ("<{'emo_bytes', _k}> when 'true'", "Bytes");
      ("<{'emo_list', _k}> when 'true'", "List");
      ("<{'emo_builder', _k}> when 'true'", "ArrayBuilder");
      ("<{'emo_map', _k}> when 'true'", "Map");
      ("<{'emo_array', _k}> when 'true'", "Array");
      ("<{'emo_atomic', _r}> when 'true'", "Atomic");
      ("<{'emo_atomic_bytes', _r}> when 'true'", "Atomic");
      ("<{'emo_pid', _n, _p}> when 'true'", "Pid");
      ("<_i> when call 'erlang':'is_integer'(_i)", "Int64");
      ("<_f> when call 'erlang':'is_float'(_f)", "Float64");
      ("<_s> when call 'erlang':'is_binary'(_s)", "String");
      ("<_r> when call 'erlang':'is_reference'(_r)", "Box");
      ("<_l> when call 'erlang':'is_list'(_l)", "Array");
      ("<_p> when call 'erlang':'is_pid'(_p)", "Pid");
    ]
  in
  let type_name =
    String.concat "\n"
      ([
         "%% The kind a value wears, by the interpreter's own name.";
         "'emo_type_name'/1 =";
         "    fun (_v) ->";
         "\tcase _v of";
       ]
      @ List.map
          (fun (pat, n) -> Printf.sprintf "\t  %s -> %s" pat (lit n))
          name_arms
      @ [
          "\t  <{}> when 'true' ->";
          lit "Tuple";
          "\t  <{'emo_enum', _n, _m}> when 'true' ->";
          lit "an enum member";
          "\t  <_t> when call 'erlang':'is_tuple'(_t) ->";
          "\t      case call 'erlang':'element'(1, _t) of";
          "\t\t<'emo_inst'> when 'true' ->";
          lit "an instance";
          "\t\t<_> when 'true' ->";
          lit "Tuple";
          "\t      end";
          "\t  <_fn> when call 'erlang':'is_function'(_fn) ->";
          lit "an arrow block";
          "\t  <_other> when 'true' ->";
          lit "value";
          "\tend";
          "";
        ])
  in
  let reporters =
    String.concat "\n"
      [
        "%% The interpreter's own sentence, as a binary.";
        "'emo_mismatch'/4 =";
        "    fun (_op, _expects, _a, _b) ->";
        Printf.sprintf
          "\tcall 'erlang':'iolist_to_binary' ([%s, _op, %s, _expects, %s, \
           apply 'emo_type_name'/1 (_a), %s, apply 'emo_type_name'/1 (_b)])"
          (lit "operator `") (lit "` expects ") (lit ", got ") (lit " and ");
        "";
        "'emo_unary_mismatch'/3 =";
        "    fun (_op, _expects, _a) ->";
        Printf.sprintf
          "\tcall 'erlang':'iolist_to_binary' ([%s, _op, %s, _expects, %s, \
           apply 'emo_type_name'/1 (_a)])"
          (lit "operator `") (lit "` expects ") (lit ", got ");
        "";
        Printf.sprintf
          "%% The logical operators' checked operand: `!` rides it with %s, %s \
           with %s — each side the run actually evaluates is checked as it \
           evaluates."
          (lit "a Bool") (lit "&&") (lit "two Bools");
        "";
        "'emo_bool_checked'/2 =";
        "    fun (_v, _op) ->";
        "\tcase _v of";
        "\t  <'true'> when 'true' -> 'true'";
        "\t  <'false'> when 'true' -> 'false'";
        "\t  <_other> when 'true' ->";
        Printf.sprintf
          "\t      call 'erlang':'error'\n\
           \t\t({'emo_runtime_error', apply 'emo_unary_mismatch'/3 (_op, %s, \
           _other)})"
          (lit "two Bools");
        "\tend";
        "";
        "%% A runtime refusal reaches the root: announce the sentence the way";
        "%%   the c target does, and end the program with 70 — the \
         interpreter's";
        "%%   own exit for it. The write is the port's own, so nothing is left";
        "%%   in a buffer when the halt comes.";
        "'emo_no_method'/2 =";
        "    fun (_v, _name) ->";
        "\tcall 'erlang':'error'";
        Printf.sprintf
          "\t  ({'emo_runtime_error',\n\
           \t\t    call 'erlang':'iolist_to_binary'\n\
           \t\t      ([%s, apply 'emo_type_name'/1 (_v), %s, _name, %s])})"
          (lit "`") (lit "` has no method `") (lit "`");
        "";
        "%% The leftover refusal tags render here, at the root's own";
        "%%   catch-all: each family's own words, the interpreter's";
        "%%   shape, one envelope for everything the runtime raises.";
        "'emo_refusal_text'/1 =";
        "    fun (_t) ->";
        "\tcase _t of";
        "\t  <{'emo_runtime_error', _b}> when 'true' -> _b";
        Printf.sprintf
          "\t  <{'emo_no_match', _x}> when 'true' ->\n\
           \t      call 'erlang':'iolist_to_binary'([%s, apply \
           'emo_type_name'/1 (_x), %s])"
          (lit "no `case` branch matched this ")
          (lit " value");
        "\t  <{'emo_binding_mismatch', _m, _v}> when 'true' ->";
        "\t      call 'erlang':'iolist_to_binary'";
        "\t\t([_m, \": the value is \", apply 'emo_brief'/1 (_v)])";
        Printf.sprintf
          "\t  <{'emo_bad_type', _a, _b}> when 'true' ->\n\
           \t      call 'erlang':'iolist_to_binary'([%s, apply \
           'emo_type_name'/1 (_a), %s, apply 'emo_type_name'/1 (_b)])"
          (lit "a runtime kind mismatch: ")
          (lit " and ");
        Printf.sprintf
          "\t  <{'emo_no_method', _v, _n}> when 'true' ->\n\
           \t      call 'erlang':'iolist_to_binary'([%s, apply \
           'emo_type_name'/1 (_v), %s, call 'erlang':'atom_to_binary'(_n, \
           'utf8'), %s])"
          (lit "`") (lit "` has no method `") (lit "`");
        Printf.sprintf
          "\t  <{'emo_empty_list', _op}> when 'true' ->\n\
           \t      call 'erlang':'iolist_to_binary'([call \
           'erlang':'atom_to_binary'(_op, 'utf8'), %s])"
          (lit " on an empty List");
        Printf.sprintf "\t  <{'emo_bad_substring', _s, _l}> when 'true' -> %s"
          (lit "the byte range is outside the Bytes");
        "\t  <{'emo_builder_index', _i, _n}> when 'true' ->";
        "\t      call 'erlang':'iolist_to_binary'([\"index \", call \
         'erlang':'integer_to_binary'(_i), \" is out of bounds (the length is \
         \", call 'erlang':'integer_to_binary'(_n), \")\"])";
        Printf.sprintf "\t  <{'emo_printf_count', _n}> when 'true' -> %s"
          (lit "printf: the format wants a different argument count");
        Printf.sprintf "\t  <{'emo_printf_wrong', _c, _k}> when 'true' -> %s"
          (lit "printf: the format met a value of the wrong kind");
        Printf.sprintf
          "\t  <{'emo_printf_bad_conversion', _x}> when 'true' -> %s"
          (lit "printf: an unknown conversion");
        Printf.sprintf "\t  <{'emo_no_to_str', _x}> when 'true' -> %s"
          (lit "a value the beam cannot render");
        Printf.sprintf "\t  <{'emo_bad_byte', _x}> when 'true' -> %s"
          (lit "a Byte out of range");
        Printf.sprintf "\t  <{'emo_nan_bits', _x}> when 'true' -> %s"
          (lit "from_bits met a NaN payload");
        Printf.sprintf "\t  <{'emo_cell_gone', _k}> when 'true' -> %s"
          (lit "the Box's cell is gone");
        Printf.sprintf "\t  <{'emo_map_pairs', _x}> when 'true' -> %s"
          (lit "the Map's pairs met a value that is not a Map");
        Printf.sprintf "\t  <{'emo_no_inst', _c}> when 'true' -> %s"
          (lit "the runtime met a class it does not know");
        Printf.sprintf
          "\t  <{'emo_no_array', _x}> when 'true' ->\n\
           \t      call 'erlang':'iolist_to_binary'([%s, apply \
           'emo_type_name'/1 (_x)])"
          (lit "cannot index this ");
        Printf.sprintf
          "\t  <{'emo_no_atomic', _x}> when 'true' ->\n\
           \t      call 'erlang':'iolist_to_binary'([%s, apply \
           'emo_type_name'/1 (_x)])"
          (lit "the Atomic door met a value that is not an Atomic: ");
        Printf.sprintf "\t  <{'emo_bad_utf8', _b}> when 'true' -> _b";
        Printf.sprintf "\t  <{'emo_bad_int64', _b}> when 'true' -> _b";
        Printf.sprintf "\t  <{'emo_empty_sep', _b}> when 'true' -> _b";
        Printf.sprintf "\t  <{'emo_empty_needle', _b}> when 'true' -> _b";
        Printf.sprintf "\t  <{'emo_no_key', _b}> when 'true' -> _b";
        "\t  <_other> when 'true' ->";
        "\t      call 'erlang':'iolist_to_binary'";
        "\t\t(call 'io_lib':'format'(\"internal: ~p\", [_other]))";
        "\tend";
        "";
        "'emo_runtime_fail'/1 =";
        "    fun (_msg) ->";
        Printf.sprintf
          "\tdo call 'file':'write'(call 'erlang':'whereis'('standard_error'), \
           [%s, _msg, %s])"
          (lit "runtime error: ") (lit "\n");
        "\t    call 'erlang':'halt'(70)";
        "";
        "%% An uncaught Emo raise renders the interpreter's sentence and";
        "%%   ends the program with the interpreter's own uncaught exit (1).";
        "%%   The data map appends its debug rendering only when non-empty.";
        "'emo_uncaught_fail'/1 =";
        "    fun (_er) ->";
        Printf.sprintf
          "\tdo call 'file':'write'(call 'erlang':'whereis'('standard_error'),\n\
           \t      [%s, apply 'emo_to_str'/1 (_er), %s])"
          (lit "uncaught exception: ") (lit "\n");
        "\t    call 'erlang':'halt'(1)";
        "";
        "'emo_uncaught_fail'/2 =";
        "    fun (_er, _data) ->";
        "\tlet <_msg> = apply 'emo_to_str'/1 (_er)";
        "\tin let <_body> =";
        "\t     case _data of";
        "\t       <{'emo_map', _k}> when 'true' ->";
        "\t\t   case apply 'emo_map_count'/1 (_k) of";
        "\t\t     <0> when 'true' -> _msg";
        "\t\t     <_> when 'true' ->";
        "\t\t\t call 'erlang':'iolist_to_binary'";
        "\t\t\t   ([_msg, \" (data: \", apply 'emo_map_str'/1 (_data), \")\"])";
        "\t\t   end";
        "\t       <_> when 'true' ->";
        "\t\t   call 'erlang':'iolist_to_binary'";
        "\t\t     ([_msg, \" (data: \", apply 'emo_to_str'/1 (_data), \")\"])";
        "\t     end";
        "\tin do call 'file':'write'(call 'erlang':'whereis'('standard_error'),";
        Printf.sprintf
          "\t\t\t [%s, _body, %s])"
          (lit "uncaught exception: ") (lit "\n");
        "\t       call 'erlang':'halt'(1)";
        "";
        brief_source;
        param_check_source;
        "";
      ]
  in
  let door (name, arity, op, expects) =
    let args =
      String.concat ", " (List.init arity (fun i -> Printf.sprintf "_a%d" i))
    in
    let report =
      if arity = 2 then
        Printf.sprintf "apply 'emo_mismatch'/4 (%s, %s, _x, _y)" (lit op)
          (lit expects)
      else
        Printf.sprintf "apply 'emo_unary_mismatch'/3 (%s, %s, _x)" (lit op)
          (lit expects)
    in
    String.concat "\n"
      ([
         Printf.sprintf "'emo_op_%s'/%d =" name arity;
         Printf.sprintf "    fun (%s) ->" args;
         Printf.sprintf "\ttry apply 'emo_%s'/%d (%s)" name arity args;
         "of";
         "    <_r> -> _r";
         "catch";
         "    <_C, _T, _S> ->";
         "\tcase _T of";
         "\t  <{'emo_bad_type', _x, _y}> when 'true' ->";
         "\t      call 'erlang':'error'";
         "\t\t({'emo_runtime_error',";
       ]
      @ [ Printf.sprintf "\t\t  %s})" report ]
      @ [ "\t  <_other> when 'true' -> call 'erlang':'throw'(_T)"; "\tend"; "" ]
      )
  in
  String.concat "\n"
    ([ "%% ---- The gradual operators' doors ----"; "" ]
    @ [ type_name; reporters ]
    @ List.map door gradual_op_doors)

let rt_source =
  {|
%% The Int64 wrap: the low 64 bits of the bignum (band works in two's
%% complement at any width, so an underflow below the minimum wraps as
%% surely as an overflow above the maximum), read back as signed.
'emo_mask'/1 =
    fun (_v) ->
	let <_u> = call 'erlang':'band'(_v, 18446744073709551615)
	in case call 'erlang':'<'(_u, 9223372036854775808) of
	     <'true'> when 'true' -> _u
	     <'false'> when 'true' ->
		 call 'erlang':'-'(_u, 18446744073709551616)
	   end

'emo_strcat'/2 =
    fun (_a, _b) ->
	#{#<_a>('all',8,'binary',['unsigned'|['big']]),
	  #<_b>('all',8,'binary',['unsigned'|['big']])}#

'emo_type_error'/2 =
    fun (_a, _b) ->
	call 'erlang':'error'({'emo_bad_type', _a, _b})

'emo_to_str'/1 =
    fun (_v) ->
	case _v of
	  <{'emo_char', _b}> when 'true' -> _b
	  <_i> when call 'erlang':'is_integer'(_i) ->
	      call 'erlang':'integer_to_binary'(_i)
	  <_f> when call 'erlang':'is_float'(_f) ->
	      apply 'emo_float_to_str'/1 (_f)
	  <'true'> when 'true' ->
	      #{#<116>(8,1,'integer',['unsigned'|['big']]),
		#<114>(8,1,'integer',['unsigned'|['big']]),
		#<117>(8,1,'integer',['unsigned'|['big']]),
		#<101>(8,1,'integer',['unsigned'|['big']])}#
	  <'false'> when 'true' ->
	      #{#<102>(8,1,'integer',['unsigned'|['big']]),
		#<97>(8,1,'integer',['unsigned'|['big']]),
		#<108>(8,1,'integer',['unsigned'|['big']]),
		#<115>(8,1,'integer',['unsigned'|['big']]),
		#<101>(8,1,'integer',['unsigned'|['big']])}#
	  <'ok'> when 'true' ->
	      #{#<118>(8,1,'integer',['unsigned'|['big']]),
		#<111>(8,1,'integer',['unsigned'|['big']]),
		#<105>(8,1,'integer',['unsigned'|['big']]),
		#<100>(8,1,'integer',['unsigned'|['big']])}#
	  <{'emo_atomic', _r}> when 'true' ->
	      #{#<60>(8,1,'integer',['unsigned'|['big']]),
		#<97>(8,1,'integer',['unsigned'|['big']]),
		#<116>(8,1,'integer',['unsigned'|['big']]),
		#<111>(8,1,'integer',['unsigned'|['big']]),
		#<109>(8,1,'integer',['unsigned'|['big']]),
		#<105>(8,1,'integer',['unsigned'|['big']]),
		#<99>(8,1,'integer',['unsigned'|['big']]),
		#<62>(8,1,'integer',['unsigned'|['big']])}#
	  <{'emo_atomic_bytes', _r}> when 'true' ->
	      #{#<60>(8,1,'integer',['unsigned'|['big']]),
		#<97>(8,1,'integer',['unsigned'|['big']]),
		#<116>(8,1,'integer',['unsigned'|['big']]),
		#<111>(8,1,'integer',['unsigned'|['big']]),
		#<109>(8,1,'integer',['unsigned'|['big']]),
		#<105>(8,1,'integer',['unsigned'|['big']]),
		#<99>(8,1,'integer',['unsigned'|['big']]),
		#<62>(8,1,'integer',['unsigned'|['big']])}#
	  <{'emo_byte', _x}> when 'true' ->
	      call 'erlang':'integer_to_binary'(_x)
	  <{'emo_bytes', _k}> when 'true' ->
	      apply 'emo_bytes_label'/1 ({'emo_bytes', _k})
	  <_r> when call 'erlang':'is_reference'(_r) ->
	      %% a Box is the bare process-dictionary key — every other
	      %%   reference rides inside a tag, so a bare one is a Box
	      #{#<60>(8,1,'integer',['unsigned'|['big']]),
		#<98>(8,1,'integer',['unsigned'|['big']]),
		#<111>(8,1,'integer',['unsigned'|['big']]),
		#<120>(8,1,'integer',['unsigned'|['big']]),
		#<62>(8,1,'integer',['unsigned'|['big']])}#
	  <{'emo_list', _k}> when 'true' ->
	      apply 'emo_list_to_str'/1 ({'emo_list', _k})
	  <{'emo_builder', _k}> when 'true' ->
	      apply 'emo_builder_to_str'/1 ({'emo_builder', _k})
	  <{'emo_map', _k}> when 'true' ->
	      apply 'emo_map_str'/1 ({'emo_map', _k})
	  <{'emo_array', _t}> when 'true' ->
	      apply 'emo_array_to_str'/1 ({'emo_array', _t})
	  <{'emo_enum', _n, _m}> when 'true' ->
	      call 'erlang':'atom_to_binary'(_m, 'utf8')
	  <{'emo_pid', _n, _p}> when 'true' ->
	      call 'erlang':'iolist_to_binary'
		([60, 112, 105, 100, 32,
		  call 'erlang':'integer_to_binary'(_n), 62])
	  <_t> when call 'erlang':'is_tuple'(_t) ->
	      %% an instance is a tagged tuple: it reaches the per-program
	      %% structure dump
	      case call 'erlang':'tuple_size'(_t) of
		<0> when 'true' -> apply 'emo_tuple_to_str'/1 (_t)
		<_> when 'true' ->
		    case call 'erlang':'element'(1, _t) of
		      <'emo_inst'> when 'true' -> apply 'emo_inst_str'/1 (_t)
		      <_> when 'true' -> apply 'emo_tuple_to_str'/1 (_t)
		    end
	      end
	  <_a> when call 'erlang':'is_list'(_a) ->
	      apply 'emo_array_to_str'/1 (_a)
	  <_s> when call 'erlang':'is_binary'(_s) -> _s
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_no_to_str', _other})
	end

%% The structure dump — every instance's rendering: "#Name(field:
%% value, ...)" with field values in the debug form (strings quoted).
%% The display name and the field names ride in as literals from the
%% per-program dispatch; the fields read by index from the instance
%% tuple (fields start at element 3).
'emo_inst_dump'/3 =
    fun (_name, _names, _v) ->
	call 'erlang':'iolist_to_binary'
	  ([35, _name, 40
	    | apply 'emo_inst_dump_walk'/4 (_names, _v, 3, 1)])

'emo_inst_dump_walk'/4 =
    fun (_names, _v, _i, _first) ->
	case _names of
	  <[_n | _rest]> when 'true' ->
	      let <_sep> = case _first of
			  <1> when 'true' -> []
			  <_> when 'true' -> [44, 32]
			end
	      in let <_fld> =
		     apply 'emo_map_dbg'/1 (call 'erlang':'element'(_i, _v))
		 in [_sep, _n, 58, 32, _fld
		     | apply 'emo_inst_dump_walk'/4
			 (_rest, _v, call 'erlang':'+'(_i, 1), 0)]
	  <[]> when 'true' ->
	      [41]
	end

%% Emo prints a float the way OCaml's `%g` does — six significant digits,
%% exponent form below 1e-4 and at 1e6 and above — except that an integral
%% float within 1e16 keeps one decimal. NaN and the infinities answer the
%% interpreter's own spellings before anything touches them: `trunc` of a
%% NaN raises badarg, and the infinities would walk `emo_g6`'s digits
%% into nonsense.
'emo_float_to_str'/1 =
    fun (_f) ->
	case call 'erlang':'=/='(_f, _f) of
	  <'true'> when 'true' ->
	      #{#<110>(8,1,'integer',['unsigned'|['big']]),
		#<97>(8,1,'integer',['unsigned'|['big']]),
		#<110>(8,1,'integer',['unsigned'|['big']])}#
	  <'false'> when 'true' ->
	      case call 'erlang':'>'(call 'erlang':'abs'(_f), 1.7976931348623157e308) of
		<'true'> when 'true' ->
		    case call 'erlang':'<'(_f, 0.0) of
		      <'true'> when 'true' ->
			  #{#<45>(8,1,'integer',['unsigned'|['big']]),
			    #<105>(8,1,'integer',['unsigned'|['big']]),
			    #<110>(8,1,'integer',['unsigned'|['big']]),
			    #<102>(8,1,'integer',['unsigned'|['big']])}#
		      <'false'> when 'true' ->
			  #{#<105>(8,1,'integer',['unsigned'|['big']]),
			    #<110>(8,1,'integer',['unsigned'|['big']]),
			    #<102>(8,1,'integer',['unsigned'|['big']])}#
		    end
		<'false'> when 'true' ->
		    case call 'erlang':'=='(call 'erlang':'trunc'(_f), _f) of
		      <'true'> when 'true' ->
			  case call 'erlang':'<'(call 'erlang':'abs'(_f), 10000000000000000.0) of
			    <'true'> when 'true' ->
				call 'erlang':'float_to_binary'(_f, [{'decimals',1}, 'compact'])
			    <'false'> when 'true' -> apply 'emo_g6'/1 (_f)
			  end
		      <'false'> when 'true' -> apply 'emo_g6'/1 (_f)
		    end
	      end
	end

%% The six digits come from the double's own words, the way printf's %g
%%   takes them: 'emo_float_g' walks the exact expansion through
%%   'emo_float_sig', a tie at the sixth digit to even. `float_to_binary`
%%   rounds the shortest decimal instead — 789200.5 as 789201, where the
%%   interpreter spells 789200.
'emo_g6'/1 =
    fun (_x) ->
	case apply 'emo_float_parts'/1 (_x) of
	  <{_s, _e11, _m}> when 'true' ->
	      let <_pe> =
		  case _e11 of
		    <0> when 'true' -> 1074
		    <_be> when 'true' -> call 'erlang':'-'(1075, _be)
		  end
	      in let <_body> = apply 'emo_float_g'/5 (_m, _pe, 6, 'false', 'false')
		 in case _s of
		      <1> when 'true' -> call 'erlang':'iolist_to_binary'([#{#<45>(8,1,'integer',['unsigned'|['big']])}#, _body])
		      <0> when 'true' -> _body
		    end
	end

%% The float refusals: an Erlang float is finite by construction, so the
%%   arithmetic that IEEE hardware answers with an infinity raises
%%   badarith — named here with the interpreter's own sentences, the
%%   other targets' rule (E3005, E3015).
'emo_float_overflow'/0 =
    fun () ->
	call 'erlang':'error'
	  ({'emo_runtime_error', #{#<102>(8,1,'integer',['unsigned'|['big']]),#<108>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<118>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<108>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<119>(8,1,'integer',['unsigned'|['big']])}#})

'emo_float_sqrt'/1 =
    fun (_x) ->
	case call 'erlang':'<'(_x, 0.0) of
	  <'true'> when 'true' -> apply 'emo_float_overflow'/0 ()
	  <'false'> when 'true' -> call 'math':'sqrt'(_x)
	end

'emo_div_zero'/0 =
    fun () ->
	call 'erlang':'error'
	  ({'emo_runtime_error', #{#<100>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<118>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<98>(8,1,'integer',['unsigned'|['big']]),#<121>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<122>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']])}#})

'emo_add'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'+'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_integer'(_y) ->
		    apply 'emo_mask'/1 (call 'erlang':'+'(_x, _y))
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_binary'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_binary'(_y) ->
		    apply 'emo_strcat'/2 (_x, _y)
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_float'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_float'(_y) ->
		    try call 'erlang':'+'(_x, _y)
		    of <_r> -> _r
		    catch <_C, _T, _S> ->
			case _T of
			  <'badarith'> when 'true' -> apply 'emo_float_overflow'/0 ()
			  <_other> when 'true' -> call 'erlang':'error'(_T)
			end
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_sub'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'-'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_integer'(_y) ->
		    apply 'emo_mask'/1 (call 'erlang':'-'(_x, _y))
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_float'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_float'(_y) ->
		    try call 'erlang':'-'(_x, _y)
		    of <_r> -> _r
		    catch <_C, _T, _S> ->
			case _T of
			  <'badarith'> when 'true' -> apply 'emo_float_overflow'/0 ()
			  <_other> when 'true' -> call 'erlang':'error'(_T)
			end
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_band'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'band'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_integer'(_y) ->
		    apply 'emo_mask'/1 (call 'erlang':'band'(_x, _y))
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_bor'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'bor'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_integer'(_y) ->
		    apply 'emo_mask'/1 (call 'erlang':'bor'(_x, _y))
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_bxor'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'bxor'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_integer'(_y) ->
		    apply 'emo_mask'/1 (call 'erlang':'bxor'(_x, _y))
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_shl'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'bsl'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_integer'(_y) ->
		    apply 'emo_mask'/1 (call 'erlang':'bsl'(_x, _y))
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_shr'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'bsr'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_integer'(_y) ->
		    apply 'emo_mask'/1 (call 'erlang':'bsr'(_x, _y))
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_bnot'/1 =
    fun (_a) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      {'emo_byte', call 'erlang':'band'(call 'erlang':'bnot'(_x), 255)}
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      apply 'emo_mask'/1 (call 'erlang':'bnot'(_x))
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _a)
	end

'emo_mul'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'*'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_integer'(_y) ->
		    apply 'emo_mask'/1 (call 'erlang':'*'(_x, _y))
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_float'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_float'(_y) ->
		    try call 'erlang':'*'(_x, _y)
		    of <_r> -> _r
		    catch <_C, _T, _S> ->
			case _T of
			  <'badarith'> when 'true' -> apply 'emo_float_overflow'/0 ()
			  <_other> when 'true' -> call 'erlang':'error'(_T)
			end
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

%% The float division: the divisor is tested first (-0.0 compares equal,
%%   the evaluator's own test), then the quotient under the badarith
%%   catch — 1e308/1e-308 leaves the range with no zero in sight.
'emo_div'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'div'(_x, _y)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_integer'(_y) ->
		    apply 'emo_mask'/1 (call 'erlang':'div'(_x, _y))
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_float'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_float'(_y) ->
		    case call 'erlang':'=='(_y, 0.0) of
		      <'true'> when 'true' -> apply 'emo_div_zero'/0 ()
		      <'false'> when 'true' ->
			  try call 'erlang':'/'(_x, _y)
			  of <_r> -> _r
			  catch <_C, _T, _S> ->
			      case _T of
				<'badarith'> when 'true' -> apply 'emo_float_overflow'/0 ()
				<_other> when 'true' -> call 'erlang':'error'(_T)
			      end
		    end
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_mod'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'rem'(_x, _y)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_integer'(_y) ->
		    call 'erlang':'rem'(_x, _y)
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_float'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_float'(_y) ->
		    case call 'erlang':'=='(_y, 0.0) of
		      <'true'> when 'true' -> apply 'emo_div_zero'/0 ()
		      <'false'> when 'true' ->
			  call 'math':'fmod'(_x, _y)
		    end
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_neg'/1 =
    fun (_a) ->
	case _a of
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      apply 'emo_mask'/1 (call 'erlang':'-'(0, _x))
	  <_x> when call 'erlang':'is_float'(_x) ->
	      call 'erlang':'-'(_x)
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_other, _other)
	end

'emo_byte_add'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'+'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_byte_sub'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'-'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_byte_mul'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'*'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_byte_shl'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {'emo_byte', call 'erlang':'band'(call 'erlang':'bsl'(_x, _y), 255)}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_byte_bnot'/1 =
    fun (_a) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      {'emo_byte', call 'erlang':'band'(call 'erlang':'bnot'(_x), 255)}
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _a)
	end

%% A Byte is the {'emo_byte', N} tag — its own value, never the plain
%%   integer an Int64 is, so `b == 7` is false and `b + 1` refuses the
%%   way the checker refuses them when it can see the types.

'emo_byte_to_int'/1 =
    fun (_a) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' -> _x
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _a)
	end

'emo_i64_from_int64'/1 =
    fun (_a) ->
	case _a of
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      apply 'emo_mask'/1 (_x)
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _a)
	end

'emo_byte_from_int64'/1 =
    fun (_a) ->
	case _a of
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case call 'erlang':'<'(_x, 0) of
		<'true'> when 'true' -> call 'erlang':'error'({'emo_bad_byte', _x})
		<'false'> when 'true' ->
		    case call 'erlang':'>'(_x, 255) of
		      <'true'> when 'true' -> call 'erlang':'error'({'emo_bad_byte', _x})
		      <'false'> when 'true' -> {'emo_byte', _x}
		    end
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _a)
	end

'emo_to_byte'/1 =
    fun (_a) ->
	case _a of
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      {'emo_byte', call 'erlang':'band'(_x, 255)}
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _a)
	end

'emo_to_bits'/1 =
    fun (_a) ->
	case _a of
	  <_x> when call 'erlang':'is_float'(_x) ->
	      let <_u> =
		  call 'binary':'decode_unsigned'(#{#<_x>(64,1,'float',['big'])}#, 'big')
	      in case call 'erlang':'<'(_u, 9223372036854775808) of
		   <'true'> when 'true' -> _u
		   <'false'> when 'true' -> call 'erlang':'-'(_u, 18446744073709551616)
		 end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _a)
	end

%% erlc miscompiles a float bit-string *pattern* written as Core Erlang
%% text (OTP 29 aborts with an internal consistency check), so the bits go
%% back to a float through the external term format instead. The exponent
%% field all ones — a NaN or an infinity — is refused first with a named
%% error: OTP 29's binary_to_term answers a bare badarg for those bits,
%% and no other path (arithmetic, parse, the math module) can build a
%% non-finite float either — an Erlang float is finite by construction,
%% so from_bits naming one is the honest end.
'emo_from_bits'/1 =
    fun (_a) ->
	case _a of
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      let <_u> = call 'erlang':'band'(_x, 18446744073709551615)
	      in case call 'erlang':'=='(call 'erlang':'band'(_u, 9218868437227405312), 9218868437227405312) of
		   <'true'> when 'true' ->
		       call 'erlang':'error'({'emo_nan_bits', _u})
		   <'false'> when 'true' ->
		       call 'erlang':'binary_to_term'(
			    #{#<131>(8,1,'integer',['unsigned'|['big']]),
			      #<70>(8,1,'integer',['unsigned'|['big']]),
			      #<call 'erlang':'band'(call 'erlang':'bsr'(_u, 56), 255)>(8,1,'integer',['unsigned'|['big']]),
			      #<call 'erlang':'band'(call 'erlang':'bsr'(_u, 48), 255)>(8,1,'integer',['unsigned'|['big']]),
			      #<call 'erlang':'band'(call 'erlang':'bsr'(_u, 40), 255)>(8,1,'integer',['unsigned'|['big']]),
			      #<call 'erlang':'band'(call 'erlang':'bsr'(_u, 32), 255)>(8,1,'integer',['unsigned'|['big']]),
			      #<call 'erlang':'band'(call 'erlang':'bsr'(_u, 24), 255)>(8,1,'integer',['unsigned'|['big']]),
			      #<call 'erlang':'band'(call 'erlang':'bsr'(_u, 16), 255)>(8,1,'integer',['unsigned'|['big']]),
			      #<call 'erlang':'band'(call 'erlang':'bsr'(_u, 8), 255)>(8,1,'integer',['unsigned'|['big']]),
			      #<call 'erlang':'band'(_u, 255)>(8,1,'integer',['unsigned'|['big']])}#)
		 end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _a)
	end

'emo_not'/1 =
    fun (_a) ->
	case _a of
	  <'true'> when 'true' -> 'false'
	  <'false'> when 'true' -> 'true'
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_other, _other)
	end

%% A dynamic value indexed with [k]: the {'emo_array', Key} tag reads
%%   element/2 off its dictionary tuple, a plain tuple answers
%%   element/2, and a bare list (no array has worn one since the
%%   tagged form) stays as the last arm's honest fallback.
'emo_index'/2 =
    fun (_b, _i) ->
	case _b of
	  <{'emo_array', _k}> when 'true' ->
	      call 'ets':'lookup_element'
		(apply 'emo_cells_table'/0 (), {_k, _i}, 2)
	  <_other> when 'true' ->
	      case call 'erlang':'is_tuple'(_other) of
		<'true'> when 'true' ->
		    call 'erlang':'element'(call 'erlang':'+'(1, _i), _other)
		<'false'> when 'true' ->
		    call 'lists':'nth'(call 'erlang':'+'(1, _i), _other)
	      end
	end

'emo_cmp'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_byte', _x}> when 'true' ->
	      case _b of
		<{'emo_byte', _y}> when 'true' ->
		    {_x, _y}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_integer'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_integer'(_y) -> {_x, _y}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_float'(_x) ->
	      case _b of
		<_y> when call 'erlang':'is_float'(_y) -> {_x, _y}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_x> when call 'erlang':'is_binary'(_x) ->
	      %% binaries answer Erlang's own order — byte-wise, the
	      %%   shorter length settling a matched prefix, the compare
	      %%   `sort` hands out
	      case _b of
		<_y> when call 'erlang':'is_binary'(_y) -> {_x, _y}
		<_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	      end
	  <_other> when 'true' -> apply 'emo_type_error'/2 (_a, _b)
	end

'emo_lt'/2 =
    fun (_a, _b) ->
	case apply 'emo_cmp'/2 (_a, _b) of
	  <{_x, _y}> when 'true' -> call 'erlang':'<'(_x, _y)
	end

'emo_le'/2 =
    fun (_a, _b) ->
	case apply 'emo_cmp'/2 (_a, _b) of
	  <{_x, _y}> when 'true' -> call 'erlang':'=<'(_x, _y)
	end

'emo_gt'/2 =
    fun (_a, _b) ->
	case apply 'emo_cmp'/2 (_a, _b) of
	  <{_x, _y}> when 'true' -> call 'erlang':'>'(_x, _y)
	end

'emo_ge'/2 =
    fun (_a, _b) ->
	case apply 'emo_cmp'/2 (_a, _b) of
	  <{_x, _y}> when 'true' -> call 'erlang':'>='(_x, _y)
	end

%% ---- The Atomic cell ----
%%
%% Box's synchronized sibling (CHECK.md, the atomic memory model). The
%% scalar cell is an `atomics` array of two words — word 1 the payload
%% kind (1 = Int64, 2 = Bool), word 2 the encoded value (the raw
%% integer, or 0/1 for a Bool) — wrapped as {'emo_atomic', Ref}, so a
%% Bool cell decodes to the atoms, never to an integer. The ref crosses
%% a process boundary as the handle to the same array: BEAM's term copy
%% shares the cell by construction. The BEAM preempts, which is why
%% every access is an `atomics` call: the module documents its
%% operations as mutually ordered (sequentially consistent), and
%% exchange and compare_exchange ride the module's own atomic exchange
%% and CAS rather than a get-then-put pair, whose two steps a
%% preempting sibling could split.

'emo_atomic_new'/1 =
    fun (_v) ->
	case _v of
	  <_i> when call 'erlang':'is_integer'(_i) ->
	      apply 'emo_atomic_make'/2 (_i, 1)
	  <'true'> when 'true' -> apply 'emo_atomic_make'/2 (1, 2)
	  <'false'> when 'true' -> apply 'emo_atomic_make'/2 (0, 2)
	  <{'emo_bytes', _k}> when 'true' ->
	      let <_bin> = apply 'emo_bytes_to_bin_k'/1 (_k)
	      in let <_pid> =
		      call 'erlang':'spawn'(fun () ->
			  apply 'emo_atomic_holder'/1 (_bin))
	      in {'emo_atomic_bytes', _pid}
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_no_atomic', _other})
	end

%% The Bytes cell: an `atomics` word cannot hold a binary, so the cell
%% is a holder process owning the raw buffer. Every operation is a
%% tagged synchronous call the holder answers in its own mailbox order
%% — one process, one queue, the cell's whole operation history
%% serialized, which is the sequential-consistency promise by
%% construction. The holder's pid crosses a process boundary as the
%% handle to the same cell, and the payload rides the messages as the
%% raw binary: the store resolves the Bytes value's own buffer here, in
%% the calling process, and a load or exchange wraps the holder's
%% answer into this process's own Bytes value — so the cell's
%% operations carry byte content across process boundaries, the one
%% shape on this target that does. The holder parks in its own
%% hand-written receive, outside the registry and the deadlock poll's
%% count alike — a row in the table would keep the all-blocked sizes
%% apart forever, and it runs no Emo code to deserve one. The
%% program's end halts the VM, which is what reaps it.

'emo_atomic_holder'/1 =
    fun (_bin) ->
	receive
	  <{ _from, _ref, 'load', _p }> when 'true' ->
	      do call 'erlang':'!'(_from, {_ref, _bin})
		 apply 'emo_atomic_holder'/1 (_bin)
	  <{ _from, _ref, 'store', _v }> when 'true' ->
	      do call 'erlang':'!'(_from, {_ref, 'ok'})
		 apply 'emo_atomic_holder'/1 (_v)
	  <{ _from, _ref, 'exchange', _v }> when 'true' ->
	      do call 'erlang':'!'(_from, {_ref, _bin})
		 apply 'emo_atomic_holder'/1 (_v)
	  <{ _from, _ref, 'cas', _expected, _fresh }> when 'true' ->
	      do call 'erlang':'!'(_from, {_ref, _bin})
		 apply 'emo_atomic_holder'/1
		     (case call 'erlang':'=:='(_bin, _expected) of
			<'true'> when 'true' -> _fresh
			<'false'> when 'true' -> _bin
		      end)
	after 'infinity' ->
	    'true'

%% The payload's own raw buffer, read in the calling process (the
%% process dictionary is where this target's Bytes values live).

'emo_atomic_bytes_bin'/1 =
    fun (_v) ->
	case _v of
	  <{'emo_bytes', _k}> when 'true' -> apply 'emo_bytes_to_bin_k'/1 (_k)
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_no_atomic', _other})
	end

%% A raw buffer back as this process's own Bytes value.

'emo_atomic_bytes_wrap'/1 =
    fun (_bin) ->
	let <_k> = apply 'emo_rc_new'/0 ()
	in do apply 'emo_bytes_install'/2 (_k, _bin)
	       {'emo_bytes', _k}

'emo_atomic_bytes_call'/4 =
    fun (_pid, _ref, _op, _payload) ->
	do
	    call 'erlang':'!'
		(_pid, {call 'erlang':'self'(), _ref, _op, _payload})
	    receive
	      <{ _ref, _answer }> when 'true' -> _answer
	    after 'infinity' ->
		'true'


'emo_atomic_bytes_cas'/4 =
    fun (_pid, _ref, _expected, _fresh) ->
	do
	    call 'erlang':'!'
		(_pid, {call 'erlang':'self'(), _ref, 'cas', _expected, _fresh})
	    receive
	      <{ _ref, _answer }> when 'true' -> _answer
	    after 'infinity' ->
		'true'


'emo_atomic_make'/2 =
    fun (_v, _kind) ->
	let <_r> = call 'atomics':'new'(2, [{'signed', 'true'}])
	in do
	       call 'atomics':'put'(_r, 1, _kind)
	       do
		   call 'atomics':'put'(_r, 2, _v)
		   {'emo_atomic', _r}

'emo_atomic_load'/1 =
    fun (_a) ->
	case _a of
	  <{'emo_atomic', _r}> when 'true' ->
	      apply 'emo_atomic_decode'/2
		  (call 'atomics':'get'(_r, 2), call 'atomics':'get'(_r, 1))
	  <{'emo_atomic_bytes', _pid}> when 'true' ->
	      let <_ref> = call 'erlang':'make_ref'()
	      in apply 'emo_atomic_bytes_wrap'/1
		     (apply 'emo_atomic_bytes_call'/4
			  (_pid, _ref, 'load', 'ok'))
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<108>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<100>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_atomic_store'/2 =
    fun (_a, _v) ->
	case _a of
	  <{'emo_atomic', _r}> when 'true' ->
	      let <_kind> = call 'atomics':'get'(_r, 1)
	      in do
		     call 'atomics':'put'
			 (_r, 2, apply 'emo_atomic_encode'/2 (_v, _kind))
		     _a
	  <{'emo_atomic_bytes', _pid}> when 'true' ->
	      let <_ref> = call 'erlang':'make_ref'()
	      in do
		     apply 'emo_atomic_bytes_call'/4
			 (_pid, _ref, 'store',
			  apply 'emo_atomic_bytes_bin'/1 (_v))
		     _a
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<115>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_atomic_encode'/2 =
    fun (_v, _kind) ->
	case _kind of
	  <1> when 'true' ->
	      case _v of
		<_i> when call 'erlang':'is_integer'(_i) -> _i
		<_other> when 'true' ->
		    call 'erlang':'error'({'emo_no_atomic', _other})
	      end
	  <2> when 'true' ->
	      case _v of
		<'true'> when 'true' -> 1
		<'false'> when 'true' -> 0
		<_other> when 'true' ->
		    call 'erlang':'error'({'emo_no_atomic', _other})
	      end
	end

'emo_atomic_decode'/2 =
    fun (_raw, _kind) ->
	case _kind of
	  <1> when 'true' -> _raw
	  <2> when 'true' ->
	      case _raw of
		<1> when 'true' -> 'true'
		<0> when 'true' -> 'false'
	      end
	end

'emo_atomic_exchange'/2 =
    fun (_a, _v) ->
	case _a of
	  <{'emo_atomic', _r}> when 'true' ->
	      let <_kind> = call 'atomics':'get'(_r, 1)
	      in apply 'emo_atomic_decode'/2
		     (call 'atomics':'exchange'
			 (_r, 2, apply 'emo_atomic_encode'/2 (_v, _kind)),
		      _kind)
	  <{'emo_atomic_bytes', _pid}> when 'true' ->
	      let <_ref> = call 'erlang':'make_ref'()
	      in apply 'emo_atomic_bytes_wrap'/1
		     (apply 'emo_atomic_bytes_call'/4
			  (_pid, _ref, 'exchange',
			   apply 'emo_atomic_bytes_bin'/1 (_v)))
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<101>(8,1,'integer',['unsigned'|['big']]),#<120>(8,1,'integer',['unsigned'|['big']]),#<99>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_atomic_compare_exchange'/3 =
    fun (_a, _expected, _fresh) ->
	case _a of
	  <{'emo_atomic', _r}> when 'true' ->
	      let <_kind> = call 'atomics':'get'(_r, 1)
	      in let <_res> =
		     call 'atomics':'compare_exchange'
			 (_r, 2,
			  apply 'emo_atomic_encode'/2 (_expected, _kind),
			  apply 'emo_atomic_encode'/2 (_fresh, _kind))
		 in case _res of
		      <'ok'> when 'true' ->
			  {'true',
			   apply 'emo_atomic_decode'/2 (_expected, _kind)}
		      <_actual> when 'true' ->
			  {'false',
			   apply 'emo_atomic_decode'/2 (_actual, _kind)}
		    end
	  <{'emo_atomic_bytes', _pid}> when 'true' ->
	      let <_ref> = call 'erlang':'make_ref'()
	      in let <_old> =
		     apply 'emo_atomic_bytes_cas'/4
			 (_pid, _ref,
			  apply 'emo_atomic_bytes_bin'/1 (_expected),
			  apply 'emo_atomic_bytes_bin'/1 (_fresh))
		 in let <_swapped> =
			call 'erlang':'=:='
			    (_old, apply 'emo_atomic_bytes_bin'/1 (_expected))
		    in {_swapped, apply 'emo_atomic_bytes_wrap'/1 (_old)}
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<99>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<109>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<120>(8,1,'integer',['unsigned'|['big']]),#<99>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']])}#)
	end

%% The fetch family: a compare-exchange loop over the encoded value —
%% the arithmetic on the raw integers goes through 'emo_mask''s wrap,
%% the Bool family through the 0/1 encodings, and fetch_add/sub on a
%% Bool cell has no arm, the checker's own refusal backed by a
%% case_clause at run time.

'emo_atomic_fetch_add'/2 =
    fun (_a, _v) -> apply 'emo_atomic_fetch'/3 (_a, _v, 'add')

'emo_atomic_fetch_sub'/2 =
    fun (_a, _v) -> apply 'emo_atomic_fetch'/3 (_a, _v, 'sub')

'emo_atomic_fetch_and'/2 =
    fun (_a, _v) -> apply 'emo_atomic_fetch'/3 (_a, _v, 'and')

'emo_atomic_fetch_or'/2 =
    fun (_a, _v) -> apply 'emo_atomic_fetch'/3 (_a, _v, 'or')

'emo_atomic_fetch_xor'/2 =
    fun (_a, _v) -> apply 'emo_atomic_fetch'/3 (_a, _v, 'xor')

'emo_atomic_fetch'/3 =
    fun (_a, _v, _op) ->
	case _a of
	  <{'emo_atomic', _r}> when 'true' ->
	      let <_kind> = call 'atomics':'get'(_r, 1)
	      in let <_old> = call 'atomics':'get'(_r, 2)
		 in let <_enc> = apply 'emo_atomic_encode'/2 (_v, _kind)
		    in let <_computed> =
			   case _kind of
			     <1> when 'true' ->
				 case _op of
				   <'add'> when 'true' ->
				       apply 'emo_mask'/1
					   (call 'erlang':'+'(_old, _enc))
				   <'sub'> when 'true' ->
				       apply 'emo_mask'/1
					   (call 'erlang':'-'(_old, _enc))
				   <'and'> when 'true' ->
				       call 'erlang':'band'(_old, _enc)
				   <'or'> when 'true' ->
				       call 'erlang':'bor'(_old, _enc)
				   <'xor'> when 'true' ->
				       call 'erlang':'bxor'(_old, _enc)
				 end
			     <2> when 'true' ->
				 case _op of
				   <'and'> when 'true' ->
				       call 'erlang':'band'(_old, _enc)
				   <'or'> when 'true' ->
				       call 'erlang':'bor'(_old, _enc)
				   <'xor'> when 'true' ->
				       call 'erlang':'bxor'(_old, _enc)
				 end
			   end
		       in case call 'atomics':'compare_exchange'
				 (_r, 2, _old, _computed)
			  of
			    <'ok'> when 'true' ->
				apply 'emo_atomic_decode'/2 (_old, _kind)
			    <_actual> when 'true' ->
				apply 'emo_atomic_fetch_loop'/4
				    (_r, _actual, _enc, _op)
			  end
	end

'emo_atomic_fetch_loop'/4 =
    fun (_r, _old, _enc, _op) ->
	let <_kind> = call 'atomics':'get'(_r, 1)
	in let <_computed> =
	       case _kind of
		 <1> when 'true' ->
		     case _op of
		       <'add'> when 'true' ->
			   apply 'emo_mask'/1 (call 'erlang':'+'(_old, _enc))
		       <'sub'> when 'true' ->
			   apply 'emo_mask'/1 (call 'erlang':'-'(_old, _enc))
		       <'and'> when 'true' ->
			   call 'erlang':'band'(_old, _enc)
		       <'or'> when 'true' ->
			   call 'erlang':'bor'(_old, _enc)
		       <'xor'> when 'true' ->
			   call 'erlang':'bxor'(_old, _enc)
		     end
		 <2> when 'true' ->
		     case _op of
		       <'and'> when 'true' -> call 'erlang':'band'(_old, _enc)
		       <'or'> when 'true' -> call 'erlang':'bor'(_old, _enc)
		       <'xor'> when 'true' -> call 'erlang':'bxor'(_old, _enc)
		     end
	       end
	   in case call 'atomics':'compare_exchange'(_r, 2, _old, _computed) of
		<'ok'> when 'true' ->
		    apply 'emo_atomic_decode'/2 (_old, _kind)
		<_actual> when 'true' ->
		    apply 'emo_atomic_fetch_loop'/4 (_r, _actual, _enc, _op)
	      end

'emo_box_replace'/2 =
    fun (_k, _v) ->
	%% the write barrier: the cell takes the new value's claim
	%%   before the old drops, and the answer rides the caller's
	%%   own claim (the arg's pooled birth, say)
	apply 'emo_cell_swap'/2 (_k, _v)

%% ---- The Bytes buffer ----
%%
%%   A Bytes is {'emo_bytes', Key} over the cells table's chunked rows:
%%   {{K, 'n'}, Len} is the length, and each 256-byte chunk lives in
%%   {{K, {'c', I}}, Bin}. Chunks are born lazily as zeros and allocated
%%   on first write, so a store copies at most one 256-byte chunk —
%%   never the whole buffer. Reading a missing chunk answers zeros, and
%%   the row set is the whole buffer's content, so equality, to_string,
%%   to_hex and the process-boundary pack rebuild the flat binary.
'emo_bytes_len_k'/1 =
    fun (_k) ->
        call 'ets':'lookup_element'(apply 'emo_cells_table'/0 (), {_k, 'n'}, 2)

'emo_bytes_clen'/2 =
    fun (_len, _idx) ->
        let <_base> = call 'erlang':'*'(_idx, 256)
        in let <_rem> = call 'erlang':'-'(_len, _base)
           in case call 'erlang':'<'(_rem, 256) of
                <'true'> when 'true' -> _rem
                <'false'> when 'true' -> 256
              end

'emo_bytes_chunk_find'/2 =
    fun (_k, _idx) ->
        case call 'ets':'lookup'(apply 'emo_cells_table'/0 (), {_k, {'c', _idx}}) of
          <[{_, _b}]> when 'true' -> {'some', _b}
          <[]> when 'true' -> 'none'
        end

'emo_bytes_chunk_get'/3 =
    fun (_k, _idx, _clen) ->
        case apply 'emo_bytes_chunk_find'/2 (_k, _idx) of
          <{'some', _b}> when 'true' -> _b
          <'none'> when 'true' ->
              call 'binary':'copy'(#{#<0>(8,1,'integer',['unsigned'|['big']])}#, _clen)
        end

'emo_bytes_init'/2 =
    fun (_k, _n) ->
        case call 'erlang':'<'(_n, 0) of
          <'true'> when 'true' -> call 'erlang':'error'('badarg')
          <'false'> when 'true' ->
              call 'ets':'insert'(apply 'emo_cells_table'/0 (), {{_k, 'n'}, _n})
        end

'emo_bytes_install_chunks'/4 =
    fun (_k, _bin, _pos, _len) ->
        case call 'erlang':'<'(_pos, _len) of
          <'true'> when 'true' ->
              let <_rem> = call 'erlang':'-'(_len, _pos)
              in let <_sz> = case call 'erlang':'<'(_rem, 256) of
                               <'true'> when 'true' -> _rem
                               <'false'> when 'true' -> 256
                             end
                 in let <_idx> = call 'erlang':'div'(_pos, 256)
                    in do call 'ets':'insert'
                            (apply 'emo_cells_table'/0 (),
                             {{_k, {'c', _idx}},
                              call 'binary':'part'(_bin, _pos, _sz)})
                          apply 'emo_bytes_install_chunks'/4
                            (_k, _bin, call 'erlang':'+'(_pos, _sz), _len)
          <'false'> when 'true' -> 'ok'
        end

'emo_bytes_install'/2 =
    fun (_k, _bin) ->
        let <_len> = call 'erlang':'byte_size'(_bin)
        in do call 'ets':'insert'(apply 'emo_cells_table'/0 (), {{_k, 'n'}, _len})
              apply 'emo_bytes_install_chunks'/4 (_k, _bin, 0, _len)

'emo_bytes_get_byte_k'/2 =
    fun (_k, _i) ->
        let <_len> = apply 'emo_bytes_len_k'/1 (_k)
        in case call 'erlang':'<'(_i, 0) of
             <'true'> when 'true' -> call 'erlang':'error'('badarg')
             <'false'> when 'true' ->
                 case call 'erlang':'<'(_len, call 'erlang':'+'(_i, 1)) of
                   <'true'> when 'true' -> call 'erlang':'error'('badarg')
                   <'false'> when 'true' ->
                       let <_ci> = call 'erlang':'div'(_i, 256)
                       in let <_off> = call 'erlang':'rem'(_i, 256)
                          in case apply 'emo_bytes_chunk_find'/2 (_k, _ci) of
                               <{'some', _b}> when 'true' -> call 'binary':'at'(_b, _off)
                               <'none'> when 'true' -> 0
                             end
                 end
           end

'emo_bytes_set_byte_k'/3 =
    fun (_k, _i, _v) ->
        let <_len> = apply 'emo_bytes_len_k'/1 (_k)
        in case call 'erlang':'<'(_i, 0) of
             <'true'> when 'true' -> call 'erlang':'error'('badarg')
             <'false'> when 'true' ->
                 case call 'erlang':'<'(_len, call 'erlang':'+'(_i, 1)) of
                   <'true'> when 'true' -> call 'erlang':'error'('badarg')
                   <'false'> when 'true' ->
                       let <_ci> = call 'erlang':'div'(_i, 256)
                       in let <_off> = call 'erlang':'rem'(_i, 256)
                       in let <_clen> = apply 'emo_bytes_clen'/2 (_len, _ci)
                       in let <_b> = apply 'emo_bytes_chunk_get'/3 (_k, _ci, _clen)
                          in do call 'ets':'insert'
                                  (apply 'emo_cells_table'/0 (),
                                   {{_k, {'c', _ci}},
                                    #{#<call 'binary':'part'(_b, 0, _off)>('all',8,'binary',['unsigned'|['big']]),
                                      #<call 'erlang':'band'(_v, 255)>(8,1,'integer',['unsigned'|['big']]),
                                      #<call 'binary':'part'(_b, call 'erlang':'+'(_off, 1), call 'erlang':'-'(_clen, call 'erlang':'+'(_off, 1)))>('all',8,'binary',['unsigned'|['big']])}#})
                                _v
                 end
           end

'emo_bytes_le8'/1 =
    fun (_v) ->
        #{#<call 'erlang':'band'(_v, 255)>(8,1,'integer',['unsigned'|['big']]),
          #<call 'erlang':'band'(call 'erlang':'bsr'(_v, 8), 255)>(8,1,'integer',['unsigned'|['big']]),
          #<call 'erlang':'band'(call 'erlang':'bsr'(_v, 16), 255)>(8,1,'integer',['unsigned'|['big']]),
          #<call 'erlang':'band'(call 'erlang':'bsr'(_v, 24), 255)>(8,1,'integer',['unsigned'|['big']]),
          #<call 'erlang':'band'(call 'erlang':'bsr'(_v, 32), 255)>(8,1,'integer',['unsigned'|['big']]),
          #<call 'erlang':'band'(call 'erlang':'bsr'(_v, 40), 255)>(8,1,'integer',['unsigned'|['big']]),
          #<call 'erlang':'band'(call 'erlang':'bsr'(_v, 48), 255)>(8,1,'integer',['unsigned'|['big']]),
          #<call 'erlang':'band'(call 'erlang':'bsr'(_v, 56), 255)>(8,1,'integer',['unsigned'|['big']])}#

'emo_bytes_write_le_bytes'/5 =
    fun (_k, _i, _v, _n, _w) ->
        case call 'erlang':'=<'(_w, _n) of
          <'true'> when 'true' -> 'ok'
          <'false'> when 'true' ->
              do apply 'emo_bytes_set_byte_k'/3
                   (_k, call 'erlang':'+'(_i, _n),
                    call 'erlang':'band'
                      (call 'erlang':'bsr'(_v, call 'erlang':'*'(_n, 8)), 255))
                 apply 'emo_bytes_write_le_bytes'/5
                   (_k, _i, _v, call 'erlang':'+'(_n, 1), _w)
        end

'emo_bytes_write_le_k'/4 =
    fun (_k, _i, _w, _v) ->
        let <_len> = apply 'emo_bytes_len_k'/1 (_k)
        in case call 'erlang':'<'(_i, 0) of
             <'true'> when 'true' -> call 'erlang':'error'('badarg')
             <'false'> when 'true' ->
                 case call 'erlang':'<'(_len, call 'erlang':'+'(_i, _w)) of
                   <'true'> when 'true' -> call 'erlang':'error'('badarg')
                   <'false'> when 'true' ->
                       let <_ci> = call 'erlang':'div'(_i, 256)
                       in let <_off> = call 'erlang':'rem'(_i, 256)
                       in let <_clen> = apply 'emo_bytes_clen'/2 (_len, _ci)
                          in case call 'erlang':'<'(_clen, call 'erlang':'+'(_off, _w)) of
                               <'true'> when 'true' ->
                                   do apply 'emo_bytes_write_le_bytes'/5
                                        (_k, _i, _v, 0, _w)
                                      _v
                               <'false'> when 'true' ->
                                   let <_b> = apply 'emo_bytes_chunk_get'/3 (_k, _ci, _clen)
                                   in let <_le> = apply 'emo_bytes_le8'/1 (_v)
                                      in do call 'ets':'insert'
                                              (apply 'emo_cells_table'/0 (),
                                               {{_k, {'c', _ci}},
                                                #{#<call 'binary':'part'(_b, 0, _off)>('all',8,'binary',['unsigned'|['big']]),
                                                  #<call 'binary':'part'(_le, 0, _w)>('all',8,'binary',['unsigned'|['big']]),
                                                  #<call 'binary':'part'(_b, call 'erlang':'+'(_off, _w), call 'erlang':'-'(_clen, call 'erlang':'+'(_off, _w)))>('all',8,'binary',['unsigned'|['big']])}#})
                                            _v
                             end
                 end
           end

'emo_bytes_read_le_bytes'/3 =
    fun (_k, _i, _n) ->
        case call 'erlang':'<'(_n, 0) of
          <'true'> when 'true' -> 0
          <'false'> when 'true' ->
              let <_b> = apply 'emo_bytes_get_byte_k'/2
                           (_k, call 'erlang':'+'(_i, _n))
              in call 'erlang':'bor'
                   (call 'erlang':'bsl'(_b, call 'erlang':'*'(_n, 8)),
                    apply 'emo_bytes_read_le_bytes'/3
                      (_k, _i, call 'erlang':'-'(_n, 1)))
        end

'emo_bytes_read_le_k'/3 =
    fun (_k, _i, _w) ->
        let <_len> = apply 'emo_bytes_len_k'/1 (_k)
        in case call 'erlang':'<'(_i, 0) of
             <'true'> when 'true' -> call 'erlang':'error'('badarg')
             <'false'> when 'true' ->
                 case call 'erlang':'<'(_len, call 'erlang':'+'(_i, _w)) of
                   <'true'> when 'true' -> call 'erlang':'error'('badarg')
                   <'false'> when 'true' ->
                       let <_ci> = call 'erlang':'div'(_i, 256)
                       in let <_off> = call 'erlang':'rem'(_i, 256)
                       in let <_clen> = apply 'emo_bytes_clen'/2 (_len, _ci)
                          in case call 'erlang':'<'(_clen, call 'erlang':'+'(_off, _w)) of
                               <'true'> when 'true' ->
                                   apply 'emo_bytes_read_le_bytes'/3
                                     (_k, _i, call 'erlang':'-'(_w, 1))
                               <'false'> when 'true' ->
                                   case apply 'emo_bytes_chunk_find'/2 (_k, _ci) of
                                     <{'some', _b}> when 'true' ->
                                         call 'binary':'decode_unsigned'
                                           (call 'binary':'part'(_b, _off, _w), 'little')
                                     <'none'> when 'true' -> 0
                                   end
                             end
                 end
           end

'emo_bytes_chunks'/4 =
    fun (_k, _idx, _count, _len) ->
        case call 'erlang':'=<'(_count, _idx) of
          <'true'> when 'true' -> []
          <'false'> when 'true' ->
              let <_clen> = apply 'emo_bytes_clen'/2 (_len, _idx)
              in let <_b> = apply 'emo_bytes_chunk_get'/3 (_k, _idx, _clen)
                 in [ _b | apply 'emo_bytes_chunks'/4
                              (_k, call 'erlang':'+'(_idx, 1), _count, _len) ]
        end

'emo_bytes_to_bin_k'/1 =
    fun (_k) ->
        let <_len> = apply 'emo_bytes_len_k'/1 (_k)
        in let <_count> = call 'erlang':'div'
                            (call 'erlang':'+'(_len, 255), 256)
           in call 'erlang':'iolist_to_binary'
                (apply 'emo_bytes_chunks'/4 (_k, 0, _count, _len))

'emo_bytes_new'/1 =
    fun (_n) ->
	let <_k> = apply 'emo_rc_new'/0 ()
	in do apply 'emo_bytes_init'/2 (_k, _n)
	   {'emo_bytes', _k}

'emo_bytes_len'/1 =
    fun (_a) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      apply 'emo_bytes_len_k'/1 (_k)
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<108>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_bytes_get'/2 =
    fun (_a, _i) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      apply 'emo_bytes_get_byte_k'/2 (_k, _i)
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<103>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_bytes_set'/3 =
    fun (_a, _i, _v) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      do apply 'emo_bytes_set_byte_k'/3 (_k, _i, _v)
		 _v
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<115>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_bytes_u16_get'/2 =
    fun (_a, _i) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      apply 'emo_bytes_read_le_k'/3 (_k, _i, 2)
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<117>(8,1,'integer',['unsigned'|['big']]),#<49>(8,1,'integer',['unsigned'|['big']]),#<54>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_bytes_u32_get'/2 =
    fun (_a, _i) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      apply 'emo_bytes_read_le_k'/3 (_k, _i, 4)
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<117>(8,1,'integer',['unsigned'|['big']]),#<51>(8,1,'integer',['unsigned'|['big']]),#<50>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_bytes_u64_get'/2 =
    fun (_a, _i) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      apply 'emo_mask'/1 (apply 'emo_bytes_read_le_k'/3 (_k, _i, 8))
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<117>(8,1,'integer',['unsigned'|['big']]),#<54>(8,1,'integer',['unsigned'|['big']]),#<52>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_bytes_u16_set'/3 =
    fun (_a, _i, _v) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      do apply 'emo_bytes_write_le_k'/4 (_k, _i, 2, _v)
		 apply 'emo_mask'/1 (_v)
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<117>(8,1,'integer',['unsigned'|['big']]),#<49>(8,1,'integer',['unsigned'|['big']]),#<54>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_bytes_u32_set'/3 =
    fun (_a, _i, _v) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      do apply 'emo_bytes_write_le_k'/4 (_k, _i, 4, _v)
		 apply 'emo_mask'/1 (_v)
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<117>(8,1,'integer',['unsigned'|['big']]),#<51>(8,1,'integer',['unsigned'|['big']]),#<50>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_bytes_u64_set'/3 =
    fun (_a, _i, _v) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      do apply 'emo_bytes_write_le_k'/4 (_k, _i, 8, _v)
		 apply 'emo_mask'/1 (_v)
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<117>(8,1,'integer',['unsigned'|['big']]),#<54>(8,1,'integer',['unsigned'|['big']]),#<52>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_str_to_bytes'/1 =
    fun (_s) ->
	let <_k> = apply 'emo_rc_new'/0 ()
	in do apply 'emo_bytes_install'/2 (_k, _s)
	   {'emo_bytes', _k}

'emo_bytes_to_str'/1 =
    fun (_a) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      apply 'emo_bytes_to_bin_k'/1 (_k)
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<116>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']])}#)
	end

%% to_hex: two lowercase hex characters per byte, no prefix — the
%%   rendering hex.encode answers.
'emo_bytes_to_hex'/1 =
    fun (_a) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      apply 'emo_hex_encode_loop'/3
		(apply 'emo_bytes_to_bin_k'/1 (_k), 0, [])
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<116>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<120>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_hex_encode_loop'/3 =
    fun (_b, _i, _acc) ->
	case call 'erlang':'>='(_i, call 'erlang':'byte_size'(_b)) of
	  <'true'> when 'true' ->
	      call 'erlang':'iolist_to_binary'(call 'lists':'reverse'(_acc))
	  <'false'> when 'true' ->
	      let <_v> = call 'binary':'at'(_b, _i)
	      in apply 'emo_hex_encode_loop'/3
		   (_b, call 'erlang':'+'(_i, 1),
		    [apply 'emo_hex_pair'/1 (_v) | _acc])
	end

'emo_hex_pair'/1 =
    fun (_v) ->
	[apply 'emo_hex_digit'/1 (call 'erlang':'bsr'(_v, 4)),
	 apply 'emo_hex_digit'/1 (call 'erlang':'band'(_v, 15))]

'emo_hex_digit'/1 =
    fun (_d) ->
	case call 'erlang':'<'(_d, 10) of
	  <'true'> when 'true' -> call 'erlang':'+'(_d, 48)
	  <'false'> when 'true' -> call 'erlang':'+'(_d, 87)
	end

%% String.substring(start, length): in-bounds only, the same range
%% check the interpreter enforces before binary:part/3 would badarg.
'emo_str_substring'/3 =
    fun (_s, _start, _len) ->
	case call 'erlang':'<'(_start, 0) of
	  <'true'> when 'true' ->
	      call 'erlang':'error'({'emo_bad_substring', _start, _len})
	  <'false'> when 'true' ->
	      case call 'erlang':'<'(_len, 0) of
		<'true'> when 'true' ->
		    call 'erlang':'error'({'emo_bad_substring', _start, _len})
		<'false'> when 'true' ->
		    case call 'erlang':'=<'(call 'erlang':'+'(_start, _len), call 'erlang':'byte_size'(_s)) of
		      <'true'> when 'true' -> call 'binary':'part'(_s, _start, _len)
		      <'false'> when 'true' ->
			  call 'erlang':'error'({'emo_bad_substring', _start, _len})
		    end
	      end
	end

'emo_str_starts_with'/2 =
    fun (_s, _p) ->
	case call 'erlang':'>='(call 'erlang':'byte_size'(_s), call 'erlang':'byte_size'(_p)) of
	  <'false'> when 'true' -> 'false'
	  <'true'> when 'true' ->
	      call 'erlang':'=:='(call 'binary':'part'(_s, 0, call 'erlang':'byte_size'(_p)), _p)
	end

'emo_str_split'/2 =
    fun (_s, _sep) ->
	case _sep of
	  <_e> when call 'erlang':'=='(call 'erlang':'byte_size'(_e), 0) ->
	      call 'erlang':'error'
		({'emo_empty_sep',
		  call 'erlang':'iolist_to_binary'([116, 104, 101, 32, 115, 101, 112, 97, 114, 97, 116, 111, 114, 32, 109, 117, 115, 116, 32, 110, 111, 116, 32, 98, 101, 32, 101, 109, 112, 116, 121])})
	  <_other> when 'true' ->
	      apply 'emo_array_lit'/1
		(call 'binary':'split'(_s, _other, ['global']))
	end

%% chars: one Char (its UTF-8 binary) per code point, in order. Erlang's
%%   unicode module validates strictly, so malformed input is the named
%%   failure — nothing is repaired into U+FFFD.
'emo_str_chars'/1 =
    fun (_s) ->
	case call 'unicode':'characters_to_list'(_s) of
	  <_cps> when call 'erlang':'is_list'(_cps) ->
	      apply 'emo_array_lit'/1 (apply 'emo_char_bins'/1 (_cps))
	  <{'error', _good, _rest}> when 'true' ->
	      apply 'emo_bad_utf8'/1 (_good)
	  <{'incomplete', _good, _rest}> when 'true' ->
	      apply 'emo_bad_utf8'/1 (_good)
	  <_bad> when 'true' -> apply 'emo_bad_utf8'/1 ([])
	end

%% The strict-decoding failure, with the byte offset of the first
%%   malformed sequence — the interpreter's own message.
'emo_bad_utf8'/1 =
    fun (_good) ->
	call 'erlang':'error'
	  ({'emo_bad_utf8',
	    call 'erlang':'iolist_to_binary'([
	      "the String is not valid UTF-8 at byte ",
	      call 'erlang':'integer_to_binary'(
		call 'erlang':'byte_size'(
		  call 'unicode':'characters_to_binary'(_good)))])})

'emo_char_bins'/1 =
    fun (_cps) ->
	case _cps of
	  <[]> when 'true' -> []
	  <[_cp | _rest]> when 'true' ->
	      [ {'emo_char',
		 call 'unicode':'characters_to_binary'([_cp])}
	      | apply 'emo_char_bins'/1 (_rest) ]
	end

%% The code point a one-Char binary names.
'emo_char_to_int'/1 =
    fun (_b) ->
	case call 'unicode':'characters_to_list'
		   (call 'erlang':'element'(2, _b)) of
	  <[_cp]> when 'true' -> _cp
	  <_bad> when 'true' ->
	      call 'erlang':'error'
		({'emo_bad_utf8',
		  call 'erlang':'list_to_binary'("the String is not valid UTF-8")})
	end

'emo_str_index_of'/2 =
    fun (_s, _n) ->
	case call 'erlang':'byte_size'(_n) of
	  <0> when 'true' -> 0
	  <_nlen> when 'true' ->
	      case call 'binary':'match'(_s, _n) of
		<'nomatch'> when 'true' -> call 'erlang':'-'(0, 1)
		<{_pos, _mlen}> when 'true' -> _pos
	      end
	end

%% replace: every occurrence of the needle swapped for the replacement,
%%   left to right and never overlapping; an empty needle is the named
%%   failure.
'emo_str_replace'/3 =
    fun (_s, _n, _w) ->
	case call 'erlang':'byte_size'(_n) of
	  <0> when 'true' ->
	      call 'erlang':'error'
		({'emo_empty_needle',
		  call 'erlang':'list_to_binary'("the needle must not be empty")})
	  <_nlen> when 'true' ->
	      call 'binary':'replace'(_s, _n, _w, ['global'])
	end

'emo_trim_space'/1 =
    fun (_c) ->
	case _c of
	  <32> when 'true' -> 'true'
	  <9> when 'true' -> 'true'
	  <10> when 'true' -> 'true'
	  <13> when 'true' -> 'true'
	  <12> when 'true' -> 'true'
	  <_o> when 'true' -> 'false'
	end

'emo_trim_lo'/3 =
    fun (_s, _i, _n) ->
	case call 'erlang':'<'(_i, _n) of
	  <'false'> when 'true' -> _i
	  <'true'> when 'true' ->
	      case apply 'emo_trim_space'/1 (call 'binary':'at'(_s, _i)) of
		<'true'> when 'true' -> apply 'emo_trim_lo'/3 (_s, call 'erlang':'+'(_i, 1), _n)
		<'false'> when 'true' -> _i
	      end
	end

'emo_trim_hi'/3 =
    fun (_s, _lo, _hi) ->
	case call 'erlang':'>'(_hi, _lo) of
	  <'false'> when 'true' -> _hi
	  <'true'> when 'true' ->
	      case apply 'emo_trim_space'/1 (call 'binary':'at'(_s, call 'erlang':'-'(_hi, 1))) of
		<'true'> when 'true' -> apply 'emo_trim_hi'/3 (_s, _lo, call 'erlang':'-'(_hi, 1))
		<'false'> when 'true' -> _hi
	      end
	end

'emo_str_trim'/1 =
    fun (_s) ->
	let <_n> = call 'erlang':'byte_size'(_s) in
	let <_lo> = apply 'emo_trim_lo'/3 (_s, 0, _n) in
	let <_hi> = apply 'emo_trim_hi'/3 (_s, _lo, _n) in
	  call 'binary':'part'(_s, _lo, call 'erlang':'-'(_hi, _lo))

'emo_lower_byte'/1 =
    fun (_c) ->
	case call 'erlang':'>='(_c, 65) of
	  <'false'> when 'true' -> _c
	  <'true'> when 'true' ->
	      case call 'erlang':'=<'(_c, 90) of
		<'true'> when 'true' -> call 'erlang':'+'(_c, 32)
		<'false'> when 'true' -> _c
	      end
	end

'emo_str_lower'/1 =
    fun (_s) ->
	call 'erlang':'list_to_binary'(call 'lists':'map'(fun (_c) -> apply 'emo_lower_byte'/1 (_c), call 'erlang':'binary_to_list'(_s)))

'emo_upper_byte'/1 =
    fun (_c) ->
	case call 'erlang':'>='(_c, 97) of
	  <'false'> when 'true' -> _c
	  <'true'> when 'true' ->
	      case call 'erlang':'=<'(_c, 122) of
		<'true'> when 'true' -> call 'erlang':'-'(_c, 32)
		<'false'> when 'true' -> _c
	      end
	end

'emo_str_upper'/1 =
    fun (_s) ->
	call 'erlang':'list_to_binary'(call 'lists':'map'(fun (_c) -> apply 'emo_upper_byte'/1 (_c), call 'erlang':'binary_to_list'(_s)))

'emo_digits_ok'/3 =
    fun (_s, _i, _n) ->
	case call 'erlang':'<'(_i, _n) of
	  <'false'> when 'true' -> 'true'
	  <'true'> when 'true' ->
	      let <_c> = call 'binary':'at'(_s, _i) in
		case call 'erlang':'>='(_c, 48) of
		  <'false'> when 'true' -> 'false'
		  <'true'> when 'true' ->
		      case call 'erlang':'=<'(_c, 57) of
			<'false'> when 'true' -> 'false'
			<'true'> when 'true' -> apply 'emo_digits_ok'/3 (_s, call 'erlang':'+'(_i, 1), _n)
		      end
		end
	end

'emo_decimal_ok'/1 =
    fun (_s) ->
	let <_n> = call 'erlang':'byte_size'(_s) in
	let <_start> =
	    case _n of
	      <0> when 'true' -> 0
	      <_k> when 'true' ->
		  case call 'binary':'at'(_s, 0) of
		    <45> when 'true' -> 1
		    <_c> when 'true' -> 0
		  end
	    end
	in
	  case call 'erlang':'<'(_start, _n) of
	    <'false'> when 'true' -> 'false'
	    <'true'> when 'true' -> apply 'emo_digits_ok'/3 (_s, _start, _n)
	  end

'emo_bad_int64'/1 =
    fun (_s) ->
	call 'erlang':'error'
	    ({'emo_bad_int64',
	      call 'erlang':'iolist_to_binary'([99, 97, 110, 110, 111, 116, 32, 112, 97, 114, 115, 101, 32, 96, _s, 96, 32, 97, 115, 32, 97, 110, 32, 73, 110, 116, 54, 52])})

'emo_str_to_int64'/1 =
    fun (_s) ->
	case apply 'emo_decimal_ok'/1 (_s) of
	  <'false'> when 'true' -> apply 'emo_bad_int64'/1 (_s)
	  <'true'> when 'true' ->
	      let <_v> = call 'erlang':'binary_to_integer'(_s) in
		case call 'erlang':'<'(_v, call 'erlang':'-'(0, 9223372036854775808)) of
		  <'true'> when 'true' -> apply 'emo_bad_int64'/1 (_s)
		  <'false'> when 'true' ->
		      case call 'erlang':'>'(_v, 9223372036854775807) of
			<'true'> when 'true' -> apply 'emo_bad_int64'/1 (_s)
			<'false'> when 'true' -> _v
		      end
		end
	end

'emo_to_int64'/1 =
    fun (_v) ->
	case _v of
	  <{'emo_byte', _x}> when 'true' -> _x
	  <_other> when 'true' ->
	      case call 'erlang':'is_binary'(_v) of
		<'true'> when 'true' -> apply 'emo_str_to_int64'/1 (_v)
		<'false'> when 'true' ->
		    case call 'erlang':'is_float'(_v) of
		      <'true'> when 'true' -> call 'erlang':'trunc'(_v)
		      <'false'> when 'true' -> _v
		    end
	      end
	end

'emo_bytes_label'/1 =
    fun (_a) ->
	case _a of
	  <{'emo_bytes', _k}> when 'true' ->
	      call 'erlang':'iolist_to_binary'([66, 121, 116, 101, 115, 91, call 'erlang':'integer_to_list'(apply 'emo_bytes_len_k'/1 (_k)), 93])
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_no_bytes', _other})
	end

%% The List is a row-backed deque: the cells table (the root's shared
%%   one) holds {{K, 'f'}, Front}, {{K, 'b'}, Back} and {{K, 'n'}, Len},
%%   one row per element at {{K, 'i', I}, V}. Every operation touches
%%   O(1) rows, so a push costs no more than a map write; the tag is a
%%   key, so a spawn's argument shares the deque (the interpreter's
%%   alias) while a send re-rows a copy.
'emo_list_new'/1 =
    fun (_arr) ->
	let <_k> = apply 'emo_rc_new'/0 ()
	in let <_es> = apply 'emo_array_elems'/1 (_arr)
	   in let <_n> = call 'erlang':'length'(_es)
	      in do apply 'emo_list_fill'/3 (_es, _k, 0)
		 do call 'ets':'insert'
		      (apply 'emo_cells_table'/0 (), {{_k, 'f'}, 0})
		 do call 'ets':'insert'
		      (apply 'emo_cells_table'/0 (), {{_k, 'b'}, _n})
		    do call 'ets':'insert'
			 (apply 'emo_cells_table'/0 (), {{_k, 'n'}, _n})
		       {'emo_list', _k}

'emo_list_fill'/3 =
    fun (_es, _k, _i) ->
	case _es of
	  <[_h | _t]> when 'true' ->
	      do apply 'emo_tag_retain'/1 (_h)
		 do call 'ets':'insert'
		      (apply 'emo_cells_table'/0 (), {{_k, 'i', _i}, _h})
			apply 'emo_list_fill'/3
			  (_t, _k, call 'erlang':'+'(_i, 1))
	  <[]> when 'true' -> 'ok'
	end

'emo_list_row'/2 =
    fun (_k, _tag) ->
	call 'ets':'lookup_element'
	  (apply 'emo_cells_table'/0 (), {_k, _tag}, 2)

'emo_list_set_row'/3 =
    fun (_k, _tag, _v) ->
	call 'ets':'insert'
	  (apply 'emo_cells_table'/0 (), {{_k, _tag}, _v})

'emo_list_bump'/2 =
    fun (_k, _d) ->
	let <_n> = apply 'emo_list_row'/2 (_k, 'n')
	in apply 'emo_list_set_row'/3
	     (_k, 'n', call 'erlang':'+'(_n, _d))

'emo_list_walk'/3 =
    fun (_k, _i, _b) ->
	case call 'erlang':'<'(_i, _b) of
	  <'true'> when 'true' ->
	      [call 'ets':'lookup_element'
		 (apply 'emo_cells_table'/0 (), {_k, 'i', _i}, 2)
	       | apply 'emo_list_walk'/3
		   (_k, call 'erlang':'+'(_i, 1), _b)]
	  <'false'> when 'true' -> []
	end

'emo_list_elems'/1 =
    fun (_l) ->
	case _l of
	  <{'emo_list', _k}> when 'true' ->
	      apply 'emo_list_walk'/3
		(_k, apply 'emo_list_row'/2 (_k, 'f'),
		 apply 'emo_list_row'/2 (_k, 'b'))
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_no_list', _other})
	end

'emo_list_push_front'/2 =
    fun (_l, _v) ->
	case _l of
	  <{'emo_list', _k}> when 'true' ->
	      let <_f> = apply 'emo_list_row'/2 (_k, 'f')
	      in let <_i> = call 'erlang':'-'(_f, 1)
		 in do apply 'emo_tag_retain'/1 (_v)
		    do call 'ets':'insert'
			 (apply 'emo_cells_table'/0 (), {{_k, 'i', _i}, _v})
		       do apply 'emo_list_set_row'/3 (_k, 'f', _i)
			  do apply 'emo_list_bump'/2 (_k, 1)
			     _l
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<112>(8,1,'integer',['unsigned'|['big']]),#<117>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_list_push_back'/2 =
    fun (_l, _v) ->
	case _l of
	  <{'emo_list', _k}> when 'true' ->
	      let <_b> = apply 'emo_list_row'/2 (_k, 'b')
	      in do apply 'emo_tag_retain'/1 (_v)
		 do call 'ets':'insert'
		      (apply 'emo_cells_table'/0 (), {{_k, 'i', _b}, _v})
		   do apply 'emo_list_set_row'/3
			(_k, 'b', call 'erlang':'+'(_b, 1))
		      do apply 'emo_list_bump'/2 (_k, 1)
			 _l
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<112>(8,1,'integer',['unsigned'|['big']]),#<117>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<98>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<99>(8,1,'integer',['unsigned'|['big']]),#<107>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_list_pop_front'/1 =
    fun (_l) ->
	case _l of
	  <{'emo_list', _k}> when 'true' ->
	      case apply 'emo_list_row'/2 (_k, 'n') of
		<0> when 'true' ->
		    call 'erlang':'error'({'emo_empty_list', 'pop_front', _l})
		<_> when 'true' ->
		    let <_f> = apply 'emo_list_row'/2 (_k, 'f')
		    in let <_v> = call 'ets':'lookup_element'
				    (apply 'emo_cells_table'/0 (),
				     {_k, 'i', _f}, 2)
		       in do call 'ets':'delete'
			       (apply 'emo_cells_table'/0 (), {_k, 'i', _f})
			  do apply 'emo_list_set_row'/3
			       (_k, 'f', call 'erlang':'+'(_f, 1))
			     do apply 'emo_list_bump'/2 (_k, -1)
				_v
	      end
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<112>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_list_pop_back'/1 =
    fun (_l) ->
	case _l of
	  <{'emo_list', _k}> when 'true' ->
	      case apply 'emo_list_row'/2 (_k, 'n') of
		<0> when 'true' ->
		    call 'erlang':'error'({'emo_empty_list', 'pop_back', _l})
		<_> when 'true' ->
		    let <_i> = call 'erlang':'-'
				 (apply 'emo_list_row'/2 (_k, 'b'), 1)
		    in let <_v> = call 'ets':'lookup_element'
				    (apply 'emo_cells_table'/0 (),
				     {_k, 'i', _i}, 2)
		       in do call 'ets':'delete'
			       (apply 'emo_cells_table'/0 (), {_k, 'i', _i})
			  do apply 'emo_list_set_row'/3 (_k, 'b', _i)
			     do apply 'emo_list_bump'/2 (_k, -1)
				_v
	      end
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<112>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<98>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<99>(8,1,'integer',['unsigned'|['big']]),#<107>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_list_len'/1 =
    fun (_l) ->
	case _l of
	  <{'emo_list', _k}> when 'true' ->
	      apply 'emo_list_row'/2 (_k, 'n')
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<108>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_list_to_str'/1 =
    fun (_l) ->
	case _l of
	  <{'emo_list', _k}> when 'true' ->
	      call 'erlang':'iolist_to_binary'
		(apply 'emo_list_join'/2 (apply 'emo_list_elems'/1 (_l), 1))
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_no_list', _other})
	end

'emo_list_to_array'/1 =
    fun (_l) -> apply 'emo_array_lit'/1 (apply 'emo_list_elems'/1 (_l))

%% The ArrayBuilder: BEAM's terms are immutable, so the builder is a
%% {emo_builder, Key} tag over the per-process cells table — the same
%% mechanism emo_list_new uses. It is the List's row shape without the
%% two ends: a row per element at {{K, 'i', I}, V} and a count at
%% {{K, 'n'}, N}, so push is O(1) and get reads one row.
'emo_builder_new'/0 =
    fun () ->
	let <_k> = apply 'emo_rc_new'/0 ()
	in do call 'ets':'insert'
	      (apply 'emo_cells_table'/0 (), {{_k, 'n'}, 0})
	   {'emo_builder', _k}

'emo_builder_push'/2 =
    fun (_b, _v) ->
	case _b of
	  <{'emo_builder', _k}> when 'true' ->
	      let <_n> = apply 'emo_builder_row'/2 (_k, 'n')
	      in do apply 'emo_tag_retain'/1 (_v)
		 do call 'ets':'insert'
		      (apply 'emo_cells_table'/0 (), {{_k, 'i', _n}, _v})
		   do call 'ets':'insert'
			(apply 'emo_cells_table'/0 (), {{_k, 'n'}, call 'erlang':'+'(_n, 1)})
			  _b
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<112>(8,1,'integer',['unsigned'|['big']]),#<117>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_builder_row'/2 =
    fun (_k, _tag) ->
	call 'ets':'lookup_element'
	  (apply 'emo_cells_table'/0 (), {_k, _tag}, 2)

'emo_builder_walk'/3 =
    fun (_k, _i, _n) ->
	case call 'erlang':'<'(_i, _n) of
	  <'true'> when 'true' ->
	      [call 'ets':'lookup_element'
		 (apply 'emo_cells_table'/0 (), {_k, 'i', _i}, 2)
	       | apply 'emo_builder_walk'/3
		   (_k, call 'erlang':'+'(_i, 1), _n)]
	  <'false'> when 'true' -> []
	end

'emo_builder_elems'/1 =
    fun (_b) ->
	case _b of
	  <{'emo_builder', _k}> when 'true' ->
	      apply 'emo_builder_walk'/3
		(_k, 0, apply 'emo_builder_row'/2 (_k, 'n'))
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<116>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<121>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_builder_len'/1 =
    fun (_b) ->
	case _b of
	  <{'emo_builder', _k}> when 'true' ->
	      apply 'emo_builder_row'/2 (_k, 'n')
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<108>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_builder_get'/2 =
    fun (_b, _i) ->
	case _b of
	  <{'emo_builder', _k}> when 'true' ->
	      let <_n> = apply 'emo_builder_row'/2 (_k, 'n')
	      in case call 'erlang':'is_integer'(_i) of
		   <'true'> when 'true' ->
		       case call 'erlang':'>='(_i, 0) of
			 <'true'> when 'true' ->
			     case call 'erlang':'<'(_i, _n) of
			       <'true'> when 'true' ->
				   call 'ets':'lookup_element'
				     (apply 'emo_cells_table'/0 (),
				      {_k, 'i', _i}, 2)
			       <'false'> when 'true' ->
				   call 'erlang':'error'
				     ({'emo_builder_index', _i, _n})
			     end
			 <'false'> when 'true' ->
			     call 'erlang':'error'
			       ({'emo_builder_index', _i, _n})
		       end
		   <'false'> when 'true' ->
		       call 'erlang':'error'({'emo_builder_index', _i, _n})
		 end
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<103>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_map_key'/1 =
    fun (_k) ->
	case call 'erlang':'is_float'(_k) of
	  <'true'> when 'true' -> call 'erlang':'+'(_k, 0.0)
	  <_other> when 'true' -> _k
	end

%% The Map's order is a row per position ({{K, 'o', I}, Key}) and its
%%   values a row per normalized key ({{K, 'v', Kn}, Value}), so a set
%%   replaces one row instead of copying a pairs map. The cells table is
%%   the root's shared one: a spawn's argument shares the map, a send
%%   re-rows a copy.
%% The Map's order is a row per position ({{K, 'o', I}, Key}) and its
%%   values a row per normalized key ({{K, 'v', Kn}, Value}), so a set
%%   replaces one row instead of copying a pairs map. The cells table is
%%   the root's shared one: a spawn's argument shares the map, a send
%%   re-rows a copy.
'emo_map_new'/1 =
    fun (_pairs) ->
	let <_k> = apply 'emo_rc_new'/0 ()
	in do call 'ets':'insert'
	      (apply 'emo_cells_table'/0 (), {{_k, 'n'}, 0})
	   do apply 'emo_map_new_walk'/2 (_pairs, _k)
	      {'emo_map', _k}

'emo_map_new_walk'/2 =
    fun (_pairs, _k) ->
	case _pairs of
	  <[{_key, _v} | _rest]> when 'true' ->
	      do apply 'emo_map_set'/3 ({'emo_map', _k}, _key, _v)
		 apply 'emo_map_new_walk'/2 (_rest, _k)
	  <[]> when 'true' -> 'ok'
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_map_pairs', _other})
	end

'emo_map_count'/1 =
    fun (_k) ->
	call 'ets':'lookup_element'
	  (apply 'emo_cells_table'/0 (), {_k, 'n'}, 2)

'emo_map_order_at'/2 =
    fun (_k, _i) ->
	call 'ets':'lookup_element'
	  (apply 'emo_cells_table'/0 (), {_k, 'o', _i}, 2)

'emo_map_value'/2 =
    fun (_k, _kn) ->
	case call 'ets':'lookup'
	       (apply 'emo_cells_table'/0 (), {_k, 'v', _kn}) of
	  <[{{_kk, 'v', _kn2}, _v}]> when 'true' -> {'ok', _v}
	  <[]> when 'true' -> 'error'
	end

'emo_map_set'/3 =
    fun (_m, _key, _v) ->
	case _m of
	  <{'emo_map', _k}> when 'true' ->
	      let <_kn> = apply 'emo_map_key'/1 (_key)
	      in case call 'ets':'lookup'
			(apply 'emo_cells_table'/0 (), {_k, 'v', _kn}) of
		   <[{{_kk, 'v', _kn2}, _old}]> when 'true' ->
		       %% the write barrier: the row takes the new
		       %%   value's claim before the old drops; the key
		       %%   stays, the order row keeps holding it
		       do apply 'emo_tag_retain'/1 (_v)
			  do call 'ets':'insert'
			       (apply 'emo_cells_table'/0 (),
				{{_k, 'v', _kn}, _v})
			     do apply 'emo_tag_release'/1 (_old)
				_m
		   <[]> when 'true' ->
		       let <_n> = apply 'emo_map_count'/1 (_k)
		       in do apply 'emo_tag_retain'/1 (_key)
			  do apply 'emo_tag_retain'/1 (_v)
			  do call 'ets':'insert'
			       (apply 'emo_cells_table'/0 (),
				{{_k, 'o', _n}, _key})
			     do call 'ets':'insert'
				  (apply 'emo_cells_table'/0 (),
				   {{_k, 'v', _kn}, _v})
				do call 'ets':'insert'
				     (apply 'emo_cells_table'/0 (),
				      {{_k, 'n'}, call 'erlang':'+'(_n, 1)})
				   _m
			 end
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<115>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_map_get'/2 =
    fun (_m, _key) ->
	case _m of
	  <{'emo_map', _k}> when 'true' ->
	      case apply 'emo_map_value'/2
		     (_k, apply 'emo_map_key'/1 (_key)) of
		{'ok', _v} when 'true' -> _v
		'error' when 'true' ->
		    call 'erlang':'error'
		      ({'emo_no_key',
			call 'erlang':'iolist_to_binary'
			  ([110, 111, 32, 107, 101, 121, 32,
			    apply 'emo_map_dbg'/1 (_key),
			    32, 105, 110, 32, 116, 104, 105, 115, 32,
			    77, 97, 112])})
	      end
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<103>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_map_has'/2 =
    fun (_m, _key) ->
	case _m of
	  <{'emo_map', _k}> when 'true' ->
	      case apply 'emo_map_value'/2
		     (_k, apply 'emo_map_key'/1 (_key)) of
		{'ok', _v} when 'true' -> 'true'
		'error' when 'true' -> 'false'
	      end
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<104>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']])}#)
	end

%% One walk over the order rows with two cursors: the removed key's
%%   row is skipped and every other row is written at the write cursor,
%%   so the order stays dense. A remove is the one O(n) operation.
'emo_map_compact'/5 =
    fun (_k, _r, _w, _n, _kn) ->
	case call 'erlang':'<'(_r, _n) of
	  <'true'> when 'true' ->
	      let <_key> = apply 'emo_map_order_at'/2 (_k, _r)
	      in case call 'erlang':'=:='
		      (apply 'emo_map_key'/1 (_key), _kn) of
	   <'true'> when 'true' ->
	       %% the removed entry's row: the key's claim released
	       %%   here, the row overwritten by the shift below
	       do apply 'emo_tag_release'/1 (_key)
		  apply 'emo_map_compact'/5
		    (_k, call 'erlang':'+'(_r, 1), _w, _n, _kn)
		   <'false'> when 'true' ->
		       do call 'ets':'insert'
			    (apply 'emo_cells_table'/0 (),
			     {{_k, 'o', _w}, _key})
			  apply 'emo_map_compact'/5
			    (_k, call 'erlang':'+'(_r, 1),
			     call 'erlang':'+'(_w, 1), _n, _kn)
		 end
	  <'false'> when 'true' ->
	      case call 'erlang':'<'(_w, _n) of
		<'true'> when 'true' ->
		    do call 'ets':'delete'
			 (apply 'emo_cells_table'/0 (), {_k, 'o', _w})
		       apply 'emo_map_compact'/5
			 (_k, _n, call 'erlang':'+'(_w, 1), _n, _kn)
		<'false'> when 'true' -> 'ok'
	      end
	end

'emo_map_remove'/2 =
    fun (_m, _key) ->
	case _m of
	  <{'emo_map', _k}> when 'true' ->
	      let <_kn> = apply 'emo_map_key'/1 (_key)
	      in case call 'ets':'lookup'
			(apply 'emo_cells_table'/0 (), {_k, 'v', _kn}) of
		   <[]> when 'true' -> _m
		   <[{{_kk, 'v', _kn2}, _old}]> when 'true' ->
		       let <_n> = apply 'emo_map_count'/1 (_k)
		       in do call 'ets':'delete'
			      (apply 'emo_cells_table'/0 (), {_k, 'v', _kn})
			  do apply 'emo_map_compact'/5 (_k, 0, 0, _n, _kn)
			     do apply 'emo_tag_release'/1 (_old)
				do call 'ets':'insert'
				     (apply 'emo_cells_table'/0 (),
				      {{_k, 'n'}, call 'erlang':'-'(_n, 1)})
				   _m
			 end
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<114>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<109>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<118>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_map_order'/3 =
    fun (_k, _i, _n) ->
	case call 'erlang':'<'(_i, _n) of
	  <'true'> when 'true' ->
	      [apply 'emo_map_order_at'/2 (_k, _i)
	       | apply 'emo_map_order'/3
		   (_k, call 'erlang':'+'(_i, 1), _n)]
	  <'false'> when 'true' -> []
	end

'emo_map_keys'/1 =
    fun (_m) ->
	case _m of
	  <{'emo_map', _k}> when 'true' ->
	      apply 'emo_array_lit'/1
		(apply 'emo_map_order'/3 (_k, 0, apply 'emo_map_count'/1 (_k)))
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<107>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<121>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_map_values_walk'/3 =
    fun (_k, _i, _n) ->
	case call 'erlang':'<'(_i, _n) of
	  <'true'> when 'true' ->
	      let <_key> = apply 'emo_map_order_at'/2 (_k, _i)
	      in case apply 'emo_map_value'/2
		     (_k, apply 'emo_map_key'/1 (_key)) of
		   {'ok', _v} when 'true' ->
		       [_v | apply 'emo_map_values_walk'/3
			       (_k, call 'erlang':'+'(_i, 1), _n)]
		   'error' when 'true' ->
		       apply 'emo_map_values_walk'/3
			 (_k, call 'erlang':'+'(_i, 1), _n)
		 end
	  <'false'> when 'true' -> []
	end

'emo_map_values'/1 =
    fun (_m) ->
	case _m of
	  <{'emo_map', _k}> when 'true' ->
	      apply 'emo_array_lit'/1
		(apply 'emo_map_values_walk'/3
		   (_k, 0, apply 'emo_map_count'/1 (_k)))
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<118>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<108>(8,1,'integer',['unsigned'|['big']]),#<117>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_map_length'/1 =
    fun (_m) ->
	case _m of
	  <{'emo_map', _k}> when 'true' ->
	      apply 'emo_map_count'/1 (_k)
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<108>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_map_equal'/2 =
    fun (_a, _b) ->
	case _a of
	  <{'emo_map', _ka}> when 'true' ->
	      case _b of
		<{'emo_map', _kb}> when 'true' ->
		    case call 'erlang':'=:='
			   (apply 'emo_map_count'/1 (_ka),
			    apply 'emo_map_count'/1 (_kb)) of
		      <'false'> when 'true' -> 'false'
		      <'true'> when 'true' ->
			  apply 'emo_map_equal_walk'/3
			    (apply 'emo_map_order'/3
			       (_ka, 0, apply 'emo_map_count'/1 (_ka)),
			     _ka, _kb)
		    end
		<_other> when 'true' -> 'false'
	      end
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_no_map', _a})
	end

'emo_map_equal_walk'/3 =
    fun (_keys, _ka, _kb) ->
	case _keys of
	  <[_key | _rest]> when 'true' ->
	      let <_kn> = apply 'emo_map_key'/1 (_key)
	      in case apply 'emo_map_value'/2 (_kb, _kn) of
		   'error' when 'true' -> 'false'
		   {'ok', _vb} when 'true' ->
		       case apply 'emo_map_value'/2 (_ka, _kn) of
			 'error' when 'true' -> 'false'
			 {'ok', _va} when 'true' ->
			     case apply 'emo_eq'/2 (_va, _vb) of
			       <'false'> when 'true' -> 'false'
			       <'true'> when 'true' ->
				   apply 'emo_map_equal_walk'/3
				     (_rest, _ka, _kb)
			     end
		       end
	      end
	  <[]> when 'true' -> 'true'
	end

'emo_map_str'/1 =
    fun (_m) ->
	case _m of
	  <{'emo_map', _k}> when 'true' ->
	      call 'erlang':'iolist_to_binary'
		(apply 'emo_map_str_walk'/3
		   (apply 'emo_map_order'/3
		      (_k, 0, apply 'emo_map_count'/1 (_k)),
		    _k, 1))
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<116>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<95>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_map_str_walk'/3 =
    fun (_keys, _k, _first) ->
	case _keys of
	  <[_key | _rest]> when 'true' ->
	      let <_kd> = apply 'emo_map_dbg'/1 (_key)
	      in let <_vd> =
		     case apply 'emo_map_value'/2
			    (_k, apply 'emo_map_key'/1 (_key)) of
		       {'ok', _v} when 'true' -> apply 'emo_map_dbg'/1 (_v)
		     end
		 in case _first of
		      <1> when 'true' ->
			  [123, _kd, 58, 32, _vd
			   | apply 'emo_map_str_walk'/3 (_rest, _k, 0)]
		      <_> when 'true' ->
			  [44, 32, _kd, 58, 32, _vd
			   | apply 'emo_map_str_walk'/3 (_rest, _k, 0)]
		    end
	  <[]> when 'true' ->
	      case _first of
		<1> when 'true' -> [123, 125]
		<_> when 'true' -> [125]
	      end
	end

'emo_builder_to_array'/1 =
    fun (_b) -> apply 'emo_array_lit'/1 (apply 'emo_builder_elems'/1 (_b))

'emo_builder_to_str'/1 =
    fun (_b) ->
	call 'erlang':'iolist_to_binary'
	    (apply 'emo_builder_join'/2 (apply 'emo_builder_elems'/1 (_b), 1))

'emo_builder_join'/2 =
    fun (_elems, _first) ->
	case _elems of
	  <[_e | _rest]> when 'true' ->
	      let <_piece> = apply 'emo_to_str'/1 (_e)
	      in case _first of
		   <1> when 'true' ->
		       [[65, 114, 114, 97, 121, 66, 117, 105, 108, 100, 101, 114, 91], _piece
			| apply 'emo_builder_join'/2 (_rest, 0)]
		   <_> when 'true' ->
		       [[44, 32], _piece | apply 'emo_builder_join'/2 (_rest, 0)]
		 end
	  <[]> when 'true' ->
	      case _first of
		<1> when 'true' ->
		    [65, 114, 114, 97, 121, 66, 117, 105, 108, 100, 101, 114, 91, 93]
		<_> when 'true' -> [93]
	      end
	end

'emo_tuple_to_str'/1 =
    fun (_t) ->
	call 'erlang':'iolist_to_binary'
	    (apply 'emo_tuple_join'/2 (call 'erlang':'tuple_to_list'(_t), 1))

'emo_tuple_join'/2 =
    fun (_elems, _first) ->
	case _elems of
	  <[_e | _rest]> when 'true' ->
	      let <_piece> = apply 'emo_to_str'/1 (_e)
	      in case _first of
		   <1> when 'true' ->
		       [[40], _piece | apply 'emo_tuple_join'/2 (_rest, 0)]
		   <_> when 'true' ->
		       [[44, 32], _piece | apply 'emo_tuple_join'/2 (_rest, 0)]
		 end
	  <[]> when 'true' ->
	      case _first of
		<1> when 'true' -> [40, 41]
		<_> when 'true' -> [41]
	      end
	end

'emo_array_join'/2 =
    fun (_elems, _first) ->
	case _elems of
	  <[_e | _rest]> when 'true' ->
	      let <_piece> = apply 'emo_to_str'/1 (_e)
	      in case _first of
		   <1> when 'true' ->
		       [[91], _piece | apply 'emo_array_join'/2 (_rest, 0)]
		   <_> when 'true' ->
		       [[44, 32], _piece | apply 'emo_array_join'/2 (_rest, 0)]
		 end
	  <[]> when 'true' ->
	      case _first of
		<1> when 'true' -> [91, 93]
		<_> when 'true' -> [93]
	      end
	end

'emo_list_join'/2 =
    fun (_elems, _first) ->
	case _elems of
	  <[_e | _rest]> when 'true' ->
	      let <_piece> = apply 'emo_to_str'/1 (_e)
	      in case _first of
		   <1> when 'true' ->
		       [[76, 105, 115, 116, 91], _piece
			| apply 'emo_list_join'/2 (_rest, 0)]
		   <_> when 'true' ->
		       [[44, 32], _piece | apply 'emo_list_join'/2 (_rest, 0)]
		 end
	  <[]> when 'true' ->
	      case _first of
		<1> when 'true' -> [76, 105, 115, 116, 91, 93]
		<_> when 'true' -> [93]
	      end
	end

'emo_eq'/2 =
    fun (_a, _b) ->
	case call 'erlang':'is_reference'(_a) of
	  <'true'> when 'true' ->
	      case call 'erlang':'is_reference'(_b) of
		<'true'> when 'true' ->
		    apply 'emo_eq'/2
		      (apply 'emo_cell_get'/1 (_a), apply 'emo_cell_get'/1 (_b))
		<'false'> when 'true' -> 'false'
	      end
	  <'false'> when 'true' ->
	case _a of
	  <{'emo_array', _ka}> when 'true' ->
	      case _b of
		<{'emo_array', _kb}> when 'true' ->
		    case call 'erlang':'=='
			    (apply 'emo_array_len'/1 (_a),
			     apply 'emo_array_len'/1 (_b)) of
		      <'true'> when 'true' ->
			  apply 'emo_eq_array_walk'/4
			    (_ka, _kb, 0, apply 'emo_array_len'/1 (_a))
		      <'false'> when 'true' -> 'false'
		    end
		<_other> when 'true' -> 'false'
	      end
	  <{'emo_atomic', _ra}> when 'true' ->
	      case _b of
		<{'emo_atomic', _rb}> when 'true' ->
		    call 'erlang':'=:='(apply 'emo_atomic_load'/1 (_a),
					apply 'emo_atomic_load'/1 (_b))
		<_other> when 'true' -> 'false'
	      end
	  <{'emo_bytes', _ka}> when 'true' ->
	      case _b of
		<{'emo_bytes', _kb}> when 'true' ->
		    call 'erlang':'=:='(apply 'emo_bytes_to_bin_k'/1 (_ka), apply 'emo_bytes_to_bin_k'/1 (_kb))
		<_other> when 'true' -> 'false'
	      end
	  <{'emo_list', _ka}> when 'true' ->
	      case _b of
		  <{'emo_list', _kb}> when 'true' ->
		      apply 'emo_eq_list_walk'/2
			(apply 'emo_list_elems'/1 (_a), apply 'emo_list_elems'/1 (_b))
		<_other> when 'true' -> 'false'
	      end
	  <{'emo_builder', _ka}> when 'true' ->
	      case _b of
		  <{'emo_builder', _kb}> when 'true' ->
		      apply 'emo_eq_list_walk'/2
			(apply 'emo_builder_elems'/1 (_a), apply 'emo_builder_elems'/1 (_b))
		<_other> when 'true' -> 'false'
	      end
	  <{'emo_map', _ka}> when 'true' ->
	      case _b of
		<{'emo_map', _kb}> when 'true' ->
		    apply 'emo_map_equal'/2 (_a, _b)
		<_other> when 'true' -> 'false'
	      end
	  <_other> when 'true' ->
	      case call 'erlang':'is_tuple'(_a) of
		<'true'> when 'true' ->
		    case call 'erlang':'is_tuple'(_b) of
		      <'true'> when 'true' ->
			  case call 'erlang':'=='
				  (call 'erlang':'tuple_size'(_a),
				   call 'erlang':'tuple_size'(_b)) of
			    <'true'> when 'true' ->
				apply 'emo_eq_tuple'/3 (_a, _b, 1)
			    <'false'> when 'true' -> 'false'
			  end
		      <'false'> when 'true' -> 'false'
		    end
		<'false'> when 'true' ->
		    case call 'erlang':'is_float'(_a) of
		      <'true'> when 'true' ->
			  case call 'erlang':'is_float'(_b) of
			    <'true'> when 'true' -> call 'erlang':'=='(_a, _b)
			    <'false'> when 'true' -> 'false'
			  end
		      <'false'> when 'true' ->
			  case call 'erlang':'is_float'(_b) of
			    <'true'> when 'true' -> 'false'
			    <'false'> when 'true' -> call 'erlang':'=='(_a, _b)
			  end
		    end
	      end
	end
	end

%% The element-wise walk behind emo_eq's tuple arm: a class instance
%%   ('emo_inst', ...) or a plain tuple may carry a Bytes, List, Map, or
%%   Builder field, and each of those is a tag over a per-process key —
%%   two equal buffers carry different keys, so a bare '==' compares the
%%   tags, not the contents (found 2026-11-14: uuid.nil() == uuid.nil()
%%   answered false on the beam). The walk recurses through emo_eq, so
%%   every tagged shape resolves at its own arm and the leaves stay the
%%   scalar '=='. Sizes are checked by the caller; the walk stops one
%%   past the last element.
'emo_eq_tuple'/3 =
    fun (_a, _b, _i) ->
	case call 'erlang':'>'(_i, call 'erlang':'tuple_size'(_a)) of
	  <'true'> when 'true' -> 'true'
	  <'false'> when 'true' ->
	      case apply 'emo_eq'/2 (call 'erlang':'element'(_i, _a),
				     call 'erlang':'element'(_i, _b)) of
		<'true'> when 'true' ->
		    apply 'emo_eq_tuple'/3 (_a, _b,
					    call 'erlang':'+'(_i, 1))
		<'false'> when 'true' -> 'false'
	      end
	end

%% The element-wise walk behind emo_eq's List and Builder arms — the
%%   tuple walk's own rule: a Box is a reference and every container is a
%%   tag over a per-process key, so a bare '==' over two element lists
%%   compares identities, not contents (found 2026-12-04: two lists
%%   holding equal boxes answered false on the beam). The walk recurses
%%   through emo_eq, and a list that ends first is a difference.
'emo_eq_list_walk'/2 =
    fun (_a, _b) ->
	case _a of
	  <[_va | _ra]> when 'true' ->
	      case _b of
		<[_vb | _rb]> when 'true' ->
		    case apply 'emo_eq'/2 (_va, _vb) of
		      <'true'> when 'true' ->
			  apply 'emo_eq_list_walk'/2 (_ra, _rb)
		      <'false'> when 'true' -> 'false'
		    end
		<_other> when 'true' -> 'false'
	      end
	  <[]> when 'true' ->
	      case _b of
		<[]> when 'true' -> 'true'
		<_other> when 'true' -> 'false'
	      end
	end

'emo_ne'/2 =
    fun (_a, _b) -> apply 'emo_not'/1 (apply 'emo_eq'/2 (_a, _b))

%% The array eq walk: element I of each row set through lookup_element
%%   (one element a call), recursing through emo_eq so tagged values
%%   compare at their own arms. Sizes are checked by the caller.
'emo_eq_array_walk'/4 =
    fun (_ka, _kb, _i, _len) ->
	case call 'erlang':'>='(_i, _len) of
	  <'true'> when 'true' -> 'true'
	  <'false'> when 'true' ->
	      case apply 'emo_eq'/2
			  (call 'ets':'lookup_element'
			     (apply 'emo_cells_table'/0 (), {_ka, _i}, 2),
			   call 'ets':'lookup_element'
			     (apply 'emo_cells_table'/0 (), {_kb, _i}, 2)) of
		<'true'> when 'true' ->
		    apply 'emo_eq_array_walk'/4
		      (_ka, _kb, call 'erlang':'+'(_i, 1), _len)
		<'false'> when 'true' -> 'false'
	      end
	end

%% ---- Map ----
%%
%%   The Map is a {'emo_map', Key} tag over a per-process {Order, Pairs}
%%   pair in the process dictionary — the same mechanism emo_list_new
%%   uses. Order is the insertion-order key list; Pairs an Erlang map
%%   key→value. An existing key replaces in place and keeps its first
%%   position. Keys are the six hashable primitives; a float key
%%   reaches the pairs map through one normalization (`-0.0 + 0.0`),
%%   so -0.0 and 0.0 are one key while 1 and 1.0 stay distinct.

%% Inside a Map's rendering, an instance dump and the get-miss message,
%% a string shows quoted and tuples, arrays, Lists and ArrayBuilders
%% recurse — the interpreter's debug form; everything else goes through
%% the shared to_str. On this target a string is a raw binary (a Char
%% is a one-byte one), so the quote walk is what draws the line.

'emo_map_dbg'/1 =
    fun (_v) ->
	case _v of
	  <_s> when call 'erlang':'is_binary'(_s) ->
	      call 'erlang':'iolist_to_binary'
		(apply 'emo_map_quote'/1 (_s))
	  <{'emo_list', _k}> when 'true' ->
	      call 'erlang':'iolist_to_binary'
		(apply 'emo_dbg_join'/4
		   (apply 'emo_list_elems'/1 (_v),
		    [76, 105, 115, 116, 91], [93], 1))
	  <{'emo_builder', _k}> when 'true' ->
	      call 'erlang':'iolist_to_binary'
		(apply 'emo_dbg_join'/4
		   (apply 'emo_builder_elems'/1 (_v),
		    [65, 114, 114, 97, 121, 66, 117, 105, 108, 100, 101, 114, 91],
		    [93], 1))
	  <{'emo_array', _k}> when 'true' ->
	      call 'erlang':'iolist_to_binary'
		(apply 'emo_dbg_join'/4
		   (apply 'emo_array_elems'/1 (_v), [91], [93], 1))
	  <{'emo_map', _k}> when 'true' ->
	      apply 'emo_map_str'/1 (_v)
	  <_a> when call 'erlang':'is_list'(_a) ->
	      call 'erlang':'iolist_to_binary'
		(apply 'emo_dbg_join'/4 (_a, [91], [93], 1))
	  <_t> when call 'erlang':'is_tuple'(_t) ->
	      case call 'erlang':'tuple_size'(_t) of
		<0> when 'true' ->
		    call 'erlang':'iolist_to_binary'
		      (apply 'emo_dbg_join'/4 ([], [40], [41], 1))
		<_> when 'true' ->
		    case call 'erlang':'element'(1, _t) of
		      <'emo_inst'> when 'true' -> apply 'emo_to_str'/1 (_t)
		      <_> when 'true' ->
			  call 'erlang':'iolist_to_binary'
			    (apply 'emo_dbg_join'/4
			       (call 'erlang':'tuple_to_list'(_t), [40], [41], 1))
		    end
	      end
	  <_other> when 'true' ->
	      apply 'emo_to_str'/1 (_other)
	end

'emo_dbg_join'/4 =
    fun (_elems, _open, _close, _first) ->
	case _elems of
	  <[_e | _rest]> when 'true' ->
	      let <_piece> = apply 'emo_map_dbg'/1 (_e)
	      in case _first of
		   <1> when 'true' ->
		       [_open, _piece
			| apply 'emo_dbg_join'/4 (_rest, _open, _close, 0)]
		   <_> when 'true' ->
		       [[44, 32], _piece
			| apply 'emo_dbg_join'/4 (_rest, _open, _close, 0)]
		 end
	  <[]> when 'true' ->
	      case _first of
		<1> when 'true' -> [_open, _close]
		<_> when 'true' -> [_close]
	      end
	end

'emo_map_quote'/1 =
    fun (_s) -> [34 | apply 'emo_map_quote_walk'/2 (_s, 0)]

'emo_map_quote_walk'/2 =
    fun (_s, _i) ->
	case call 'erlang':'>='(_i, call 'erlang':'byte_size'(_s)) of
	  <'true'> when 'true' -> [34]
	  <'false'> when 'true' ->
	      case call 'binary':'at'(_s, _i) of
		<34> when 'true' ->
		    [92, 34 | apply 'emo_map_quote_walk'/2 (_s, call 'erlang':'+'(_i, 1))]
		<92> when 'true' ->
		    [92, 92 | apply 'emo_map_quote_walk'/2 (_s, call 'erlang':'+'(_i, 1))]
		<10> when 'true' ->
		    [92, 110 | apply 'emo_map_quote_walk'/2 (_s, call 'erlang':'+'(_i, 1))]
		<9> when 'true' ->
		    [92, 116 | apply 'emo_map_quote_walk'/2 (_s, call 'erlang':'+'(_i, 1))]
		<13> when 'true' ->
		    [92, 114 | apply 'emo_map_quote_walk'/2 (_s, call 'erlang':'+'(_i, 1))]
		<_c> when call 'erlang':'<'(_c, 32) ->
		    [92, 48,
		     call 'erlang':'+'(48, call 'erlang':'div'(_c, 8)),
		     call 'erlang':'+'(48, call 'erlang':'rem'(_c, 8))
		     | apply 'emo_map_quote_walk'/2 (_s, call 'erlang':'+'(_i, 1))]
		<_c> when 'true' ->
		    [_c | apply 'emo_map_quote_walk'/2 (_s, call 'erlang':'+'(_i, 1))]
	      end
	end

%% ---- printf ----
%% 
%%   The beam's own formatter: the format walks as a byte list, integers
%%   render through the bignum-native integer_to_binary (two's
%%   complement via a 2^64 band for the unsigned forms), and floats
%%   destructure into their IEEE-754 words for a BigInt-exact decimal
%%   expansion — correctly rounded, half to even, matching the C
%%   targets' snprintf.

'emo_printf'/2 =
    fun (_fmt, _args) ->
	call 'io':'put_chars'
	  (apply 'emo_printf_walk'/3
	     (call 'binary':'bin_to_list'(_fmt),
	      call 'erlang':'tuple_to_list'(_args),
	      []))

'emo_printf_walk'/3 =
    fun (_b, _a, _acc) ->
	case _b of
	  <[]> when 'true' ->
	      case _a of
		<[]> when 'true' -> call 'lists':'reverse'(_acc)
		<_other> when 'true' ->
		    call 'erlang':'error'({'emo_printf_count', call 'erlang':'length'(_other)})
	      end
	  <[37 | _rest]> when 'true' ->
	      apply 'emo_printf_conv'/3 (_rest, _a, _acc)
	  <[_c | _rest]> when 'true' ->
	      apply 'emo_printf_walk'/3 (_rest, _a, [_c | _acc])
	end

'emo_printf_conv'/3 =
    fun (_b0, _a0, _acc) ->
	case _b0 of
	  <[]> when 'true' ->
	      call 'erlang':'error'({'emo_printf', #{#<112>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<58>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<109>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<100>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<119>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<108>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<37>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']])}#})
	  <[37 | _rest]> when 'true' ->
	      apply 'emo_printf_walk'/3 (_rest, _a0, [37 | _acc])
	  <_other> when 'true' ->
	      case apply 'emo_flags'/3 (_other, _a0, {'false', 'false', 'false', 'false', 'false'}) of
		<{_f, _b1, _a1}> when 'true' ->
		    case apply 'emo_width'/2 (_b1, _a1) of
		      <{_w, _b2, _a2}> when 'true' ->
			  case apply 'emo_prec'/2 (_b2, _a2) of
			    <{_p, _b3, _a3}> when 'true' ->
				case _b3 of
		   <[]> when 'true' ->
		       call 'erlang':'error'({'emo_printf', #{#<112>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<58>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<109>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<100>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<119>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<98>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<37>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']])}#})
			   <[37 | _ignore]> when 'true' ->
			       call 'erlang':'error'({'emo_printf', #{#<112>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<58>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<37>(8,1,'integer',['unsigned'|['big']]),#<37>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<99>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<99>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<121>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<108>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<44>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<119>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<100>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<44>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<99>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']])}#})
			   <[_c | _b4]> when 'true' ->
			       apply 'emo_emit'/7 (_c, _f, _w, _p, _b4, _a3, _acc)
			 end
		      end
		  end
	    end
	end

'emo_flags'/3 =
    fun (_b, _a, _f) ->
	case _b of
	  <[45 | _t]> when 'true' ->
	      apply 'emo_flags'/3 (_t, _a, call 'erlang':'setelement'(1, _f, 'true'))
	  <[43 | _t]> when 'true' ->
	      apply 'emo_flags'/3 (_t, _a, call 'erlang':'setelement'(2, _f, 'true'))
	  <[32 | _t]> when 'true' ->
	      apply 'emo_flags'/3 (_t, _a, call 'erlang':'setelement'(3, _f, 'true'))
	  <[35 | _t]> when 'true' ->
	      apply 'emo_flags'/3 (_t, _a, call 'erlang':'setelement'(4, _f, 'true'))
	  <[48 | _t]> when 'true' ->
	      apply 'emo_flags'/3 (_t, _a, call 'erlang':'setelement'(5, _f, 'true'))
	  <_other> when 'true' -> {_f, _other, _a}
	end

'emo_width'/2 =
    fun (_b, _a) ->
	case _b of
	  <[42 | _t]> when 'true' ->
	      case apply 'emo_pop_int'/2 (_a, 42) of
		<{_v, _a2}> when 'true' -> {{'value', _v}, _t, _a2}
	      end
	  <[_c | _t]> when call 'erlang':'=<'(48, _c) ->
	      case call 'erlang':'=<'(_c, 57) of
		<'true'> when 'true' ->
		    case apply 'emo_digits'/2 (_b, 0) of
		      <{_n, _rest}> when 'true' -> {{'value', _n}, _rest, _a}
		    end
		<'false'> when 'true' -> {{'none'}, _b, _a}
	      end
	  <_other> when 'true' -> {{'none'}, _b, _a}
	end

'emo_prec'/2 =
    fun (_b, _a) ->
	case _b of
	  <[46 | _t]> when 'true' ->
	      case _t of
		<[42 | _t2]> when 'true' ->
		    case apply 'emo_pop_int'/2 (_a, 42) of
		      <{_v, _a2}> when 'true' ->
			  case call 'erlang':'<'(_v, 0) of
			    <'true'> when 'true' -> {{'omit'}, _t2, _a2}
			    <'false'> when 'true' -> {{'value', _v}, _t2, _a2}
			  end
		    end
		<_other> when 'true' ->
		    case apply 'emo_digits'/2 (_t, 0) of
		      <{_n, _rest}> when 'true' -> {{'value', _n}, _rest, _a}
		    end
	      end
	  <_other> when 'true' -> {{'none'}, _b, _a}
	end

'emo_digits'/2 =
    fun (_b, _n) ->
	case _b of
	  <[_c | _t]> when call 'erlang':'=<'(48, _c) ->
	      case call 'erlang':'=<'(_c, 57) of
		<'true'> when 'true' ->
		    apply 'emo_digits'/2 (_t, call 'erlang':'min'(call 'erlang':'+'(call 'erlang':'*'(_n, 10), call 'erlang':'-'(_c, 48)), 999999999))
		<'false'> when 'true' -> {_n, _b}
	      end
	  <_other> when 'true' -> {_n, _b}
	end

'emo_pop_int'/2 =
    fun (_a, _c) ->
	case _a of
	  <[_v | _t]> when call 'erlang':'is_integer'(_v) -> {_v, _t}
	  <[_v | _t]> when 'true' ->
	      call 'erlang':'error'({'emo_printf_wrong', _c, apply 'emo_printf_kind'/1 (_v)})
	  <[]> when 'true' ->
	      call 'erlang':'error'({'emo_printf_count', 0})
	end

'emo_printf_kind'/1 =
    fun (_v) ->
	case _v of
	  <_x> when call 'erlang':'is_atom'(_x) -> #{#<66>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<108>(8,1,'integer',['unsigned'|['big']])}#
	  <_x> when call 'erlang':'is_integer'(_x) -> #{#<73>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<54>(8,1,'integer',['unsigned'|['big']]),#<52>(8,1,'integer',['unsigned'|['big']])}#
	  <_x> when call 'erlang':'is_float'(_x) -> #{#<70>(8,1,'integer',['unsigned'|['big']]),#<108>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<54>(8,1,'integer',['unsigned'|['big']]),#<52>(8,1,'integer',['unsigned'|['big']])}#
	  <_x> when call 'erlang':'is_binary'(_x) ->
	      case call 'erlang':'=:='(call 'erlang':'byte_size'(_x), 1) of
		<'true'> when 'true' -> #{#<67>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']])}#
		<'false'> when 'true' -> #{#<83>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']])}#
	      end
	  <_x> when call 'erlang':'=:='(call 'erlang':'element'(1, _x), 'emo_char') -> #{#<67>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']])}#
	  <_x> when call 'erlang':'is_list'(_x) -> #{#<65>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<121>(8,1,'integer',['unsigned'|['big']])}#
	  <_other> when 'true' -> #{#<118>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<108>(8,1,'integer',['unsigned'|['big']]),#<117>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']])}#
	end

'emo_emit'/7 =
    fun (_c, _f, _w, _p, _rest, _args, _acc) ->
	case _c of
	  <100> when 'true' -> apply 'emo_emit_int'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <105> when 'true' -> apply 'emo_emit_int'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <117> when 'true' -> apply 'emo_emit_uint'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <111> when 'true' -> apply 'emo_emit_uint'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <120> when 'true' -> apply 'emo_emit_uint'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <88> when 'true' -> apply 'emo_emit_uint'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <99> when 'true' -> apply 'emo_emit_char'/6 (_f, _w, _p, _rest, _args, _acc)
	  <115> when 'true' -> apply 'emo_emit_str'/6 (_f, _w, _p, _rest, _args, _acc)
	  <102> when 'true' -> apply 'emo_emit_float'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <70> when 'true' -> apply 'emo_emit_float'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <101> when 'true' -> apply 'emo_emit_float'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <69> when 'true' -> apply 'emo_emit_float'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <103> when 'true' -> apply 'emo_emit_float'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <71> when 'true' -> apply 'emo_emit_float'/7 (_c, _f, _w, _p, _rest, _args, _acc)
	  <97> when 'true' ->
	      call 'erlang':'error'({'emo_printf', #{#<112>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<58>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<120>(8,1,'integer',['unsigned'|['big']]),#<45>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<108>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<99>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<118>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<37>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<117>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<100>(8,1,'integer',['unsigned'|['big']])}#})
	  <65> when 'true' ->
	      call 'erlang':'error'({'emo_printf', #{#<112>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<58>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<120>(8,1,'integer',['unsigned'|['big']]),#<45>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<108>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<99>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<118>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<37>(8,1,'integer',['unsigned'|['big']]),#<65>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<117>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<100>(8,1,'integer',['unsigned'|['big']])}#})
	  <110> when 'true' ->
	      call 'erlang':'error'({'emo_printf', #{#<112>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<58>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<37>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<117>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<100>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<40>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<119>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<117>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<41>(8,1,'integer',['unsigned'|['big']])}#})
	  <112> when 'true' ->
	      call 'erlang':'error'({'emo_printf', #{#<112>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']]),#<58>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<37>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<96>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<117>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<100>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<40>(8,1,'integer',['unsigned'|['big']]),#<69>(8,1,'integer',['unsigned'|['big']]),#<109>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<32>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<115>(8,1,'integer',['unsigned'|['big']]),#<41>(8,1,'integer',['unsigned'|['big']])}#})
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_printf_bad_conversion', _other})
	end

%% The signed decimal forms: %d and %i.
'emo_emit_int'/7 =
    fun (_c, _f, _w, _p, _rest, _args, _acc) ->
	case apply 'emo_pop_int'/2 (_args, _c) of
	  <{_v, _a2}> when 'true' ->
	      case apply 'emo_int_parts'/3 (_v, _f, 'true') of
		<{_body, _sign}> when 'true' ->
		    let <_out> = apply 'emo_pad'/4 (_f, _w, _sign, _body)
		    in apply 'emo_printf_walk'/3 (_rest, _a2, [_out | _acc])
	      end
	end

%% The unsigned forms: %u, %o, %x, %X read the 64-bit pattern.
'emo_emit_uint'/7 =
    fun (_c, _f, _w, _p, _rest, _args, _acc) ->
	case apply 'emo_pop_int'/2 (_args, _c) of
	  <{_v, _a2}> when 'true' ->
	      let <_u> = call 'erlang':'band'(_v, 18446744073709551615)
	      in let <_body> =
	       case _c of
		 <117> when 'true' -> call 'erlang':'integer_to_binary'(_u)
		 <111> when 'true' ->
		     let <_o> = call 'erlang':'integer_to_binary'(_u, 8)
		     in case call 'erlang':'and'(call 'erlang':'element'(4, _f), call 'erlang':'/='(_u, 0)) of
			  <'true'> when 'true' ->
			      call 'erlang':'iolist_to_binary'([48, _o])
			  <'false'> when 'true' -> _o
			end
		 <120> when 'true' ->
		     let <_h> = call 'erlang':'integer_to_binary'(_u, 16)
		     in case call 'erlang':'and'(call 'erlang':'element'(4, _f), call 'erlang':'/='(_u, 0)) of
			  <'true'> when 'true' ->
			      call 'erlang':'iolist_to_binary'([#{#<48>(8,1,'integer',['unsigned'|['big']]),#<120>(8,1,'integer',['unsigned'|['big']])}#, call 'string':'lowercase'(_h)])
			  <'false'> when 'true' -> call 'string':'lowercase'(_h)
			end
		 <88> when 'true' ->
		     let <_h> = call 'erlang':'integer_to_binary'(_u, 16)
		     in case call 'erlang':'and'(call 'erlang':'element'(4, _f), call 'erlang':'/='(_u, 0)) of
			  <'true'> when 'true' ->
			      call 'erlang':'iolist_to_binary'([#{#<48>(8,1,'integer',['unsigned'|['big']]),#<88>(8,1,'integer',['unsigned'|['big']])}#, _h])
			  <'false'> when 'true' -> _h
			end
	       end
	      in let <_out> = apply 'emo_pad'/4 (_f, _w, #{}#, _body)
	      in apply 'emo_printf_walk'/3 (_rest, _a2, [_out | _acc])
	end

%% %d/%i sign split: the value carries '-', '+' and ' ' come from the
%%   flags.
'emo_int_parts'/3 =
    fun (_v, _f, _signed) ->
	case call 'erlang':'<'(_v, 0) of
	  <'true'> when 'true' ->
	      {call 'erlang':'integer_to_binary'(call 'erlang':'abs'(_v)), #{#<45>(8,1,'integer',['unsigned'|['big']])}#}
	  <'false'> when 'true' ->
	      case _signed of
		<'true'> when 'true' ->
		    case call 'erlang':'element'(2, _f) of
		      <'true'> when 'true' -> {call 'erlang':'integer_to_binary'(_v), #{#<43>(8,1,'integer',['unsigned'|['big']])}#}
		      <'false'> when 'true' ->
			  case call 'erlang':'element'(3, _f) of
			    <'true'> when 'true' -> {call 'erlang':'integer_to_binary'(_v), #{#<32>(8,1,'integer',['unsigned'|['big']])}#}
			    <'false'> when 'true' -> {call 'erlang':'integer_to_binary'(_v), #{}#}
			  end
		    end
		<'false'> when 'true' -> {call 'erlang':'integer_to_binary'(_v), #{}#}
	      end
	end

%% One conversion's padding: '-' wins over '0', the sign stays ahead of
%%   a zero fill, and inf/nan never zero-fill (ZeroOk).
'emo_pad'/4 =
    fun (_f, _w, _sign, _body) ->
	let <_minus> =
		case _w of
		  <{'value', _n}> when 'true' ->
		      call 'erlang':'or'(call 'erlang':'element'(1, _f), call 'erlang':'<'(_n, 0))
		  <{'none'}> when 'true' -> call 'erlang':'element'(1, _f)
		end
	   in let <_zero> =
		  call 'erlang':'and'(call 'erlang':'element'(5, _f), call 'erlang':'not'(_minus))
	   in let <_width> =
	       case _w of
		 <{'value', _n}> when 'true' -> call 'erlang':'abs'(_n)
		 <{'none'}> when 'true' -> 0
	       end
	   in let <_total> = call 'erlang':'+'(call 'erlang':'byte_size'(_sign), call 'erlang':'byte_size'(_body))
	   in case call 'erlang':'<'(_width, _total) of
		<'true'> when 'true' ->
		    call 'erlang':'iolist_to_binary'([_sign, _body])
		<'false'> when 'true' ->
		    let <_fill> = call 'erlang':'-'(_width, _total)
		    in case _minus of
			 <'true'> when 'true' ->
			     call 'erlang':'iolist_to_binary'([_sign, _body, call 'binary':'copy'(#{#<32>(8,1,'integer',['unsigned'|['big']])}#, _fill)])
			 <'false'> when 'true' ->
			     case call 'erlang':'and'(_zero, call 'erlang':'not'(_minus)) of
			       <'true'> when 'true' ->
				   call 'erlang':'iolist_to_binary'([_sign, call 'binary':'copy'(#{#<48>(8,1,'integer',['unsigned'|['big']])}#, _fill), _body])
			       <'false'> when 'true' ->
				   call 'erlang':'iolist_to_binary'([call 'binary':'copy'(#{#<32>(8,1,'integer',['unsigned'|['big']])}#, _fill), _sign, _body])
			     end
		       end
	      end

%% %c: a one-byte binary rides as-is; an integer truncates to a byte,
%%   exactly C's unsigned-char conversion. Space padding only.
'emo_emit_char'/6 =
    fun (_f, _w, _p, _rest, _args, _acc) ->
	case _args of
	  <[_v | _a2]> when call 'erlang':'=:='(call 'erlang':'element'(1, _v), 'emo_char') ->
	      let <_b> = call 'erlang':'element'(2, _v)
	      in let <_out> = apply 'emo_pad'/4 (call 'erlang':'setelement'(5, _f, 'false'), _w, #{}#, _b)
	      in apply 'emo_printf_walk'/3 (_rest, _a2, [_out | _acc])
	  <[_v | _a2]> when call 'erlang':'is_binary'(_v) ->
	      let <_out> = apply 'emo_pad'/4 (call 'erlang':'setelement'(5, _f, 'false'), _w, #{}#, _v)
	      in apply 'emo_printf_walk'/3 (_rest, _a2, [_out | _acc])
	  <[_v | _a2]> when call 'erlang':'is_integer'(_v) ->
	      let <_byte> = call 'erlang':'band'(_v, 255)
	      in case _byte of
		   <_b> when 'true' ->
		       let <_lit> = #{#<_b>(8,1,'integer',['unsigned'|['big']])}#
		       in let <_out> = apply 'emo_pad'/4 (call 'erlang':'setelement'(5, _f, 'false'), _w, #{}#, _lit)
		       in apply 'emo_printf_walk'/3 (_rest, _a2, [_out | _acc])
		 end
	  <[_v | _a2]> when 'true' ->
	      call 'erlang':'error'({'emo_printf_wrong', 99, apply 'emo_printf_kind'/1 (_v)})
	end

%% %s: bytes only, precision truncates, width pads with spaces — the
%%   `0` flag is undefined for strings in C and ignored here.
'emo_emit_str'/6 =
    fun (_f, _w, _p, _rest, _args, _acc) ->
	case _args of
	  <[_v | _a2]> when call 'erlang':'is_binary'(_v) ->
	      let <_body> =
		      case _p of
			<{'value', _n}> when 'true' ->
			    case call 'erlang':'<'(_n, call 'erlang':'byte_size'(_v)) of
			      <'true'> when 'true' ->
				  call 'binary':'part'(_v, 0, _n)
			      <'false'> when 'true' -> _v
			    end
			<{'omit'}> when 'true' -> _v
			<{'none'}> when 'true' -> _v
		      end
	      in let <_out> = apply 'emo_pad'/4 (call 'erlang':'setelement'(5, _f, 'false'), _w, #{}#, _body)
	      in apply 'emo_printf_walk'/3 (_rest, _a2, [_out | _acc])
	  <[_v | _a2]> when 'true' ->
	      call 'erlang':'error'({'emo_printf_wrong', 115, apply 'emo_printf_kind'/1 (_v)})
	end

%% The float family: the IEEE words decide the sign, inf and nan; the
%%   digits come from an exact expansion, rounded half to even.
'emo_emit_float'/7 =
    fun (_c, _f, _w, _p, _rest, _args, _acc) ->
	case _args of
	  <[_v | _a2]> when call 'erlang':'is_float'(_v) ->
	      case apply 'emo_float_parts'/1 (_v) of
		<{_s, _e11, _m}> when 'true' ->
	      let <_sign> =
		     case _s of
		       <1> when 'true' -> #{#<45>(8,1,'integer',['unsigned'|['big']])}#
		       <0> when 'true' ->
			   case call 'erlang':'element'(2, _f) of
			     <'true'> when 'true' -> #{#<43>(8,1,'integer',['unsigned'|['big']])}#
			     <'false'> when 'true' ->
				 case call 'erlang':'element'(3, _f) of
				   <'true'> when 'true' -> #{#<32>(8,1,'integer',['unsigned'|['big']])}#
				   <'false'> when 'true' -> #{}#
				 end
			   end
		     end
	      in let <_upper> = call 'erlang':'or'(call 'erlang':'=:='(_c, 70), call 'erlang':'or'(call 'erlang':'=:='(_c, 69), call 'erlang':'=:='(_c, 71)))
	      in let <_body> =
		     case _e11 of
		       <2047> when 'true' ->
			   let <_word> = case _m of
					  <0> when 'true' -> #{#<105>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<102>(8,1,'integer',['unsigned'|['big']])}#
					  <_other> when 'true' -> #{#<110>(8,1,'integer',['unsigned'|['big']]),#<97>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']])}#
					end
			   in case _upper of
				<'true'> when 'true' -> call 'string':'uppercase'(_word)
				<'false'> when 'true' -> _word
			      end
		       <_e> when 'true' ->
			   let <_pe> = case _e of
					<0> when 'true' -> 1074
					<_other> when 'true' -> call 'erlang':'-'(1075, _e)
				      end
			   in apply 'emo_float_conv'/5 (_c, _f, _m, _pe, _p)
		     end
	      in let <_out> = apply 'emo_pad'/4 (_f, _w, _sign, _body)
	      in apply 'emo_printf_walk'/3 (_rest, _a2, [_out | _acc])
		end
	  <[_v | _a2]> when 'true' ->
	      call 'erlang':'error'({'emo_printf_wrong', _c, apply 'emo_printf_kind'/1 (_v)})
	end

%% %f and %g keep six digits as C's defaults do; %e keeps six after the
%%   point. A negative `*` precision reads as omitted.
'emo_float_conv'/5 =
    fun (_c, _f, _m, _pe, _p) ->
	let <_prec> =
		case _p of
		  <{'value', _n}> when 'true' -> _n
		  <{'omit'}> when 'true' -> 'default'
		  <{'none'}> when 'true' -> 'default'
		end
	in case _c of
	     <102> when 'true' ->
		 apply 'emo_float_fixed'/4 (_m, _pe, apply 'emo_f_prec'/1 (_prec), call 'erlang':'element'(4, _f))
	     <70> when 'true' ->
		 apply 'emo_float_fixed'/4 (_m, _pe, apply 'emo_f_prec'/1 (_prec), call 'erlang':'element'(4, _f))
	     <101> when 'true' ->
		 let <_d> = apply 'emo_e_digits'/1 (_prec)
		 in case apply 'emo_float_sig'/3 (_m, _pe, _d) of
		      <{_q, _x}> when 'true' ->
			  apply 'emo_float_sci'/6 (_q, call 'erlang':'-'(_d, 1), _x, 'false', call 'erlang':'element'(4, _f), 'false')
		    end
	     <69> when 'true' ->
		 let <_d> = apply 'emo_e_digits'/1 (_prec)
		 in case apply 'emo_float_sig'/3 (_m, _pe, _d) of
		      <{_q, _x}> when 'true' ->
			  apply 'emo_float_sci'/6 (_q, call 'erlang':'-'(_d, 1), _x, 'true', call 'erlang':'element'(4, _f), 'false')
		    end
	     <103> when 'true' ->
		 apply 'emo_float_g'/5 (_m, _pe, apply 'emo_g_prec'/1 (_prec), 'false', call 'erlang':'element'(4, _f))
	     <71> when 'true' ->
		 apply 'emo_float_g'/5 (_m, _pe, apply 'emo_g_prec'/1 (_prec), 'true', call 'erlang':'element'(4, _f))
	   end

'emo_f_prec'/1 =
    fun (_prec) ->
	case _prec of
	  <'default'> when 'true' -> 6
	  <_n> when 'true' -> _n
	end

'emo_e_digits'/1 =
    fun (_prec) ->
	case _prec of
	  <'default'> when 'true' -> 7
	  <_n> when 'true' -> call 'erlang':'+'(_n, 1)
	end

'emo_g_prec'/1 =
    fun (_prec) ->
	case _prec of
	  <'default'> when 'true' -> 6
	  <0> when 'true' -> 1
	  <_n> when 'true' -> _n
	end

%% The digits take the value as M / 2^pe, a power of two divided out.
%%   From 2^53 up the exponent turns pe negative — a whole number of
%%   doublings, which fold into M and bring pe back to zero. `emo_pow2`
%%   counts down to zero, so a negative power would never end.
'emo_fold_pe'/2 =
    fun (_m, _pe) ->
	case call 'erlang':'<'(_pe, 0) of
	  <'true'> when 'true' -> {call 'erlang':'*'(_m, apply 'emo_pow2'/1 (call 'erlang':'-'(0, _pe))), 0}
	  <'false'> when 'true' -> {_m, _pe}
	end

%% %f: value × 10^prec rounded to an integer, then the point goes back
%%   in `prec` digits from the right.
'emo_float_fixed'/4 =
    fun (_m, _pe, _prec, _hash) ->
	case apply 'emo_fold_pe'/2 (_m, _pe) of
	  <{_m2, _pe2}> when 'true' ->
	      let <_num> = call 'erlang':'*'(_m2, apply 'emo_pow10'/1 (_prec))
	      in let <_den> = apply 'emo_pow2'/1 (_pe2)
	      in let <_q> = case _pe2 of
			      <0> when 'true' -> _num
			      <_other> when 'true' ->
				  apply 'emo_round'/3 (call 'erlang':'div'(_num, _den), call 'erlang':'rem'(_num, _den), _den)
				end
	      in let <_s> = apply 'emo_zeropad'/2 (call 'erlang':'integer_to_binary'(_q), call 'erlang':'+'(_prec, 1))
	      in case call 'erlang':'<'(_prec, 1) of
		  <'true'> when 'true' ->
		      case _hash of
			<'true'> when 'true' -> call 'erlang':'iolist_to_binary'([_s, #{#<46>(8,1,'integer',['unsigned'|['big']])}#])
			<'false'> when 'true' -> _s
		      end
		  <'false'> when 'true' ->
		      let <_cut> = call 'erlang':'-'(call 'erlang':'byte_size'(_s), _prec)
		      in call 'erlang':'iolist_to_binary'([call 'binary':'part'(_s, 0, _cut), #{#<46>(8,1,'integer',['unsigned'|['big']])}#, call 'binary':'part'(_s, _cut, _prec)])
		end
	  end

%% The (Q, X) significant-digit form: value ≈ Q × 10^(X − D + 1), Q
%%   carrying D digits, correctly rounded; the exponent adjusts up when
%%   the rounding bumps the leading digit.
'emo_float_sig'/3 =
    fun (_m, _pe, _d) ->
	case _m of
	  <0> when 'true' -> {0, 0}
	  <_other> when 'true' ->
	      case apply 'emo_fold_pe'/2 (_m, _pe) of
		<{_m2, _pe2}> when 'true' ->
		    let <_est> = call 'erlang':'trunc'(call 'erlang':'-'(call 'math':'log10'(call 'erlang':'float'(_m2)), call 'erlang':'*'(0.3010299956639812, call 'erlang':'float'(_pe2))))
		    in let <_x1> = apply 'emo_x_down'/3 (_m2, _pe2, _est)
		    in let <_x> = apply 'emo_x_up'/3 (_m2, _pe2, _x1)
		    in let <_shift> = call 'erlang':'-'(call 'erlang':'-'(_d, 1), _x)
		    in case call 'erlang':'=<'(0, _shift) of
			 <'true'> when 'true' ->
			     apply 'emo_sig_round'/4 (call 'erlang':'*'(_m2, apply 'emo_pow10'/1 (_shift)), apply 'emo_pow2'/1 (_pe2), _d, _x)
			 <'false'> when 'true' ->
			     apply 'emo_sig_round'/4 (_m2, call 'erlang':'*' (apply 'emo_pow2'/1 (_pe2), apply 'emo_pow10'/1 (call 'erlang':'abs'(_shift))), _d, _x)
		       end
	      end
	end

%% The rounding tail of 'emo_float_sig': Q from Num/Den, then the
%%   leading-digit bump.
'emo_sig_round'/4 =
    fun (_num, _den, _d, _x) ->
	let <_q> = apply 'emo_round'/3 (call 'erlang':'div'(_num, _den), call 'erlang':'rem'(_num, _den), _den)
	in case call 'erlang':'=<'(apply 'emo_pow10'/1 (_d), _q) of
	     <'true'> when 'true' -> {apply 'emo_pow10'/1 (call 'erlang':'-'(_d, 1)), call 'erlang':'+'(_x, 1)}
	     <'false'> when 'true' -> {_q, _x}
	   end

'emo_x_down'/3 =
    fun (_m, _pe, _x) ->
	case apply 'emo_cmp_pow10'/3 (_m, _pe, _x) of
	  <_r> when call 'erlang':'<'(_r, 0) -> apply 'emo_x_down'/3 (_m, _pe, call 'erlang':'-'(_x, 1))
	  <_r> when 'true' -> _x
	end

'emo_x_up'/3 =
    fun (_m, _pe, _x) ->
	case apply 'emo_cmp_pow10'/3 (_m, _pe, call 'erlang':'+'(_x, 1)) of
	  <_r> when call 'erlang':'=<'(0, _r) -> apply 'emo_x_up'/3 (_m, _pe, call 'erlang':'+'(_x, 1))
	  <_r> when 'true' -> _x
	end

%% sign(M / 2^pe − 10^x), exact: cross-multiplied into integers.
'emo_cmp_pow10'/3 =
    fun (_m, _pe, _x) ->
	let <_lnum> = _m
	in let <_lden> = apply 'emo_pow2'/1 (_pe)
	in case call 'erlang':'=<'(0, _x) of
	     <'true'> when 'true' ->
		 apply 'emo_cmp_tail'/4 (_lnum, _lden, apply 'emo_pow10'/1 (_x), 1)
	     <'false'> when 'true' ->
		 apply 'emo_cmp_tail'/4 (_lnum, _lden, 1, apply 'emo_pow10'/1 (call 'erlang':'abs'(_x)))
	   end

'emo_cmp_tail'/4 =
    fun (_lnum, _lden, _rnum, _rden) ->
	let <_l> = call 'erlang':'*'(_lnum, _rden)
	in let <_r> = call 'erlang':'*'(_rnum, _lden)
	in case call 'erlang':'<'(_l, _r) of
	     <'true'> when 'true' -> -1
	     <'false'> when 'true' ->
		 case call 'erlang':'=:='(_l, _r) of
		   <'true'> when 'true' -> 0
		   <'false'> when 'true' -> 1
		 end
	   end

%% %g: P significant digits, style f when the rounded exponent sits in
%%   [-4, P), style e otherwise; trailing zeros go unless '#'.
'emo_float_g'/5 =
    fun (_m, _pe, _p, _upper, _hash) ->
	case _m of
	  <0> when 'true' ->
	      case _hash of
		<'true'> when 'true' ->
		    case call 'erlang':'>'(_p, 1) of
		      <'true'> when 'true' ->
			  call 'erlang':'iolist_to_binary'([#{#<48>(8,1,'integer',['unsigned'|['big']]),#<46>(8,1,'integer',['unsigned'|['big']])}#, call 'binary':'copy'(#{#<48>(8,1,'integer',['unsigned'|['big']])}#, call 'erlang':'-'(_p, 1))])
		      <'false'> when 'true' -> #{#<48>(8,1,'integer',['unsigned'|['big']]),#<46>(8,1,'integer',['unsigned'|['big']])}#
		    end
		<'false'> when 'true' -> #{#<48>(8,1,'integer',['unsigned'|['big']])}#
	      end
	  <_other> when 'true' ->
	      case apply 'emo_float_sig'/3 (_m, _pe, _p) of
		<{_q, _x}> when 'true' ->
		    case call 'erlang':'and'(call 'erlang':'=<'(-4, _x), call 'erlang':'<'(_x, _p)) of
		      <'true'> when 'true' ->
			  apply 'emo_g_fixed'/4 (_q, _p, _x, _hash)
		      <'false'> when 'true' ->
			  apply 'emo_float_sci'/6 (_q, call 'erlang':'-'(_p, 1), _x, _upper, _hash, call 'erlang':'not'(_hash))
		    end
	      end
	end

%% The f style of %g, built straight from the (Q, X) digits. The
%%   trailing zeros go from the fraction alone: a body with no point
%%   keeps its integer's (123450, where a whole-body trim said 12345).
'emo_g_fixed'/4 =
    fun (_q, _p, _x, _hash) ->
	let <_s> = apply 'emo_zeropad'/2 (call 'erlang':'integer_to_binary'(_q), _p)
	in let <_body> =
	       case call 'erlang':'<'(_x, 0) of
		 <'true'> when 'true' ->
		     call 'erlang':'iolist_to_binary'([#{#<48>(8,1,'integer',['unsigned'|['big']]),#<46>(8,1,'integer',['unsigned'|['big']])}#, call 'binary':'copy'(#{#<48>(8,1,'integer',['unsigned'|['big']])}#, call 'erlang':'abs'(call 'erlang':'+'(_x, 1))), _s])
		 <'false'> when 'true' ->
		     case call 'erlang':'=<'(_p, call 'erlang':'+'(_x, 1)) of
		       <'true'> when 'true' ->
			   call 'erlang':'iolist_to_binary'([_s, call 'binary':'copy'(#{#<48>(8,1,'integer',['unsigned'|['big']])}#, call 'erlang':'-'(call 'erlang':'+'(_x, 1), _p))])
		       <'false'> when 'true' ->
			   let <_cut> = call 'erlang':'+'(_x, 1)
			   in call 'erlang':'iolist_to_binary'([call 'binary':'part'(_s, 0, _cut), #{#<46>(8,1,'integer',['unsigned'|['big']])}#, call 'binary':'part'(_s, _cut, call 'erlang':'-'(_p, _cut))])
		     end
	       end
	in case _hash of
	     <'true'> when 'true' -> _body
	     <'false'> when 'true' ->
		 case call 'binary':'match'(_body, #{#<46>(8,1,'integer',['unsigned'|['big']])}#) of
		   <'nomatch'> when 'true' -> _body
		   <_at> when 'true' ->
		       let <_t> = call 'string':'trim'(_body, 'trailing', [48])
		       in case call 'binary':'last'(_t) of
			    <46> when 'true' ->
				call 'binary':'part'(_t, 0, call 'erlang':'-'(call 'erlang':'byte_size'(_t), 1))
			    <_c> when 'true' -> _t
			  end
		 end
	   end

%% d.ddd…e±XX from a (Q, X) rendering with Frac fraction digits;
%%   Strip removes trailing zeros (the %g rule), '#' keeps a bare point
%%   when no fraction digits remain.
'emo_float_sci'/6 =
    fun (_q, _frac, _x, _upper, _hash, _strip) ->
	let <_s> = apply 'emo_zeropad'/2 (call 'erlang':'integer_to_binary'(_q), call 'erlang':'+'(_frac, 1))
	in let <_raw> = case call 'erlang':'<'(0, _frac) of
			  <'true'> when 'true' ->
			      call 'binary':'part'(_s, 1, _frac)
			  <'false'> when 'true' -> #{}#
			end
	in let <_t> = case _strip of
			<'true'> when 'true' -> call 'string':'trim'(_raw, 'trailing', [48])
			<'false'> when 'true' -> _raw
		      end
	in let <_fracb> =
	       case call 'erlang':'byte_size'(_t) of
		 <0> when 'true' ->
		     case _hash of
		       <'true'> when 'true' -> #{#<46>(8,1,'integer',['unsigned'|['big']])}#
		       <'false'> when 'true' -> #{}#
		     end
		 <_n> when 'true' -> call 'erlang':'iolist_to_binary'([#{#<46>(8,1,'integer',['unsigned'|['big']])}#, _t])
	       end
	in let <_e> = case _upper of
			<'true'> when 'true' -> #{#<69>(8,1,'integer',['unsigned'|['big']])}#
			<'false'> when 'true' -> #{#<101>(8,1,'integer',['unsigned'|['big']])}#
		      end
	in let <_esign> = case call 'erlang':'<'(_x, 0) of
			    <'true'> when 'true' -> #{#<45>(8,1,'integer',['unsigned'|['big']])}#
			    <'false'> when 'true' -> #{#<43>(8,1,'integer',['unsigned'|['big']])}#
			  end
	in let <_abs> = call 'erlang':'abs'(_x)
	in let <_expb> =
	       case call 'erlang':'<'(_abs, 10) of
		 <'true'> when 'true' ->
		     call 'erlang':'iolist_to_binary'([_esign, 48, call 'erlang':'integer_to_binary'(_abs)])
		 <'false'> when 'true' ->
		     call 'erlang':'iolist_to_binary'([_esign, call 'erlang':'integer_to_binary'(_abs)])
	       end
	in call 'erlang':'iolist_to_binary'([call 'binary':'part'(_s, 0, 1), _fracb, _e, _expb])

%% The IEEE words: (S, E11, M52) of one double, big-endian bytes folded
%%   into an integer — no binary pattern matching in the emitted core.
'emo_float_parts'/1 =
    fun (_f) ->
	let <_b> = #{#<_f>(64,1,'float',['unsigned'|['big']])}#
	in apply 'emo_float_bits'/3 (_b, 0, 0)

'emo_float_bits'/3 =
    fun (_b, _i, _acc) ->
	case _i of
	  <8> when 'true' ->
	      let <_s> = call 'erlang':'div'(_acc, 9223372036854775808)
	      in let <_e> = call 'erlang':'band'(call 'erlang':'div'(_acc, 4503599627370496), 2047)
	      in case _e of
		   <0> when 'true' -> {_s, 0, call 'erlang':'band'(_acc, 4503599627370495)}
		   <_e> when 'true' ->
		       {_s, _e, call 'erlang':'+'(call 'erlang':'band'(_acc, 4503599627370495), 4503599627370496)}
		 end
	  <_i> when 'true' ->
	      apply 'emo_float_bits'/3 (_b, call 'erlang':'+'(_i, 1), call 'erlang':'+'(call 'erlang':'*'(_acc, 256), call 'binary':'at'(_b, _i)))
	end

%% Round Q + R/Den to nearest, ties to even.
'emo_round'/3 =
    fun (_q, _r, _den) ->
	let <_t> = call 'erlang':'*'(_r, 2)
	in case call 'erlang':'<'(_den, _t) of
	     <'true'> when 'true' -> call 'erlang':'+'(_q, 1)
	     <'false'> when 'true' ->
		 case call 'erlang':'=:='(_t, _den) of
		   <'true'> when 'true' -> call 'erlang':'+'(_q, call 'erlang':'band'(_q, 1))
		   <'false'> when 'true' -> _q
		 end
	   end

'emo_pow10'/1 =
    fun (_n) ->
	case _n of
	  <0> when 'true' -> 1
	  <_n> when 'true' -> call 'erlang':'*' (10, apply 'emo_pow10'/1 (call 'erlang':'-'(_n, 1)))
	end

'emo_pow2'/1 =
    fun (_n) ->
	case _n of
	  <0> when 'true' -> 1
	  <_n> when 'true' -> call 'erlang':'*' (2, apply 'emo_pow2'/1 (call 'erlang':'-'(_n, 1)))
	end

%% Left-pad a digit binary to at least Len digits with zeros.
'emo_zeropad'/2 =
    fun (_s, _len) ->
	case call 'erlang':'=<'(_len, call 'erlang':'byte_size'(_s)) of
	  <'true'> when 'true' -> _s
	  <'false'> when 'true' ->
	      call 'erlang':'iolist_to_binary'([call 'binary':'copy'(#{#<48>(8,1,'integer',['unsigned'|['big']])}#, call 'erlang':'-'(_len, call 'erlang':'byte_size'(_s))), _s])
	end

%% The root process is the program. 'main'/0 owns this table, registers
%% every process it spawns in it, and kills the survivors on its way
%% out — a child never outlives the root, whatever the root did.
'emo_root_table'/0 =
    fun () ->
	case call 'ets':'whereis'('emo_procs') of
	  <'undefined'> when 'true' ->
	      call 'ets':'new'('emo_procs', ['named_table', 'public', 'set'])
	  <_t> when 'true' -> _t
	end

%% The cell store: the root-owned public table a Bytes buffer and an
%%   Array's tuple live in. The key crosses a spawn's fun environment
%%   and both processes hit one row — the interp's spawn-arg alias, the
%%   same heap cell seen from two stacks. The send still copies: the
%%   pack hands the raw contents across and the receiver re-registers
%%   them under its own fresh key.
'emo_cells_table'/0 =
    fun () ->
	case call 'ets':'whereis'('emo_cells') of
	  <'undefined'> when 'true' ->
	      call 'ets':'new'('emo_cells', ['named_table', 'public', 'set'])
	  <_t> when 'true' -> _t
	end

'emo_cell_get'/1 =
    fun (_k) ->
	case call 'ets':'lookup'(apply 'emo_cells_table'/0 (), _k) of
	  <[{_rk, _v}]> when 'true' -> _v
	  <[]> when 'true' -> call 'erlang':'error'({'emo_cell_gone', _k})
	end

'emo_cell_put'/2 =
    fun (_k, _v) ->
	do call 'ets':'insert'(apply 'emo_cells_table'/0 (), {_k, _v}) _k

%% ---- The claim discipline (the c target's T49 model, ETS edition) ----
%%
%%   Every key the cells table holds carries a reference count in one
%%   row keyed {_k, 'rc'} — the atom cannot collide with the array's
%%   integer element indexes or the List's 'f'/'b'/'n' row tags. A key
%%   is born holding one claim ('emo_rc_new'); every binding or store
%%   that keeps a tagged value takes its own claim through
%%   'emo_tag_retain', every drop releases through 'emo_tag_release',
%%   and the release that reads zero walks the kind's rows deleting
%%   them, releasing nested values on the way. Expression births pool
%%   their claims in a process-dictionary list that every statement
%%   boundary drains — the c target's autorelease pool, one PD list for
%%   its ETS counters. Unbalanced counts fail loud ('emo_cell_gone' or
%%   the update_counter badarg), never silent.

'emo_rc_new'/0 =
    fun () ->
	let <_k> = call 'erlang':'make_ref'()
	in do call 'ets':'insert'
	      (apply 'emo_cells_table'/0 (), {{_k, 'rc'}, 1})
	   _k

'emo_rc_bump'/2 =
    fun (_k, _d) ->
	do call 'ets':'update_counter'
	      (apply 'emo_cells_table'/0 (), {_k, 'rc'}, _d)
	   'ok'

'emo_rc_dec'/1 =
    fun (_k) ->
	call 'ets':'update_counter'
	  (apply 'emo_cells_table'/0 (), {_k, 'rc'}, -1)

'emo_tag_retain'/1 =
    fun (_v) ->
	case _v of
	  <{'emo_array', _k}> when 'true' ->
	      do apply 'emo_rc_bump'/2 (_k, 1) _v
	  <{'emo_bytes', _k}> when 'true' ->
	      do apply 'emo_rc_bump'/2 (_k, 1) _v
	  <{'emo_list', _k}> when 'true' ->
	      do apply 'emo_rc_bump'/2 (_k, 1) _v
	  <{'emo_builder', _k}> when 'true' ->
	      do apply 'emo_rc_bump'/2 (_k, 1) _v
	  <{'emo_map', _k}> when 'true' ->
	      do apply 'emo_rc_bump'/2 (_k, 1) _v
	  <_r> when call 'erlang':'is_reference'(_r) ->
	      do apply 'emo_rc_bump'/2 (_r, 1) _v
	  <_> when 'true' -> _v
	end

'emo_tag_release'/1 =
    fun (_v) ->
	case _v of
	  <{'emo_array', _k}> when 'true' ->
		 case apply 'emo_rc_dec'/1 (_k) of
		   <0> when 'true' -> apply 'emo_cell_drop_array'/1 (_k)
		   <_> when 'true' -> 'ok'
		 end
	  <{'emo_bytes', _k}> when 'true' ->
	      case apply 'emo_rc_dec'/1 (_k) of
		<0> when 'true' -> apply 'emo_cell_drop_bytes'/1 (_k)
		<_> when 'true' -> 'ok'
	      end
	  <{'emo_list', _k}> when 'true' ->
	      case apply 'emo_rc_dec'/1 (_k) of
		<0> when 'true' -> apply 'emo_cell_drop_list'/1 (_k)
		<_> when 'true' -> 'ok'
	      end
	  <{'emo_builder', _k}> when 'true' ->
	      case apply 'emo_rc_dec'/1 (_k) of
		<0> when 'true' -> apply 'emo_cell_drop_builder'/1 (_k)
		<_> when 'true' -> 'ok'
	      end
	  <{'emo_map', _k}> when 'true' ->
	      case apply 'emo_rc_dec'/1 (_k) of
		<0> when 'true' -> apply 'emo_cell_drop_map'/1 (_k)
		<_> when 'true' -> 'ok'
	      end
	  <_r> when call 'erlang':'is_reference'(_r) ->
	      case apply 'emo_rc_dec'/1 (_r) of
		<0> when 'true' -> apply 'emo_cell_drop_box'/1 (_r)
		<_> when 'true' -> 'ok'
	      end
	  <_> when 'true' -> 'ok'
	end

%% A helper frame's return releases the enclosing frame's claims: the
%%   values ride a runtime list from the site (one parameter through the
%%   loop, continuation or receive gate), so one walk covers whatever a
%%   source frame held without naming its bindings in the helper.

'emo_unwind_release'/1 =
    fun (_xs) ->
	case _xs of
	  <[_h | _t]> when 'true' ->
	      do apply 'emo_tag_release'/1 (_h)
		 apply 'emo_unwind_release'/1 (_t)
	  <[]> when 'true' -> 'ok'
	end

%% The answer boundary: a def's answer travels as a VM term, and a
%%   plain tuple or instance is a term no runtime counts — so the
%%   answer's retain and the pool's release both walk the term
%%   structurally, claiming (then giving back) every tag riding
%%   inside. Tags themselves claim as tags; scalars pass through. The
%%   pair is balanced, so every inner value stays alive between the
%%   callee's frame and the caller's binding, and the inner claims
%%   that a construction pinned stay pinned (the documented leak
%%   class).

'emo_answer_retain'/1 =
    fun (_v) ->
	case _v of
	  <{'emo_array', _k}> when 'true' ->
	      do apply 'emo_rc_bump'/2 (_k, 1) _v
	  <{'emo_bytes', _k}> when 'true' ->
	      do apply 'emo_rc_bump'/2 (_k, 1) _v
	  <{'emo_list', _k}> when 'true' ->
	      do apply 'emo_rc_bump'/2 (_k, 1) _v
	  <{'emo_builder', _k}> when 'true' ->
	      do apply 'emo_rc_bump'/2 (_k, 1) _v
	  <{'emo_map', _k}> when 'true' ->
	      do apply 'emo_rc_bump'/2 (_k, 1) _v
	  <_r> when call 'erlang':'is_reference'(_r) ->
	      case call 'ets':'member'(apply 'emo_cells_table'/0 (), {_r, 'rc'}) of
		<'true'> when 'true' ->
		    do apply 'emo_rc_bump'/2 (_r, 1)
		       _v
		<'false'> when 'true' ->
		    %% a bare ref with no rc row claims nothing: the
		    %% atomics' cells ride bare refs no counting owns
		    _v
	      end
	  <_t> when call 'erlang':'is_tuple'(_t) ->
	      do apply 'emo_answer_retain_walk'/2
		   (_t, call 'erlang':'tuple_size'(_t))
		 _v
	  <_other> when 'true' -> _v
	end


'emo_answer_retain_walk'/2 =
    fun (_t, _i) ->
	case _i of
	  <0> when 'true' -> _t
	  <_n> when 'true' ->
	      do apply 'emo_answer_retain'/1 (call 'erlang':'element'(_n, _t))
		 apply 'emo_answer_retain_walk'/2
		   (_t, call 'erlang':'-'(_n, 1))
	end

'emo_struct_release'/1 =
    fun (_v) ->
	case _v of
	  <{'emo_array', _k}> when 'true' ->
	      case apply 'emo_rc_dec'/1 (_k) of
		<0> when 'true' -> apply 'emo_cell_drop_array'/1 (_k)
		<_> when 'true' -> 'ok'
	      end
	  <{'emo_bytes', _k}> when 'true' ->
	      case apply 'emo_rc_dec'/1 (_k) of
		<0> when 'true' -> apply 'emo_cell_drop_bytes'/1 (_k)
		<_> when 'true' -> 'ok'
	      end
	  <{'emo_list', _k}> when 'true' ->
	      case apply 'emo_rc_dec'/1 (_k) of
		<0> when 'true' -> apply 'emo_cell_drop_list'/1 (_k)
		<_> when 'true' -> 'ok'
	      end
	  <{'emo_builder', _k}> when 'true' ->
	      case apply 'emo_rc_dec'/1 (_k) of
		<0> when 'true' -> apply 'emo_cell_drop_builder'/1 (_k)
		<_> when 'true' -> 'ok'
	      end
	  <{'emo_map', _k}> when 'true' ->
	      case apply 'emo_rc_dec'/1 (_k) of
		<0> when 'true' -> apply 'emo_cell_drop_map'/1 (_k)
		<_> when 'true' -> 'ok'
	      end
	  <_r> when call 'erlang':'is_reference'(_r) ->
	      case apply 'emo_rc_dec'/1 (_r) of
		<0> when 'true' -> apply 'emo_cell_drop_box'/1 (_r)
		<_> when 'true' -> 'ok'
	      end
	  <_t> when call 'erlang':'is_tuple'(_t) ->
	      case call 'erlang':'element'(1, _t) of
		<_e> when call 'erlang':'is_atom'(_e) -> 'ok'
		<_o> when 'true' ->
		    apply 'emo_struct_release_walk'/2
		      (_t, call 'erlang':'tuple_size'(_t))
	      end
	  <_other> when 'true' -> 'ok'
	end

'emo_struct_release_walk'/2 =
    fun (_t, _i) ->
	case _i of
	  <0> when 'true' -> 'ok'
	  <_n> when 'true' ->
	      do apply 'emo_tag_release'/1 (call 'erlang':'element'(_n, _t))
		 apply 'emo_struct_release_walk'/2
		   (_t, call 'erlang':'-'(_n, 1))
	end

%% The kind walks: delete the rc row first (a nested release of this
%%   same key inside the walk then re-rc's nothing), release every
%%   value, delete every row. A Box's payload lives under the bare ref;
%%   the Map's keys ride the order rows and its values the value rows
%%   (the normalized key inside a value row's key is the same term,
%%   never a second claim). The array and the builder walk by index from
%%   their length row — a lookup and a delete per slot, no table scan —
%%   so dropping a short array costs nothing per row the table holds
%%   for everyone else (a `match_object` sweep is quadratic on a table
%%   that stays large); a length row gone missing (a birth interrupted
%%   mid-walk) falls back to the sweep.

'emo_cell_drop_rows'/1 =
    fun (_rows) ->
	case _rows of
	  <[{_row, _v} | _rest]> when 'true' ->
	      do apply 'emo_tag_release'/1 (_v)
		 do call 'ets':'delete'(apply 'emo_cells_table'/0 (), _row)
		    apply 'emo_cell_drop_rows'/1 (_rest)
	  <[]> when 'true' -> 'ok'
	end

%% release and delete the slots [_i .. 0] of a key, each row keyed
%%   {_k, _i}

'emo_cell_drop_slots'/3 =
    fun (_t, _k, _i) ->
	case call 'erlang':'>='(_i, 0) of
	  <'true'> when 'true' ->
	      let <_v> = call 'ets':'lookup_element'(_t, {_k, _i}, 2)
	      in do apply 'emo_tag_release'/1 (_v)
		 do call 'ets':'delete'(_t, {_k, _i})
		    apply 'emo_cell_drop_slots'/3
		      (_t, _k, call 'erlang':'-'(_i, 1))
	  <'false'> when 'true' -> 'ok'
	end

%% the same for the rows keyed {_k, 'i', _i}

'emo_cell_drop_items'/3 =
    fun (_t, _k, _i) ->
	case call 'erlang':'>='(_i, 0) of
	  <'true'> when 'true' ->
	      let <_v> = call 'ets':'lookup_element'(_t, {_k, 'i', _i}, 2)
	      in do apply 'emo_tag_release'/1 (_v)
		 do call 'ets':'delete'(_t, {_k, 'i', _i})
		    apply 'emo_cell_drop_items'/3
		      (_t, _k, call 'erlang':'-'(_i, 1))
	  <'false'> when 'true' -> 'ok'
	end

'emo_cell_drop_array'/1 =
    fun (_k) ->
	let <_tab> = apply 'emo_cells_table'/0 ()
	in do call 'ets':'delete'(_tab, {_k, 'rc'})
	   case catch call 'ets':'lookup_element'(_tab, {_k, 'n'}, 2) of
	     <{'EXIT', _e}> when 'true' ->
		 apply 'emo_cell_drop_rows'/1
		   (call 'ets':'match_object'(_tab, {{_k, '$1'}, '$2'}))
	     <_len> when 'true' ->
		 do apply 'emo_cell_drop_slots'/3
		    (_tab, _k, call 'erlang':'-'(_len, 1))
		    call 'ets':'delete'(_tab, {_k, 'n'})
	   end

'emo_cell_drop_bytes'/1 =
    fun (_k) ->
	do call 'ets':'delete'(apply 'emo_cells_table'/0 (), {_k, 'rc'})
	   call 'ets':'match_delete'(apply 'emo_cells_table'/0 (), {{_k, '_'}, '_'})

'emo_cell_drop_list'/1 =
    fun (_k) ->
	do call 'ets':'delete'(apply 'emo_cells_table'/0 (), {_k, 'rc'})
	   do apply 'emo_cell_drop_rows'/1
		(call 'ets':'match_object'
		   (apply 'emo_cells_table'/0 (), {{_k, 'i', '$1'}, '$2'}))
	      do call 'ets':'delete'(apply 'emo_cells_table'/0 (), {_k, 'f'})
		 do call 'ets':'delete'(apply 'emo_cells_table'/0 (), {_k, 'b'})
		    call 'ets':'delete'(apply 'emo_cells_table'/0 (), {_k, 'n'})

'emo_cell_drop_builder'/1 =
    fun (_k) ->
	let <_tab> = apply 'emo_cells_table'/0 ()
	in do call 'ets':'delete'(_tab, {_k, 'rc'})
	   case catch call 'ets':'lookup_element'(_tab, {_k, 'n'}, 2) of
	     <{'EXIT', _e}> when 'true' ->
		 apply 'emo_cell_drop_rows'/1
		   (call 'ets':'match_object'(_tab, {{_k, 'i', '$1'}, '$2'}))
	     <_len> when 'true' ->
		 do apply 'emo_cell_drop_items'/3
		    (_tab, _k, call 'erlang':'-'(_len, 1))
		    call 'ets':'delete'(_tab, {_k, 'n'})
	   end

'emo_cell_drop_map'/1 =
    fun (_k) ->
	do call 'ets':'delete'(apply 'emo_cells_table'/0 (), {_k, 'rc'})
	   do apply 'emo_cell_drop_rows'/1
		(call 'ets':'match_object'
		   (apply 'emo_cells_table'/0 (), {{_k, 'o', '$1'}, '$2'}))
	      do apply 'emo_cell_drop_rows'/1
		   (call 'ets':'match_object'
		      (apply 'emo_cells_table'/0 (), {{_k, 'v', '$1'}, '$2'}))
		 call 'ets':'delete'(apply 'emo_cells_table'/0 (), {_k, 'n'})

'emo_cell_drop_box'/1 =
    fun (_k) ->
	case call 'ets':'lookup'(apply 'emo_cells_table'/0 (), _k) of
	  <[{_rk, _v}]> when 'true' ->
	      do call 'ets':'delete'(apply 'emo_cells_table'/0 (), {_k, 'rc'})
		 do call 'ets':'delete'(apply 'emo_cells_table'/0 (), _k)
		    apply 'emo_tag_release'/1 (_v)
	  <[]> when 'true' -> 'ok'
	end

%% The statement pool: births record their claim here, every statement
%%   boundary erases and releases the list. One PD key, one list, per
%%   process — a spawned child starts empty.

'emo_pool_add'/1 =
    fun (_v) ->
	case call 'erlang':'get'('emo_pool') of
	  <'undefined'> when 'true' ->
	      do call 'erlang':'put'('emo_pool', [_v]) _v
	  <_l> when 'true' ->
	      do call 'erlang':'put'('emo_pool', [_v | _l]) _v
	end

'emo_drain'/0 =
    fun () ->
	case call 'erlang':'erase'('emo_pool') of
	  <'undefined'> when 'true' -> 'ok'
	  <_l> when 'true' -> apply 'emo_drain_walk'/1 (_l)
	end

%% The def frames scope the pool: a def enters by saving the caller's
%%   pooled births (the atom when the caller holds none — the frame
%%   list still owes the caller its slot) and starting an empty frame
%%   list, and exits by handing the caller's list back. A frame exit
%%   that drained the whole process pool would release the caller's
%%   in-flight argument births (the xml_demo children array died
%%   exactly there, inside the inner xml.element's exit), so the frames
%%   nest instead. The exit protocol drains the frame's own births
%%   before the restore, so the restore reads nothing from the pool
%%   key — an earlier restore that branched on it skipped the caller's
%%   hand-back on every drained exit, and the births a caller pooled
%%   ahead of a call (`f([1, 2])`) stayed on the frame stack for good.
%%   A raise restores the caller's list without draining — the def's
%%   own pooled births ride the dead frame, the documented leak
%%   direction.

'emo_pool_enter'/0 =
    fun () ->
	let <_l> = call 'erlang':'erase'('emo_pool')
	in case call 'erlang':'get'('emo_pool_frames') of
	     <'undefined'> when 'true' ->
		 do call 'erlang':'put'('emo_pool_frames', [_l])
		    do call 'erlang':'put'('emo_pool', []) 'ok'
	     <_st> when 'true' ->
		 do call 'erlang':'put'('emo_pool_frames', [_l | _st])
		    do call 'erlang':'put'('emo_pool', []) 'ok'
	   end

'emo_pool_restore'/0 =
    fun () ->
	do call 'erlang':'erase'('emo_pool')
	   case call 'erlang':'erase'('emo_pool_frames') of
	     <[_l | _rest]> when 'true' ->
		 do call 'erlang':'put'('emo_pool_frames', _rest)
		    do call 'erlang':'put'('emo_pool', _l) 'ok'
	     <[]> when 'true' -> 'ok'
	     <'undefined'> when 'true' -> 'ok'
	   end

%%   the pool's entries are birth tags: the plain tag release pairs
%%   the birth claim exactly. The answer boundary's structural retain
%%   (the +1s an answer walk hands the caller) releases nowhere — the
%%   safe leak direction; the pins of the terms that carry those tags
%%   keep them alive instead.

'emo_drain_walk'/1 =
    fun (_l) ->
	case _l of
	  <[_v | _rest]> when 'true' ->
	      do apply 'emo_tag_release'/1 (_v)
		 apply 'emo_drain_walk'/1 (_rest)
	  <[]> when 'true' -> 'ok'
	end

%% The write barrier in one call: the cell takes the new value's claim
%%   before the old one drops, the Box's replace and a captured var's
%%   rebinding both land here.

'emo_cell_swap'/2 =
    fun (_k, _v) ->
	case call 'ets':'lookup'(apply 'emo_cells_table'/0 (), _k) of
	  <[{_rk, _old}]> when 'true' ->
	      do apply 'emo_tag_retain'/1 (_v)
		 do call 'ets':'insert'(apply 'emo_cells_table'/0 (), {_k, _v})
		    do apply 'emo_tag_release'/1 (_old)
		       _v
	  <[]> when 'true' -> call 'erlang':'error'({'emo_cell_gone', _k})
	end

'emo_box_new'/1 =
    fun (_v) ->
	let <_k> = apply 'emo_rc_new'/0 ()
	in do apply 'emo_tag_retain'/1 (_v)
	   do apply 'emo_cell_put'/2 (_k, _v)
	      _k

%% The receiver's half of the message protocol: the pack minted one
%%   claim per fresh key for the message, the unpacked values already
%%   took their own, and this walk gives the message's back — the
%%   array envelope's key released here, everything nested walked the
%%   way pack walked it. Scalars and raw buffers hold nothing.

'emo_msg_release_packed'/1 =
    fun (_p) ->
	case _p of
	  <{'emo_array_val', {'emo_array', _k}}> when 'true' ->
		 case apply 'emo_rc_dec'/1 (_k) of
		   <0> when 'true' -> apply 'emo_cell_drop_array'/1 (_k)
		   <_> when 'true' -> 'ok'
		 end
	  <{'emo_box_val', _inner}> when 'true' ->
	      apply 'emo_msg_release_packed'/1 (_inner)
	  <{'emo_list_val', _es}> when 'true' ->
	      apply 'emo_msg_release_list'/1 (_es)
	  <{'emo_builder_val', _es}> when 'true' ->
	      apply 'emo_msg_release_list'/1 (_es)
	  <{'emo_map_val', _os, _vs}> when 'true' ->
	      do apply 'emo_msg_release_list'/1 (_os)
		 apply 'emo_msg_release_list'/1 (_vs)
	  <_t> when call 'erlang':'is_tuple'(_t) ->
	      apply 'emo_msg_release_tuple'/2
		(_t, call 'erlang':'tuple_size'(_t))
	  <_> when 'true' -> 'ok'
	end

'emo_msg_release_list'/1 =
    fun (_xs) ->
	case _xs of
	  <[_h | _t]> when 'true' ->
	      do apply 'emo_msg_release_packed'/1 (_h)
		 apply 'emo_msg_release_list'/1 (_t)
	  <[]> when 'true' -> 'ok'
	end

'emo_msg_release_tuple'/2 =
    fun (_t, _i) ->
	case _i of
	  <0> when 'true' -> 'ok'
	  <_n> when 'true' ->
	      do apply 'emo_msg_release_packed'/1
		   (call 'erlang':'element'(_n, _t))
		 apply 'emo_msg_release_tuple'/2
		   (_t, call 'erlang':'-'(_n, 1))
	end

%% ---- The array ----
%%
%%   The array is the {'emo_array', Key} tag over per-element rows in
%%   the root-owned table: the row for element I is {{K, I}, V}, the
%%   length row is {{K, 'n'}, L} (indexes are non-negative, the atom
%%   cannot collide). `ets:lookup_element` copies the ONE element the
%%   read asks for — a whole-row lookup would copy the stored tuple,
%%   the O(n) per read that turned the 19-minute lists:nth walk into
%%   the same quadratic wall one level down. The store replaces one
%%   row — O(1) — and the alias rule falls out: every holder of the
%%   tag reads the same rows, the interp's spawn-argument alias. The
%%   send still copies: emo_msg_pack walks the elements into fresh
%%   rows under a new key, the receiver's unpack nothing to re-register
%%   (the rows are already shared), so a sent array is a fresh array.

'emo_array_lit'/1 =
    fun (_elems) ->
	let <_k> = apply 'emo_rc_new'/0 ()
	in do apply 'emo_array_lit_walk'/3
			 (_elems, _k, 0)
		   let <_len> = call 'erlang':'length'(_elems)
		   in do call 'ets':'insert'
			   (apply 'emo_cells_table'/0 (),
			    {{_k, 'n'}, _len})
		      {'emo_array', _k}

'emo_array_lit_walk'/3 =
    fun (_elems, _k, _i) ->
	case _elems of
	  <[_e | _rest]> when 'true' ->
	      do apply 'emo_tag_retain'/1 (_e)
		 do call 'ets':'insert'
		      (apply 'emo_cells_table'/0 (), {{_k, _i}, _e})
			apply 'emo_array_lit_walk'/3
			  (_rest, _k, call 'erlang':'+'(_i, 1))
	  <[]> when 'true' -> 'ok'
	end

'emo_array_len'/1 =
    fun (_a) ->
	case _a of
	  <{'emo_array', _k}> when 'true' ->
	      call 'ets':'lookup_element'
		(apply 'emo_cells_table'/0 (), {_k, 'n'}, 2)
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<108>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<103>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']]),#<104>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_array_elem'/2 =
    fun (_a, _i) ->
	case _a of
	  <{'emo_array', _k}> when 'true' ->
	      call 'ets':'lookup_element'
		(apply 'emo_cells_table'/0 (), {_k, _i}, 2)
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_no_array', _other})
	end

'emo_array_store'/3 =
    fun (_a, _i, _v) ->
	case _a of
	  <{'emo_array', _k}> when 'true' ->
	      %% the write barrier: the row takes the new value's claim
	      %%   before the old one drops
	      case call 'ets':'lookup'
		     (apply 'emo_cells_table'/0 (), {_k, _i}) of
		<[{_rk, _old}]> when 'true' ->
		    do apply 'emo_tag_retain'/1 (_v)
		       do call 'ets':'insert'
			    (apply 'emo_cells_table'/0 (), {{_k, _i}, _v})
			  do apply 'emo_tag_release'/1 (_old)
			     _a
		<[]> when 'true' ->
		    do apply 'emo_tag_retain'/1 (_v)
		       do call 'ets':'insert'
			    (apply 'emo_cells_table'/0 (), {{_k, _i}, _v})
			   _a
	      end
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_no_array', _other})
	end

'emo_array_append'/2 =
    fun (_a, _x) ->
	case _a of
	  <{'emo_array', _k}> when 'true' ->
	      %% value semantics: the rows walk to a fresh key, the
	      %%   original untouched — the checker types append as a new
	      %%   Array, and the toml encoder's path prefixes are the
	      %%   first program to lean on it
	      let <_len> =
		      call 'ets':'lookup_element'
			(apply 'emo_cells_table'/0 (), {_k, 'n'}, 2)
	      in let <_k2> = apply 'emo_rc_new'/0 ()
		 in do apply 'emo_array_copy_walk'/4
			  (_k, _k2, 0, _len)
		 do apply 'emo_tag_retain'/1 (_x)
		 do call 'ets':'insert'
			  (apply 'emo_cells_table'/0 (), {{_k2, _len}, _x})
		 do call 'ets':'insert'
			  (apply 'emo_cells_table'/0 (),
			   {{_k2, 'n'}, call 'erlang':'+'(_len, 1)})
		 {'emo_array', _k2}
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<97>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<100>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_array_append_own'/2 =
    fun (_a, _x) ->
	case _a of
	  <{'emo_array', _k}> when 'true' ->
	      %% the self-assignment form: when the array's rc row reads
	      %%   1 the receiver's binding is being replaced and no other
	      %%   holder can see the old values, so the rows append in
	      %%   place (the answer takes one fresh claim for the pool);
	      %%   an aliased or self-appended receiver copies as usual
	      case call 'erlang':'=:='(_x, _a) of
		<'true'> when 'true' ->
		    apply 'emo_array_append'/2 (_a, _x)
		<'false'> when 'true' ->
		    let <_tab> = apply 'emo_cells_table'/0 ()
		    in case call 'ets':'lookup'(_tab, {_k, 'rc'}) of
			 <[{_rk, _rc}]> when call 'erlang':'=:='(_rc, 1) ->
			     let <_len> =
				 call 'ets':'lookup_element'(_tab, {_k, 'n'}, 2)
			     in do apply 'emo_tag_retain'/1 (_x)
				do call 'ets':'insert'
				     (_tab, {{_k, _len}, _x})
				do call 'ets':'insert'
				     (_tab, {{_k, 'n'}, call 'erlang':'+'(_len, 1)})
				do apply 'emo_rc_bump'/2 (_k, 1)
				   {'emo_array', _k}
			 <_> when 'true' ->
			     apply 'emo_array_append'/2 (_a, _x)
		       end
	      end
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<97>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<112>(8,1,'integer',['unsigned'|['big']]),#<101>(8,1,'integer',['unsigned'|['big']]),#<110>(8,1,'integer',['unsigned'|['big']]),#<100>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_array_copy_walk'/4 =
    fun (_k, _k2, _i, _len) ->
	case call 'erlang':'>='(_i, _len) of
	  <'true'> when 'true' -> 'ok'
	  <'false'> when 'true' ->
	      let <_e> = call 'ets':'lookup_element'
			   (apply 'emo_cells_table'/0 (), {_k, _i}, 2)
		 in do apply 'emo_tag_retain'/1 (_e)
		    do call 'ets':'insert'
			 (apply 'emo_cells_table'/0 (), {{_k2, _i}, _e})
			   apply 'emo_array_copy_walk'/4
			     (_k, _k2, call 'erlang':'+'(_i, 1), _len)
	end

%% the sort's comparator, the ≤ shape the stable merge asks for: the
%%   elements answer Erlang's own order — integers (Int64, Byte, Char
%%   codes) numerically, binaries byte-wise, atoms alphabetically
%%   (false before true) — and a Float64 NaN sorts after every number,
%%   two NaNs equal, the total order every target agrees on (a NaN
%%   fails its own =/=, so the guard reads it)
'emo_sort_le'/2 =
    fun (_x, _y) ->
	case _x of
	  <_x> when call 'erlang':'is_float'(_x) ->
	      case call 'erlang':'=/='(_x, _x) of
		<'true'> when 'true' ->
		    case call 'erlang':'=/='(_y, _y) of
		      <'true'> when 'true' -> 'true'
		      <_other> when 'true' -> 'false'
		    end
		<_other> when 'true' ->
		    call 'erlang':'not'(call 'erlang':'<'(_y, _x))
	      end
	  <_other> when 'true' ->
	      call 'erlang':'not'(call 'erlang':'<'(_y, _x))
	end

'emo_array_sort'/1 =
    fun (_a) ->
	case _a of
	  <{'emo_array', _k}> when 'true' ->
	      %% value semantics: the sorted elements rebuild through the
	      %%   literal's walk, the original rows untouched
	      apply 'emo_array_lit'/1
		(call 'lists':'sort'
		   (fun (_u, _v) -> apply 'emo_sort_le'/2 (_u, _v),
		     apply 'emo_array_elems'/1 (_a)))
	  <_other> when 'true' ->
	      apply 'emo_no_method'/2 (_other, #{#<115>(8,1,'integer',['unsigned'|['big']]),#<111>(8,1,'integer',['unsigned'|['big']]),#<114>(8,1,'integer',['unsigned'|['big']]),#<116>(8,1,'integer',['unsigned'|['big']])}#)
	end

'emo_array_elems'/1 =
    fun (_a) ->
	case _a of
	  <{'emo_array', _k}> when 'true' ->
	      apply 'emo_array_elems_walk'/3
		(_k, call 'ets':'lookup_element'
		       (apply 'emo_cells_table'/0 (), {_k, 'n'}, 2),
		 0)
	  <_other> when 'true' ->
	      call 'erlang':'error'({'emo_no_array', _other})
	end

'emo_array_elems_walk'/3 =
    fun (_k, _len, _i) ->
	case call 'erlang':'>='(_i, _len) of
	  <'true'> when 'true' -> []
	  <'false'> when 'true' ->
	      [call 'ets':'lookup_element'
		 (apply 'emo_cells_table'/0 (), {_k, _i}, 2)
	       | apply 'emo_array_elems_walk'/3
		   (_k, _len, call 'erlang':'+'(_i, 1))]
	end

'emo_array_to_str'/1 =
    fun (_a) ->
	call 'erlang':'iolist_to_binary'
	    (apply 'emo_array_join'/2
	       (apply 'emo_array_elems'/1 (_a), 1))

%% ---- The process-boundary pack ----
%%
%%   A Bytes is {'emo_bytes', Key} over a process-dictionary binary —
%%   the tag crosses a send or a spawn's fun environment, the entry
%%   does not, and the child reading the sent buffer died badarg. The
%%   crossing rides a packed form instead: the sender's pack resolves
%%   every Bytes in the message (or the spawn's arguments) to the raw
%%   buffer under {'emo_bytes_val', Bin} — binaries are shared, the
%%   copy is a reference — and the receiver's unpack re-registers the
%%   buffer under its own fresh keys. Both walks recurse through
%%   tuples and instances (plain element rebuilds when nothing packed
%%   hides inside), and the List, Map, and Builder re-row their contents
%%   under a fresh key — the cells table is the root's shared one, so the
%%   child reads a whole container of its own.

'emo_msg_pack'/1 =
    fun (_m) ->
	case _m of
	  <{'emo_bytes', _k}> when 'true' ->
	      {'emo_bytes_val', apply 'emo_bytes_to_bin_k'/1 (_k)}
	  <{'emo_array', _k}> when 'true' ->
	      {'emo_array_val',
	       apply 'emo_msg_pack_array'/4
		 (_k,
		  call 'ets':'lookup_element'
		    (apply 'emo_cells_table'/0 (), {_k, 'n'}, 2),
		  0,
		  apply 'emo_rc_new'/0 ())}
	  <{'emo_list', _k}> when 'true' ->
	      {'emo_list_val',
	       apply 'emo_msg_pack_list'/1 (apply 'emo_list_elems'/1 (_m))}
	  <{'emo_builder', _k}> when 'true' ->
	      {'emo_builder_val',
	       apply 'emo_msg_pack_list'/1 (apply 'emo_builder_elems'/1 (_m))}
	  <{'emo_map', _k}> when 'true' ->
	      {'emo_map_val',
	       apply 'emo_msg_pack_list'/1
		 (apply 'emo_map_order'/3
		    (_k, 0, apply 'emo_map_count'/1 (_k))),
	       apply 'emo_msg_pack_list'/1
		 (apply 'emo_map_values_walk'/3
		    (_k, 0, apply 'emo_map_count'/1 (_k)))}
	  <_r> when call 'erlang':'is_reference'(_r) ->
	      {'emo_box_val', apply 'emo_msg_pack'/1 (apply 'emo_cell_get'/1 (_r))}
	  <_t> when call 'erlang':'is_tuple'(_t) ->
	      apply 'emo_msg_pack_tuple'/2 (_t, call 'erlang':'tuple_size'(_t))
	  <_other> when 'true' -> _other
	end

%% A list's elements each walk the pack/unpack pair into a fresh series
%%   — a Bytes inside re-registers on the shared table, a nested
%%   container re-rows, and the sender's later pushes stay invisible.
'emo_msg_pack_list'/1 =
    fun (_xs) ->
	case _xs of
	  <[_h | _t]> when 'true' ->
	      [apply 'emo_msg_pack'/1 (_h)
	       | apply 'emo_msg_pack_list'/1 (_t)]
	  <[]> when 'true' -> []
	end

%% The receiver's unpack of a list's two halves, element by element.
'emo_msg_unpack_list'/1 =
    fun (_xs) ->
	case _xs of
	  <[_h | _t]> when 'true' ->
	      [apply 'emo_msg_unpack'/1 (_h) | apply 'emo_msg_unpack_list'/1 (_t)]
	  <[]> when 'true' -> []
	end

%% A map's order and values re-row the receiver's own map, the key
%%   normalization reapplied.
'emo_msg_unpack_map'/3 =
    fun (_order, _vals, _k) ->
	case _order of
	  <[_key | _rest]> when 'true' ->
	      case _vals of
		<[_v | _vt]> when 'true' ->
		    do apply 'emo_map_set'/3
			 ({'emo_map', _k},
			  apply 'emo_msg_unpack'/1 (_key),
			  apply 'emo_msg_unpack'/1 (_v))
		       apply 'emo_msg_unpack_map'/3 (_rest, _vt, _k)
	      end
	  <[]> when 'true' -> 'ok'
	end

%% The send's array copy: the elements walk into fresh rows under the
%%   new key, each element packed and unpacked in one step — the cells
%%   table is the root's shared one, so the re-registration a Bytes
%%   needs happens here and the row holds a value the receiver reads
%%   as-is (a nested array re-rows the same way), the length row last.
%%   The receiver's tag is the new key's own — the rows are already
%%   shared, and already whole.
'emo_msg_pack_array'/4 =
    fun (_k, _len, _i, _k2) ->
	case call 'erlang':'>='(_i, _len) of
	  <'true'> when 'true' ->
	      do call 'ets':'insert'
		   (apply 'emo_cells_table'/0 (), {{_k2, 'n'}, _len})
		 {'emo_array', _k2}
	  <'false'> when 'true' ->
	      do call 'ets':'insert'
		   (apply 'emo_cells_table'/0 (),
		    {{_k2, _i},
		     apply 'emo_msg_unpack'/1
		       (apply 'emo_msg_pack'/1
			  (call 'ets':'lookup_element'
			     (apply 'emo_cells_table'/0 (), {_k, _i}, 2)))})
		 apply 'emo_msg_pack_array'/4
		   (_k, _len, call 'erlang':'+'(_i, 1), _k2)
	end

'emo_msg_pack_tuple'/2 =
    fun (_t, _i) ->
	case _i of
	  <0> when 'true' -> _t
	  <_n> when 'true' ->
	      apply 'emo_msg_pack_tuple'/2
		(call 'erlang':'setelement'
		   (_i, _t, apply 'emo_msg_pack'/1 (call 'erlang':'element'(_i, _t))),
		 call 'erlang':'-'(_i, 1))
	end

'emo_msg_unpack'/1 =
    fun (_v) ->
	case _v of
	  <{'emo_bytes_val', _bin}> when 'true' ->
	      let <_k> = apply 'emo_rc_new'/0 ()
	      in do apply 'emo_bytes_install'/2 (_k, _bin)
		 {'emo_bytes', _k}
	  <{'emo_array_val', _t}> when 'true' ->
	      %% the pack's array answer is a tag over rows the shared
	      %%   table already holds — the tag rides as-is; the pack's
	      %%   own claim on the key is the message's, released by
	      %%   emo_msg_release_packed after this value's holder
	      %%   claims its own
	      let <_k> = call 'erlang':'element'(2, _t)
	      in {'emo_array', _k}
	  <{'emo_array', _k}> when 'true' ->
	      _v
	  <{'emo_box_val', _v}> when 'true' ->
	      apply 'emo_box_new'/1 (apply 'emo_msg_unpack'/1 (_v))
	  <{'emo_list_val', _es}> when 'true' ->
	      let <_k> = apply 'emo_rc_new'/0 ()
	      in let <_vs> = apply 'emo_msg_unpack_list'/1 (_es)
		 in let <_n> = call 'erlang':'length'(_vs)
		    in do apply 'emo_list_fill'/3 (_vs, _k, 0)
		       do call 'ets':'insert'
			    (apply 'emo_cells_table'/0 (), {{_k, 'f'}, 0})
			  do call 'ets':'insert'
			       (apply 'emo_cells_table'/0 (), {{_k, 'b'}, _n})
			     do call 'ets':'insert'
				  (apply 'emo_cells_table'/0 (), {{_k, 'n'}, _n})
				{'emo_list', _k}
	  <{'emo_builder_val', _es}> when 'true' ->
	      let <_k> = apply 'emo_rc_new'/0 ()
	      in let <_vs> = apply 'emo_msg_unpack_list'/1 (_es)
		 in let <_n> = call 'erlang':'length'(_vs)
		    in do apply 'emo_list_fill'/3 (_vs, _k, 0)
		       do call 'ets':'insert'
			    (apply 'emo_cells_table'/0 (), {{_k, 'n'}, _n})
			  {'emo_builder', _k}
	  <{'emo_map_val', _order, _vals}> when 'true' ->
	      let <_k> = apply 'emo_rc_new'/0 ()
	      in do call 'ets':'insert'
		      (apply 'emo_cells_table'/0 (), {{_k, 'n'}, 0})
		 do apply 'emo_msg_unpack_map'/3 (_order, _vals, _k)
		    {'emo_map', _k}
	  <_t> when call 'erlang':'is_tuple'(_t) ->
	      apply 'emo_msg_unpack_tuple'/2 (_t, call 'erlang':'tuple_size'(_t))
	  <_other> when 'true' -> _other
	end

'emo_msg_unpack_tuple'/2 =
    fun (_t, _i) ->
	case _i of
	  <0> when 'true' -> _t
	  <_n> when 'true' ->
	      apply 'emo_msg_unpack_tuple'/2
		(call 'erlang':'setelement'
		   (_i, _t, apply 'emo_msg_unpack'/1 (call 'erlang':'element'(_i, _t))),
		 call 'erlang':'-'(_i, 1))
	end

'emo_spawn_reg'/1 =
    fun (_pid) ->
	do call 'ets':'insert'('emo_procs', {_pid}) _pid

'emo_unreg'/1 =
    fun (_pid) ->
	do call 'ets':'delete'('emo_procs', _pid)
	   apply 'emo_blocked_unmark'/1 (_pid)

%% The root's own exit: its row leaves the registry first, so the
%%   kill sweep spares the process running it.
'emo_root_exit'/0 =
    fun () ->
	do apply 'emo_unreg'/1 (call 'erlang':'self'())
	   apply 'emo_kill_spawned'/0 ()

%% ---- The deadlock gate (the scheduler's E3012) ----
%%
%%   A receive whose scan matches nothing parks 1 ms and marks the
%%   process in the emo_blocked set (emo_blocked_mark answers the
%%   all-blocked flag: the set's size against emo_procs's — every
%%   live process parked with nothing left to wake any of them). The
%%   poll returns the flag to the statement site, which raises
%%   through the runtime-error door in plain statement context —
%%   `runtime error: all N waiting processes are blocked; no message
%%   will ever arrive`, exit 70, the scheduler's E3012. A send clears
%%   the receiver's mark at delivery (a send makes the receiver
%%   runnable, the interpreter's own rule), so a message already in
%%   flight never lets the sizes meet. The spawn registers the child
%%   in the parent, before the parent can park.

'emo_spawn_and_reg'/1 =
    fun (_entry_fun) ->
	let <_pid> = call 'erlang':'spawn'(_entry_fun)
	in do call 'ets':'insert'('emo_procs', {_pid}) _pid

'emo_blocked_table'/0 =
    fun () ->
	case call 'ets':'whereis'('emo_blocked') of
	  <'undefined'> when 'true' ->
	      call 'ets':'new'('emo_blocked', ['named_table', 'public', 'set'])
	  <_t> when 'true' -> _t
	end

'emo_blocked_mark'/0 =
    fun () ->
	let <_t> = apply 'emo_blocked_table'/0 ()
	in do call 'ets':'insert'(_t, {call 'erlang':'self'()})
	   call 'erlang':'=:='
	     (call 'ets':'info'('emo_procs', 'size'),
	      call 'ets':'info'('emo_blocked', 'size'))

'emo_blocked_unmark'/1 =
    fun (_pid) ->
	do call 'ets':'delete'
	       (apply 'emo_blocked_table'/0 (), _pid)
	   _pid

%% ---- The pid ----
%%
%%   A Pid is {'emo_pid', N, Pid}: the emo number rides beside the
%%   BEAM's own pid. The interpreter, c, typescript, and the metal
%%   number processes in spawn order from the root's 1 and print
%%   `<pid N>`, and the BEAM's own numbering (<0.87.0>) is the VM's — so
%%   the spawner takes the number, the same step that numbers a spawn
%%   everywhere else. The child keeps its
%%   number in its process dictionary for its own `self_pid()` (the
%%   root puts 1 before the entry runs), and the send reaches the BEAM
%%   pid inside the tag — the spawn table and the exit hook take it
%%   from `self()`, as before. The atomic holder takes no number: it
%%   runs no Emo code, and a number spent there would shift every later
%%   spawn off the other targets' count.

%% The next number: one row of the shared cells table under an atom key
%%   no cell uses (the cells are refs and {ref, index} pairs). The
%%   default is 1, the root's own, so the first spawn answers 2.
'emo_pid_next'/0 =
    fun () ->
	call 'ets':'update_counter'
	  (apply 'emo_cells_table'/0 (), 'emo_next', 1, {'emo_next', 1})

%% A process's own number, where its `self_pid()` reads it.
'emo_pid_reg'/1 =
    fun (_n) ->
	do call 'erlang':'put'('emo_pid_n', _n) _n

%% The tag, through a call: a `do` used as a statement ends in this
%%   value, and a tuple literal built there draws erlc's "constructed,
%%   but never used" — a call returns the same term quietly.
'emo_pid_make'/2 =
    fun (_n, _p) ->
	{'emo_pid', _n, _p}

%% A process that never registered has no number to answer: named, not
%%   rendered as `<pid undefined>`.
'emo_pid_self'/0 =
    fun () ->
	case call 'erlang':'get'('emo_pid_n') of
	  <'undefined'> when 'true' ->
	      call 'erlang':'error'('emo_pid_unregistered')
	  <_n> when 'true' ->
	      apply 'emo_pid_make'/2 (_n, call 'erlang':'self'())
	end

%% The send reaches the BEAM pid inside the tag; anything else meets the
%%   send operator as it always did — the same badarg on a non-pid.
'emo_send'/2 =
    fun (_to, _m) ->
	case _to of
	  <{'emo_pid', _n, _p}> when 'true' ->
	      do call 'erlang':'!'(_p, _m)
		 do call 'ets':'delete'
		      (apply 'emo_blocked_table'/0 (), _p) _m
	  <_other> when 'true' ->
	      call 'erlang':'!'(_other, _m)
	end

'emo_kill_spawned'/0 =
    fun () ->
	case call 'ets':'whereis'('emo_procs') of
	  <'undefined'> when 'true' -> 'ok'
	  <_t> when 'true' ->
	      call 'lists':'foreach'
		  (fun (_o) -> call 'erlang':'exit'(call 'erlang':'element'(1, _o), 'kill'),
		   call 'ets':'tab2list'('emo_procs'))
	end

|}

(* ---- Module assembly ----

   One BEAM module per program (the wasm target's single-artifact
   design): every def lands in the module named by [module_name] under
   its mangled name, and 'main'/0 runs the entry statements.

   The name is a required argument rather than a constant because erlc
   requires the module atom to equal the .core file's stem
   (plan/step-18-beam.md), and the file is the caller's `-o` to choose. *)

(* Whether [name] can be a module atom. Quoted atoms would admit any
   string, but the stem has to be a file name too, and erlc loads a
   module by matching the two — so a name outside this set is refused
   where it can still be explained, not assembled into a .core that
   cannot be loaded. *)
let valid_module_name (name : string) : bool =
  let start c = c >= 'a' && c <= 'z' in
  let rest c =
    start c
    || (c >= 'A' && c <= 'Z')
    || (c >= '0' && c <= '9')
    || c = '_' || c = '@'
  in
  String.length name > 0 && start name.[0] && String.for_all rest name

let emit ~(module_name : string) (program : Emo_ir.program) : string =
  if not (valid_module_name module_name) then
    invalid_arg
      (Printf.sprintf
         "beam: `%s` is not a BEAM module name — a lower-case letter followed \
          by letters, digits, `_` or `@`"
         module_name);
  let buf = Buffer.create (16 * 1024) in
  let env =
    {
      buf;
      module_name;
      loops_buf = Buffer.create 1024;
      fresh = 0;
      local_map = [];
      loops = [];
      funcs = [];
      fname = "";
      classes = [];
      class_field = [];
      iface_classes = [];
      current_class = None;
      fforeigns =
        List.filter_map
          (fun (f : Emo_ir.func) ->
            if f.Emo_ir.fforeign <> None then Some f.Emo_ir.fname else None)
          program.Emo_ir.pfuncs;
      cells = [];
      captured = [];
      owned = [];
      unwind = None;
      renames = [];
      recv_gates = [];
      drain_txt = "do apply 'emo_drain'/0 () ";
      pool_free = false;
      borrow = false;
    }
  in
  let class_fields_assoc =
    List.map
      (fun (c : Emo_ir.class_) ->
        (c.Emo_ir.cname, List.mapi (fun i n -> (n, i)) (class_fields c)))
      program.Emo_ir.pclasses
  in
  env.class_field <- class_fields_assoc;
  (* interface -> the classes that structurally satisfy it *)
  let sanitize = Emo_ir.sanitize_ident in
  env.iface_classes <-
    List.map
      (fun (iname, meths) ->
        ( iname,
          List.filter_map
            (fun (c : Emo_ir.class_) ->
              let conforms =
                List.for_all
                  (fun (mname, arity) ->
                    List.exists
                      (fun (m : Emo_ir.func) ->
                        String.equal (member_name c m) (sanitize mname)
                        && List.length m.Emo_ir.fparams - 1 = arity)
                      c.Emo_ir.cmethods)
                  meths
              in
              if conforms then Some c.Emo_ir.cname else None)
            program.Emo_ir.pclasses ))
      program.Emo_ir.pinterfaces;
  env.classes <- program.Emo_ir.pclasses;
  env.funcs <-
    List.map
      (fun (f : Emo_ir.func) -> (f.Emo_ir.fname, List.length f.Emo_ir.fparams))
      program.Emo_ir.pfuncs
    @ List.concat_map
        (fun (c : Emo_ir.class_) ->
          List.map
            (fun (m : Emo_ir.func) ->
              (m.Emo_ir.fname, List.length m.Emo_ir.fparams))
            c.Emo_ir.cmethods
          @ [
              ( c.Emo_ir.cname ^ "__new",
                match c.Emo_ir.cinit with
                | Some init -> List.length init.Emo_ir.fparams - 1
                | None -> 0 );
            ])
        program.Emo_ir.pclasses;
  put env (Printf.sprintf "module '%s' ['main'/0]\n" module_name);
  put env "    attributes []\n";
  put env rt_source;
  put env (inst_str_source program);
  put env op_refusal_source;
  (* a def emitter shared by program functions and class methods. The
     parameters claim at entry (the frame's own claims, released at the
     wrapper's exits — the callers pass borrows), the body's bindings
     claim through emit_let_head, and everything lands in env.owned for
     the exit protocol. *)
  let emit_def ~(cc : string option) ~(void_body : bool)
      ~(params : (string * string * Emo_check.t) list) ~(fname : string)
      ~(body : Emo_ir.stmt list) : unit =
    let name = Emo_ir.sanitize_ident fname in
    put env (Printf.sprintf "'%s'/%d =\n" name (List.length params));
    put env "    fun (";
    put env (String.concat ", " (List.map (fun (_, c, _) -> c) params));
    put env ") ->\n";
    enter_pool_scope env body;
    put env "\n";
    env.owned <- [];
    env.unwind <- None;
    let claimed =
      List.map
        (fun (pname, core, ty) ->
          if counted_type ty then (
            let r = fresh_var env pname in
            put env
              (Printf.sprintf "let <%s> = apply 'emo_tag_retain'/1 (%s) in\n" r
                 core);
            env.owned <- r :: env.owned;
            (pname, r))
          else (pname, core))
        params
    in
    env.local_map <- claimed;
    env.captured <- captured_names body;
    env.fname <- fname;
    env.current_class <- cc;
    let before = Buffer.length buf in
    stmts env body ~exit:(fun inner -> frame_exit ~void:void_body env inner);
    let body_text = Buffer.sub buf before (Buffer.length buf - before) in
    Buffer.truncate buf before;
    let inner = body_wrapper ~pool:(not env.pool_free) body_text in
    (* A const thunk memoizes in persistent_term: the initializer runs
       once per node, and every later read returns the same value — the
       identity an allocating initializer hands out survives, as in the
       interpreter. 'undefined' is the sentinel: no Emo value is ever
       the bare undefined atom (bools are 'true'/'false', instances are
       tagged tuples). The key carries the module name, so two programs
       on one node keep separate slots. The slot owns its claim for the
       program's life; every reader — the cached arm included — takes
       one of its own. *)
    let memo name text =
      let key = Printf.sprintf "{%s, %s}" (atom module_name) (atom name) in
      Printf.sprintf
        "case call 'persistent_term':'get'(%s, 'undefined') of\n\
        \  <'undefined'> when 'true' ->\n\
        \      let <_emo_const_v> = %s\n\
        \      in do apply 'emo_answer_retain'/1 (_emo_const_v)\n\
        \         case call 'persistent_term':'put'(%s, _emo_const_v) of\n\
        \           <_emo_ignored> when 'true' -> _emo_const_v\n\
        \         end\n\
        \  <_emo_cached> when 'true' ->\n\
        \      apply 'emo_answer_retain'/1 (_emo_cached)\n\
         end"
        key text key
    in
    let inner =
      if params = [] && List.mem fname program.Emo_ir.pconsts then
        memo name inner
      else inner
    in
    put env inner;
    put env "\n\n";
    env.local_map <- [];
    env.owned <- [];
    env.unwind <- None;
    env.pool_free <- false;
    env.drain_txt <- "do apply 'emo_drain'/0 () ";
    env.current_class <- None
  in
  List.iter
    (fun (c : Emo_ir.class_) ->
      let fields = class_fields c in
      let init_params =
        match c.Emo_ir.cinit with
        | Some init -> (
            match init.Emo_ir.fparams with _ :: rest -> rest | [] -> [])
        | None -> []
      in
      let factory_params =
        List.mapi
          (fun i (pname, ty) -> (pname, Printf.sprintf "_p%d" i, ty))
          init_params
      in
      let undefineds =
        match fields with
        | [] -> ""
        | _ ->
            ", " ^ String.concat ", " (List.map (fun _ -> "'undefined'") fields)
      in
      (* the factory: fresh instance tuple, init's body with self
         bound, then the instance *)
      let name = Emo_ir.sanitize_ident (c.Emo_ir.cname ^ "__new") in
      put env (Printf.sprintf "'%s'/%d =\n" name (List.length factory_params));
      put env "    fun (";
      put env
        (String.concat ", " (List.map (fun (_, c, _) -> c) factory_params));
      put env ") ->\n";
      enter_pool_scope env
        (match c.Emo_ir.cinit with
        | Some init -> init.Emo_ir.fbody
        | None -> []);
      put env "\n";
      env.owned <- [];
      env.unwind <- None;
      let claimed =
        List.map
          (fun (pname, core, ty) ->
            if counted_type ty then (
              let r = fresh_var env pname in
              put env
                (Printf.sprintf "let <%s> = apply 'emo_tag_retain'/1 (%s) in\n"
                   r core);
              env.owned <- r :: env.owned;
              (pname, r))
            else (pname, core))
          factory_params
      in
      env.local_map <- claimed;
      env.captured <-
        (match c.Emo_ir.cinit with
        | Some init -> captured_names init.Emo_ir.fbody
        | None -> []);
      env.fname <- c.Emo_ir.cname ^ "__new";
      env.current_class <- Some c.Emo_ir.cname;
      (* An init body that is nothing but `self.field = value` assignments
         whose values do not read `self` builds the instance tuple once:
         the chained `setelement` shape erlc's own record optimization
         turns into update_record copies whose alias-sharing graph makes
         OTP 29's beam_ssa_alias pass run combinatorially long. *)
      let simple_fields =
        match c.Emo_ir.cinit with
        | Some init ->
            let body = init.Emo_ir.fbody in
            let ok =
              body <> []
              && List.for_all
                   (fun (st : Emo_ir.stmt) ->
                     match st with
                     | Emo_ir.Set_field { self_; name = _; value } ->
                         (match self_.Emo_ir.desc with
                           | Emo_ir.Var "self" -> true
                           | _ -> false)
                         && not (List.mem "self" (free_expr env value []))
                     | _ -> false)
                   body
            in
            let names =
              List.filter_map
                (fun (st : Emo_ir.stmt) ->
                  match st with
                  | Emo_ir.Set_field { name; _ } -> Some name
                  | _ -> None)
                body
            in
            if
              ok
              && List.length names
                 = List.length (List.sort_uniq String.compare names)
            then
              Some
                (List.filter_map
                   (fun (st : Emo_ir.stmt) ->
                     match st with
                     | Emo_ir.Set_field { value; _ } -> Some value
                     | _ -> None)
                   body)
            else None
        | None -> None
      in
      let self_v =
        match (c.Emo_ir.cinit, simple_fields) with
        | Some _, Some _ -> None
        | _ ->
            let v = fresh_var env "self" in
            put env ("let <" ^ v ^ "> =\n");
            put env
              (Printf.sprintf "    {'emo_inst', %s%s}\nin "
                 (atom c.Emo_ir.cname) undefineds);
            env.local_map <- ("self", v) :: env.local_map;
            Some v
      in
      let before = Buffer.length buf in
      (match (c.Emo_ir.cinit, simple_fields) with
      | Some init, Some values ->
          let items =
            List.map
              (fun (sp : Emo_ir.param_check) ->
                (Emo_ir.{ ety = Emo_check.Unknown; desc = Var sp.pc_name }, sp))
              init.Emo_ir.fchecks
          in
          if items <> [] then (
            put env "do ";
            emit_check_param_list env items;
            put env ("\n" ^ env.drain_txt));
          let field_vars =
            List.map
              (fun (value : Emo_ir.expr) ->
                let code =
                  retain_wrap_code value.Emo_ir.ety (expr_block env value)
                in
                let v = fresh_var env "__field" in
                put env ("let <" ^ v ^ "> =\n" ^ code ^ "\nin " ^ env.drain_txt);
                v)
              values
          in
          let inst = fresh_var env "self" in
          let parts =
            "'emo_inst', " ^ atom c.Emo_ir.cname
            ^
            if field_vars = [] then "" else ", " ^ String.concat ", " field_vars
          in
          put env ("let <" ^ inst ^ "> =\n    {" ^ parts ^ "}\nin ");
          env.local_map <- ("self", inst) :: env.local_map;
          frame_exit env (fun () -> put env inst)
      | Some init, None ->
          (* init's value is the instance, not whatever its last
             statement produced: a trailing method call must not become
             the constructor's result. *)
          stmts env
            ~exit:(fun inner -> frame_exit env inner)
            (Emo_ir.check_params_stmt init.Emo_ir.fchecks init.Emo_ir.fbody
            @ [
                Emo_ir.Effect
                  {
                    ety = Emo_check.ClassType (c.Emo_ir.cname, []);
                    desc = Emo_ir.Var "self";
                  };
              ])
      | None, _ -> (
          match self_v with Some v -> put env v | None -> assert false));
      let body_text = Buffer.sub buf before (Buffer.length buf - before) in
      Buffer.truncate buf before;
      put env (body_wrapper ~pool:(not env.pool_free) body_text);
      put env "\n\n";
      env.local_map <- [];
      env.owned <- [];
      env.unwind <- None;
      env.pool_free <- false;
      env.drain_txt <- "do apply 'emo_drain'/0 () ";
      env.current_class <- None;
      List.iter
        (fun (m : Emo_ir.func) ->
          emit_def ~cc:(Some c.Emo_ir.cname)
            ~void_body:(m.Emo_ir.fresult = Emo_check.Void)
            ~params:
              (List.mapi
                 (fun i (pname, ty) -> (pname, Printf.sprintf "_p%d" i, ty))
                 m.Emo_ir.fparams)
            ~fname:m.Emo_ir.fname
            ~body:(Emo_ir.check_params_stmt m.Emo_ir.fchecks m.Emo_ir.fbody))
        c.Emo_ir.cmethods)
    program.Emo_ir.pclasses;
  List.iter
    (fun (f : Emo_ir.func) ->
      if f.Emo_ir.fforeign = None then
        emit_def ~cc:None
          ~void_body:(f.Emo_ir.fresult = Emo_check.Void)
          ~params:
            (List.mapi
               (fun i (pname, ty) -> (pname, Printf.sprintf "_p%d" i, ty))
               f.Emo_ir.fparams)
          ~fname:f.Emo_ir.fname
          ~body:(Emo_ir.check_params_stmt f.Emo_ir.fchecks f.Emo_ir.fbody))
    program.Emo_ir.pfuncs;
  env.fname <- "main";
  env.local_map <- [];
  env.owned <- [];
  env.unwind <- None;
  env.captured <- captured_names program.Emo_ir.pinit;
  let before = Buffer.length buf in
  (* The module-level `var`s initialize in declaration order before the
     entry's own top level, mirroring the interpreter: each initializer
     evaluates once, and the slot keeps the value it lands — its own
     claim, for the program's life. *)
  List.iter
    (fun (g, init) ->
      put env "do ";
      emit_global_put env g (fun () -> expr env init);
      put env "\n")
    program.Emo_ir.pglobals;
  stmts env program.Emo_ir.pinit ~exit:(fun inner ->
      frame_exit ~void:true env inner);
  let body = Buffer.sub buf before (Buffer.length buf - before) in
  Buffer.truncate buf before;
  (* the loop functions discovered in any body join the definitions
     ahead of main *)
  Buffer.add_buffer buf env.loops_buf;
  put env "'main'/0 =\n";
  put env "    fun () ->\n";
  put env "        do apply 'emo_root_table'/0 ()\n";
  put env "        do apply 'emo_cells_table'/0 ()\n";
  put env "        do apply 'emo_blocked_table'/0 ()\n";
  put env "        do apply 'emo_pid_reg'/1 (1)\n";
  put env "        do apply 'emo_spawn_reg'/1 (call 'erlang':'self'())\n";
  put env "        do apply 'emo_pool_enter'/0 ()\n";
  put env
    (body_wrapper ~on_exit:"apply 'emo_root_exit'/0 ()"
       ~on_error:
         "\n\
          \t  <{'emo_raise', _er}> when 'true' ->\n\
          \t      apply 'emo_uncaught_fail'/1 (_er)\n\
          \t  <{'emo_raise', _er, _data}> when 'true' ->\n\
          \t      apply 'emo_uncaught_fail'/2 (_er, _data)\n\
          \t  <{'emo_runtime_error', _msg}> when 'true' ->\n\
          \t      apply 'emo_runtime_fail'/1 (_msg)\n\
          \t  <_T5> when 'true' ->\n\
          \t      apply 'emo_runtime_fail'/1\n\
          \t\t(apply 'emo_refusal_text'/1 (_T5))"
       body);
  put env "\nend\n";
  Buffer.contents buf
