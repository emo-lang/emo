(* The TypeScript backend: lowers the IR to a single self-contained
   TypeScript file — the runtime prelude followed by the program's
   classes, functions, and entry. Values keep the interpreter's tagged
   dynamic shape (primitives for Int64/Bool/String, small wrappers for
   Float64/Char/compounds), every function is async, and every call is
   awaited: the Emo surface stays direct-style while the event loop
   lives in the emitted code and the runtime. *)

module Ast = Emo_ast

type env = {
  buf : Buffer.t;
  mutable refs : string list; (* mutable local bindings, innermost first *)
  mutable fresh : int; (* unique scrutinee names *)
  mutable in_receive : bool; (* lowering a receive's branch bodies *)
  mutable boundary : int;
      (* how many receive callbacks sit between the code being emitted
         and the enclosing function: a loop opened at a smaller number
         is reached across a function boundary, so its break/continue
         throws EBreak/EContinue and the loop catches them *)
  mutable loops : (int * int * bool ref) list;
      (* enclosing loops, innermost first: id, boundary at opening, and
         whether a branch jump crosses a receive callback into it *)
  mutable loop_next : int;
  mutable root_receive : bool;
      (* lowering the root body's final statement when it is a
         receive: each taken branch marks the program ended before the
         microtasks its own send queued run (BUG-06) *)
  mutable fname : string; (* the function being emitted, for trampolining *)
  mutable fparams : string list; (* its parameters, in order *)
  fforeigns : string list;
      (* `foreign def` names: the binding is skipped, a call refuses *)
}

let put env fmt = Printf.ksprintf (Buffer.add_string env.buf) fmt

let fresh env =
  env.fresh <- env.fresh + 1;
  Printf.sprintf "__s%d" env.fresh

(* A function body catches EReturn thrown by a receive branch inside it
   and answers the returned value; anything else propagates. *)
let wrap_return (body : string) : string =
  Printf.sprintf
    "try {\n\
     %s\n\
     return E.VOID;\n\
     } catch (__e$: any) {\n\
    \  if (__e$ instanceof EReturn) return __e$.value;\n\
    \  throw __e$;\n\
     }"
    body

(* A loop that a receive branch's break/continue escapes catches the
   jump targeted at it and performs the native statement in place. *)
let wrap_loop_body (id : int) (needs : bool ref) (body : string) : string =
  if not !needs then body
  else
    Printf.sprintf
      "try {\n\
       %s\n\
       } catch (__e$: any) {\n\
      \  if (__e$ instanceof EBreak && __e$.id === %d) break;\n\
      \  if (__e$ instanceof EContinue && __e$.id === %d) continue;\n\
      \  throw __e$;\n\
       }"
      body id id

(* A local's JavaScript name: an Emo parameter or binding named
   `public`, `static`, `let`, or any other word JavaScript reserves
   (strict mode included) would emit an illegal declaration — the C
   emitter's `c_ident` guard, for this target. The suffix is `$`,
   which no Emo identifier can contain, so the mangled name cannot
   collide with another local. Module-level names are mangled with
   `__` elsewhere and never meet this list. *)

(* A module-level `var`'s cell: the same box shape a captured mutable
   local takes, at module scope — the `.v` holds the current value. The
   suffix rides the `__emo_cache` convention: the mangled name plus a
   tail no Emo identifier reaches. *)
let global_cell (g : string) : string = g ^ "__emo_cell"

let ts_local (name : string) : string =
  let reserved =
    List.mem name
      [
        "arguments";
        "await";
        "break";
        "case";
        "catch";
        "class";
        "const";
        "continue";
        "debugger";
        "default";
        "delete";
        "do";
        "else";
        "enum";
        "eval";
        "export";
        "extends";
        "false";
        "finally";
        "for";
        "function";
        "if";
        "implements";
        "import";
        "in";
        "instanceof";
        "interface";
        "let";
        "new";
        "null";
        "package";
        "private";
        "protected";
        "public";
        "return";
        "static";
        "super";
        "switch";
        "this";
        "throw";
        "true";
        "try";
        "typeof";
        "undefined";
        "var";
        "void";
        "while";
        "with";
        "yield";
      ]
  in
  if reserved then name ^ "$" else name

(* A tail `return f(args)` to the enclosing function becomes a
   parameter re-assignment and `continue` inside the driver loop — JS
   has no tail calls, and a deep await chain would blow the stack.
   Non-tail self-calls and cross-function tail calls keep the await
   shape (recorded limitation). *)
let trampoline env (f : Emo_ir.func) : bool =
  let rec in_body (xs : Emo_ir.stmt list) =
    List.exists
      (fun s ->
        match s with
        | Emo_ir.Return_stmt Emo_ir.{ desc = Call { func = g; _ }; _ }
          when g = f.Emo_ir.fname ->
            true
        | Emo_ir.Case { branches; _ } ->
            List.exists
              (fun (b : Emo_ir.branch) -> in_body b.Emo_ir.body)
              branches
        | Emo_ir.If { then_; else_; _ } -> in_body then_ || in_body else_
        | Emo_ir.While { body; _ } -> in_body body
        | Emo_ir.For { body; _ } -> in_body body
        | _ -> false)
      xs
  in
  in_body f.Emo_ir.fbody

(* ---- Patterns ---- *)

(* One branch's pattern as a predicate over the scrutinee [s]. *)
let rec pattern_test s (p : Emo_ast.pattern) : string =
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_binding _ -> "true"
  | Ast.Pattern_literal (L_int n) ->
      (* Int64 values are BigInt on this target: `0n === 0` is false in
         JavaScript, so the literal must carry the suffix. *)
      Printf.sprintf "(%s === %sn)" s (Int64.to_string n)
  | Ast.Pattern_literal (L_byte n) -> Printf.sprintf "(%s === %d)" s n
  | Ast.Pattern_literal (L_float f) ->
      Printf.sprintf "(%s instanceof EFloat && %s.v === %s)" s s
        (string_of_float f)
  | Ast.Pattern_literal (L_string str) -> Printf.sprintf "(%s === %S)" s str
  | Ast.Pattern_literal (L_bool b) -> Printf.sprintf "(%s === %b)" s b
  | Ast.Pattern_literal (L_char c) ->
      Printf.sprintf "(%s instanceof EChar && %s.c === %d)" s s c
  | Ast.Enum_member (t, m) ->
      Printf.sprintf
        "(%s instanceof EEnum && %s.type === %S && %s.member === %S)" s s t s m
  | Ast.Enum_member_shorthand _ ->
      failwith "an enum member shorthand reached ts unresolved"
  | Ast.Tuple_pattern ps ->
      let tests =
        List.mapi
          (fun i sub -> pattern_test (Printf.sprintf "%s.items[%d]" s i) sub)
          ps
      in
      Printf.sprintf "(%s instanceof ETuple && %s.items.length === %d && %s)" s
        s (List.length ps)
        (String.concat " && " tests)

(* The binding statements that recover a pattern's variables. *)
let rec pattern_bindings s (p : Emo_ast.pattern) : string list =
  match p.Ast.pattern_desc with
  | Ast.Wildcard | Ast.Pattern_literal _ | Ast.Enum_member _
  | Ast.Enum_member_shorthand _ ->
      []
  | Ast.Pattern_binding name ->
      [ Printf.sprintf "const %s = %s;" (ts_local name) s ]
  | Ast.Tuple_pattern ps ->
      List.concat
        (List.mapi
           (fun i sub ->
             pattern_bindings (Printf.sprintf "%s.items[%d]" s i) sub)
           ps)

let branch_binding_names (b : Emo_ir.branch) : string list =
  let rec go s (p : Emo_ast.pattern) : string list =
    match p.Ast.pattern_desc with
    | Ast.Wildcard | Ast.Pattern_literal _ | Ast.Enum_member _
    | Ast.Enum_member_shorthand _ ->
        []
    | Ast.Pattern_binding name -> [ name ]
    | Ast.Tuple_pattern ps ->
        List.concat
          (List.mapi
             (fun i sub -> go (Printf.sprintf "%s.items[%d]" s i) sub)
             ps)
  in
  go "__s" b.Emo_ir.pattern

(* ---- Expressions ---- *)

(* OCaml's %S escapes non-ASCII bytes as decimal byte escapes, which
   JavaScript reads as legacy octal — corrupting every multi-byte
   character. Emit ASCII directly and non-ASCII codepoints as
   unicode escapes. *)
let js_string (s : string) : string =
  let buf = Buffer.create (String.length s + 2) in
  Buffer.add_char buf '"';
  let n = String.length s in
  let push_ascii c =
    match c with
    | '"' -> Buffer.add_string buf "\\\""
    | '\\' -> Buffer.add_string buf "\\\\"
    | '\n' -> Buffer.add_string buf "\\n"
    | '\r' -> Buffer.add_string buf "\\r"
    | '\t' -> Buffer.add_string buf "\\t"
    | c -> Buffer.add_char buf c
  in
  let rec go i =
    if i >= n then ()
    else
      let b = Char.code s.[i] in
      if b < 0x80 then (
        push_ascii (Char.chr b);
        go (i + 1))
      else
        let cp =
          if b land 0xE0 = 0xC0 then
            ((b land 0x1F) lsl 6) lor (Char.code s.[i + 1] land 0x3F)
          else if b land 0xF0 = 0xE0 then
            ((b land 0x0F) lsl 12)
            lor ((Char.code s.[i + 1] land 0x3F) lsl 6)
            lor (Char.code s.[i + 2] land 0x3F)
          else
            ((b land 0x07) lsl 18)
            lor ((Char.code s.[i + 1] land 0x3F) lsl 12)
            lor ((Char.code s.[i + 2] land 0x3F) lsl 6)
            lor (Char.code s.[i + 3] land 0x3F)
        in
        Buffer.add_string buf (Printf.sprintf "\\u{%x}" cp);
        go
          (i
          +
          if b land 0xE0 = 0xC0 then 2 else if b land 0xF0 = 0xE0 then 3 else 4
          )
  in
  go 0;
  Buffer.add_char buf '"';
  Buffer.contents buf

let rec expr env (e : Emo_ir.expr) : string =
  match e.Emo_ir.desc with
  | Const (L_int n) -> Printf.sprintf "%Ldn" n
  | Const (L_byte n) -> string_of_int n
  | Const (L_float f) ->
      (* The shortest decimal that reads back to the same binary64 — the
         same rule the beam emitter uses. `string_of_float` would cut at
         twelve significant digits and lose the literal's low bits. *)
      let rec shortest p =
        if p >= 17 then Printf.sprintf "%.17g" f
        else
          let s = Printf.sprintf "%.*g" p f in
          if float_of_string s = f then s else shortest (p + 1)
      in
      Printf.sprintf "E.float(%s)" (shortest 1)
  | Const (L_string s) -> js_string s
  | Const (L_bool b) -> if b then "true" else "false"
  | Const (L_char c) -> Printf.sprintf "E.char(%d)" c
  | Void_value -> "E.VOID"
  | Type_ref name -> Printf.sprintf "%S" name
  | Var name ->
      if List.mem name env.refs then Printf.sprintf "%s.v" (ts_local name)
      else ts_local name
  | Global name ->
      if List.mem name env.fforeigns then
        raise
          (Emo_ir.Lower_error
             (Printf.sprintf
                "the typescript target does not support taking the value of \
                 the foreign definition `%s`"
                name));
      name
  | Tuple es ->
      Printf.sprintf "E.tuple(%s)" (String.concat ", " (List.map (expr env) es))
  | Array_lit es ->
      Printf.sprintf "E.array([%s])"
        (String.concat ", " (List.map (expr env) es))
  | Map_lit pairs ->
      Printf.sprintf "E.mapNew([%s])"
        (String.concat ", " (List.map (expr env) pairs))
  | Make_enum { enum_name; member } ->
      Printf.sprintf "E.enum_(%S, %S)" enum_name member
  | Interpolate es ->
      (* the conditional await keeps the turn order: a rendered value
         answers a string with no promise *)
      Printf.sprintf
        "(E._r = E.interpolate([%s]), (E._r instanceof Promise) ? \
         (E.guardValue(await E._r)) : E._r)"
        (String.concat ", " (List.map (expr env) es))
  | Unary (((Ast.Neg | Ast.Bit_not) as uop), x) ->
      (* The fixed-width paths read the operand's own static type, never
         the result's: a gradual operand is typed Int64 by result, and
         the fixed path reached past every kind check — into a JS
         TypeError, or a wrong Byte answer. A gradual operand takes the
         dynamic path, which reads the runtime kind and refuses with the
         interpreter's sentence. *)
      let fixed =
        match (uop, x.Emo_ir.ety) with
        | Ast.Neg, Emo_check.Int64 -> Some "i64Neg"
        | Ast.Bit_not, Emo_check.Int64 -> Some "i64BitNot"
        | Ast.Bit_not, Emo_check.Byte -> Some "byteBitNot"
        | Ast.Neg, _ | Ast.Bit_not, _ -> None
        | Ast.Not, _ -> assert false
      in
      let fn =
        match fixed with
        | Some name -> name
        | None -> if uop = Ast.Neg then "neg" else "bitNot"
      in
      Printf.sprintf "E.%s(%s)" fn (expr env x)
  | Unary (Ast.Not, x) ->
      (* the checked path answers for a typed Bool and refuses for
         anything else the run meets, so no truthiness leaks *)
      Printf.sprintf "E.not(%s)" (expr env x)
  | Cond { c; t; e = else_ } ->
      Printf.sprintf "(E.truthy(%s) ? (%s) : (%s))" (expr env c) (expr env t)
        (expr env else_)
  | Binary (op, l, r) -> (
      let lcode = expr env l in
      let rcode = expr env r in
      (* Fixed-width arithmetic takes its own runtime path: Int64 is a
         BigInt wrapping at 64 bits, Byte a number wrapping at 256.
         Comparisons and equality read either operand shape directly.
         A gradual operand keeps the dynamic path whatever the result's
         static type — the same rule the unary operators follow. *)
      let fixed =
        match (l.Emo_ir.ety, r.Emo_ir.ety) with
        | Emo_check.Unknown, _ | _, Emo_check.Unknown -> ""
        | _ -> (
            match e.Emo_ir.ety with
            | Emo_check.Int64 -> "i64"
            | Emo_check.Byte -> "byte"
            | _ -> "")
      in
      let call fn =
        Printf.sprintf "E.%s%s(%s, %s)" fixed
          (if fixed = "" then fn else String.capitalize_ascii fn)
          lcode rcode
      in
      match op with
      | Ast.And ->
          Printf.sprintf "(E.boolOf(%s, \"&&\") && E.boolOf(%s, \"&&\"))" lcode
            rcode
      | Ast.Or ->
          Printf.sprintf "(E.boolOf(%s, \"||\") || E.boolOf(%s, \"||\"))" lcode
            rcode
      | Ast.Eq -> call "eq"
      | Ast.Ne -> call "ne"
      | Ast.Lt -> call "lt"
      | Ast.Le -> call "le"
      | Ast.Gt -> call "gt"
      | Ast.Ge -> call "ge"
      | Ast.Add -> call "add"
      | Ast.Sub -> call "sub"
      | Ast.Mul -> call "mul"
      | Ast.Div -> call "div"
      | Ast.Mod -> call "mod"
      | Ast.Bit_and -> call "bitAnd"
      | Ast.Bit_or -> call "bitOr"
      | Ast.Bit_xor -> call "bitXor"
      | Ast.Shl -> call "shl"
      | Ast.Shr -> call "shr")
  | Index (b, i) -> Printf.sprintf "E.index(%s, %s)" (expr env b) (expr env i)
  | Field_read { obj; name } -> Printf.sprintf "(%s).%s" (expr env obj) name
  | Call { func; args } ->
      if List.mem func env.fforeigns then
        raise
          (Emo_ir.Lower_error
             (Printf.sprintf
                "the typescript target does not support a call to the foreign \
                 definition `%s`"
                func));
      Printf.sprintf "(E.guardValue(await %s(%s)))" func
        (String.concat ", " (List.map (expr env) args))
  | Call_value { f; args } ->
      Printf.sprintf "(E.guardValue(await E.callValue(%s, [%s])))" (expr env f)
        (String.concat ", " (List.map (expr env) args))
  | Method { self_; name; args } ->
      Printf.sprintf "(E.guardValue(await E.method(%s, %S, [%s])))"
        (expr env self_) (Emo_ir.sanitize_ident name)
        (String.concat ", " (List.map (expr env) args))
  | Builtin { name; args } ->
      let args_code = String.concat ", " (List.map (expr env) args) in
      if name = "println" then
        (* a bare comma expression, not a parenthesized one: several
           statement emitters leave the previous line without a `;`, and
           a leading `(` would glue into a call *)
        Printf.sprintf
          "E._r = E.println(%s), (E._r instanceof Promise) ? \
           (E.guardValue(await E._r)) : E._r"
          args_code
      else if name = "printf" then Printf.sprintf "E.printf(%s)" args_code
      else if name = "self_pid" then "E.self()"
      else if name = "halt" then "E.halt()"
      else if name = "fence" then "E.fence()"
      else Printf.sprintf "E.builtin(%S, [%s])" name args_code
  | Runtime_impl { name; args } ->
      (* The implementations answer promises; awaiting every one keeps a
         direct builtin call usable wherever an expression goes. *)
      Printf.sprintf "(E.guardValue(await E.runtimeImpl(%S, [%s])))" name
        (String.concat ", " (List.map (expr env) args))
  | Check_arg { arg; spec } ->
      Printf.sprintf "E.checkParam(%s, %s, %s, %s, %d)" (expr env arg)
        (js_string spec.Emo_ir.pc_name)
        (js_string spec.Emo_ir.pc_expected)
        (js_string spec.Emo_ir.pc_kind)
        spec.Emo_ir.pc_arity
  | Box_new e -> Printf.sprintf "E.box(%s)" (expr env e)
  | Atomic_new e -> Printf.sprintf "E.atomic(%s)" (expr env e)
  | Bytes_new e -> Printf.sprintf "E.bytesNew(%s)" (expr env e)
  | List_new e -> Printf.sprintf "E.listNew(%s)" (expr env e)
  | Builder_new -> "E.builderNew()"
  | Make_exception { message; data } -> (
      match data with
      | None -> Printf.sprintf "E.throwException(%s)" (expr env message)
      | Some d ->
          Printf.sprintf "E.throwException(%s, %s)" (expr env message)
            (expr env d))
  | Do_spawn { func; args } ->
      (* the arguments evaluate in the spawner (matching the other
         targets), so they are hoisted above the E.spawn call *)
      let arg_locals = List.map (fun _ -> fresh env) args in
      let pre =
        String.concat "\n"
          (List.mapi
             (fun i arg ->
               Printf.sprintf "const %s = E.guardValue(await %s);"
                 (List.nth arg_locals i) (expr env arg))
             args)
      in
      Printf.sprintf
        "(E.guardValue(await (async () => {\n\
         %s\n\
        \  return E.spawn(async () => {\n\
        \    return E.guardValue(await %s(%s));\n\
        \  });\n\
         })()))"
        pre
        (Emo_ir.sanitize_ident func)
        (String.concat ", " arg_locals)
  | Spawn_value { f; args } ->
      let arg_locals = List.map (fun _ -> fresh env) args in
      let pre =
        String.concat "\n"
          (List.mapi
             (fun i arg ->
               Printf.sprintf "const %s = E.guardValue(await %s);"
                 (List.nth arg_locals i) (expr env arg))
             args)
      in
      let f_code = expr env f in
      Printf.sprintf
        "(E.guardValue(await (async () => {\n\
         %s\n\
        \  return E.spawn(async () => {\n\
        \    return E.guardValue(await (%s)(%s));\n\
        \  });\n\
         })()))"
        pre f_code
        (String.concat ", " arg_locals)
  | Closure { cparams; cbody } ->
      let params =
        String.concat ", " (List.map (fun (p, _) -> ts_local p) cparams)
      in
      let saved = env.refs in
      let saved_name = env.fname in
      let saved_receive = env.in_receive in
      let saved_boundary = env.boundary in
      let saved_loops = env.loops in
      env.fname <- "";
      env.in_receive <- false;
      (* a block is a function boundary: its body may not jump out to
         an enclosing loop *)
      env.boundary <- 0;
      env.loops <- [];
      let body = stmts env cbody ~tail:true in
      env.fname <- saved_name;
      env.refs <- saved;
      env.in_receive <- saved_receive;
      env.boundary <- saved_boundary;
      env.loops <- saved_loops;
      Printf.sprintf "(async (%s) => {\n%s\n})" params (wrap_return body)
  | Emo_ir.Global_var g -> Printf.sprintf "(%s.v)" (global_cell g)

(* Sequenced statements: every line ends with `;`; a tail position
   returns. *)
and stmts env (xs : Emo_ir.stmt list) ~(tail : bool) : string =
  match xs with
  | [] -> if tail then "return E.VOID;" else ""
  | [ s ] -> stmt env s ~tail
  | s :: rest ->
      (* The head emits before the rest: a `var`'s ref registration must
         land before later statements read or assign through it. OCaml
         evaluates sprintf arguments right-to-left — inline, the rest
         would emit first and every ref shaped by the head would be
         missed. *)
      let head_code = stmt env s ~tail:false in
      Printf.sprintf "%s\n%s" head_code (stmts env rest ~tail)

and stmt env (s : Emo_ir.stmt) ~(tail : bool) : string =
  match s with
  | Check_params specs ->
      String.concat "\n"
        (List.map
           (fun (sp : Emo_ir.param_check) ->
             Printf.sprintf "E.checkParam(%s, %s, %s, %s, %d);"
               (ts_local sp.pc_name) (js_string sp.pc_name)
               (js_string sp.pc_expected) (js_string sp.pc_kind) sp.pc_arity)
           specs)
  | Effect e ->
      let code = expr env e in
      if tail then Printf.sprintf "%s;\nreturn E.VOID;" code
      else Printf.sprintf "%s;" code
  | Let { mutable_ = false; name; init } ->
      let init_code = expr env init in
      let name = ts_local name in
      if tail then
        Printf.sprintf "const %s = %s;\nreturn E.VOID;" name init_code
      else Printf.sprintf "const %s = %s;" name init_code
  | Let { mutable_ = true; name; init } ->
      (* The init reads outer bindings; the box registers afterwards. *)
      let init_code = expr env init in
      env.refs <- name :: env.refs;
      let name = ts_local name in
      if tail then
        Printf.sprintf "let %s = { v: %s };\nreturn E.VOID;" name init_code
      else Printf.sprintf "let %s = { v: %s };" name init_code
  | Assign_var { name; value } ->
      if List.mem name env.refs then
        Printf.sprintf "%s.v = %s;" (ts_local name) (expr env value)
      else Printf.sprintf "const %s = %s;" (ts_local name) (expr env value)
  | Set_global_var { name; value } ->
      let value_code = expr env value in
      Printf.sprintf "%s.v = %s;" (global_cell name) value_code
  | Set_field { self_; name; value } ->
      Printf.sprintf "(%s).%s = %s;" (expr env self_) name (expr env value)
  | Assign_index { target; index; value } ->
      (* the array mutates in place; the bounds rule is the read's,
         thrown loudly — a bare JS write would extend the array instead *)
      Printf.sprintf "E.setIndex(%s, %s, %s);" (expr env target)
        (expr env index) (expr env value)
  | If { cond; then_; else_ } ->
      Printf.sprintf "if (E.truthy(%s)) {\n%s\n} else {\n%s\n}" (expr env cond)
        (scoped env then_ ~tail:false)
        (scoped env else_ ~tail:false)
  | Case { scrutinee; branches; binding_msg } ->
      case env scrutinee branches ~tail binding_msg
  | Send { target; message } ->
      Printf.sprintf "E.send(%s, %s);" (expr env target) (expr env message)
  | Receive { branches } ->
      let root_receive = env.root_receive in
      env.root_receive <- false;
      let saved = env.in_receive in
      env.in_receive <- true;
      (* the dispatch runs inside the receive callback — a function
         boundary: a break/continue from a branch crosses it to the
         loop around the receive and the loop catches the jump *)
      env.boundary <- env.boundary + 1;
      let scratch = fresh env in
      let wrap_body body =
        if root_receive then
          Printf.sprintf "try {\n%s\n} finally {\nE.markRootEnd();\n}" body
        else body
      in
      (* Same shape as `case`: guards nest inside the bindings' scope. *)
      let rec chain bs =
        match bs with
        | [] -> "return E.noMatch;"
        | b :: rest -> (
            let test = pattern_test scratch b.Emo_ir.pattern in
            let bindings =
              String.concat "\n" (pattern_bindings scratch b.Emo_ir.pattern)
            in
            let body = wrap_body (scoped env b.Emo_ir.body ~tail:false) in
            let next = chain rest in
            match b.Emo_ir.guard with
            | Some g ->
                Printf.sprintf
                  "if (%s) {\n\
                   %s\n\
                   if (E.truthy(%s)) {\n\
                   %s\n\
                   return true;\n\
                   } else {\n\
                   %s\n\
                   }\n\
                   } else {\n\
                   %s\n\
                   }"
                  test bindings (expr env g) body next next
            | None ->
                Printf.sprintf
                  "if (%s) {\n%s\n%s\nreturn true;\n} else {\n%s\n}" test
                  bindings body next)
      in
      let dispatch = chain branches in
      env.in_receive <- saved;
      env.boundary <- env.boundary - 1;
      env.root_receive <- root_receive;
      let receive =
        Printf.sprintf "E.guardValue(await E.receive(async (%s) => {\n%s\n}))"
          scratch dispatch
      in
      (* A receive statement's own dispatch answer is not the body's:
         a branch's value leaves through Return_stmt's EReturn, and a
         Void body falls off as Void. *)
      if tail then Printf.sprintf "%s;\nreturn E.VOID;" receive
      else Printf.sprintf "%s;" receive
  | Raise e -> Printf.sprintf "E.throwException(%s);" (expr env e)
  | Return_stmt e -> (
      if env.in_receive then
        Printf.sprintf "throw new EReturn(%s);" (expr env e)
      else
        match e.Emo_ir.desc with
        | Emo_ir.Call { func = g; args } when g = env.fname ->
            (* Self tail call: evaluate every argument into a fresh
               temporary first — the expressions may still read the old
               parameter values (`loop(n - 1, f(n))` reads the old n) —
               then reassign the parameters and continue the driver
               loop. *)
            let temps =
              List.mapi (fun i _ -> Printf.sprintf "__tail%d" i) args
            in
            let evals =
              String.concat ""
                (List.map2
                   (fun t a -> Printf.sprintf "const %s = %s; " t (expr env a))
                   temps args)
            in
            let assigns =
              String.concat ""
                (List.map2
                   (fun p t -> Printf.sprintf "%s = %s; " p t)
                   env.fparams temps)
            in
            (* the labeled continue names the driver loop: a bare one
               would bind to an enclosing Emo loop when the tail call
               sits inside one *)
            Printf.sprintf "{ %s%scontinue __emo_driver; }" evals assigns
        | _ -> Printf.sprintf "return %s;" (expr env e))
  | While { cond; body; _ } ->
      (* Native loop; break/continue are the target's own unless a
         receive branch crosses this loop's function boundary, in which
         case the loop catches the jump. Body bindings are loop-scoped
         (the refs stack restores), and a Void body ending here falls
         off as undefined. *)
      let saved_refs = env.refs in
      let saved_loops = env.loops in
      let cond_code = Printf.sprintf "E.truthy(%s)" (expr env cond) in
      env.loop_next <- env.loop_next + 1;
      let id = env.loop_next in
      let needs = ref false in
      env.loops <- (id, env.boundary, needs) :: saved_loops;
      let body_code = stmts env body ~tail:false in
      env.refs <- saved_refs;
      env.loops <- saved_loops;
      let body_code = wrap_loop_body id needs body_code in
      let loop = Printf.sprintf "while (%s) {\n%s\n}" cond_code body_code in
      if tail then loop ^ "\nreturn E.VOID;" else loop
  | For { init; cond; post; body; _ } -> (
      (* The header `var` keeps the ref discipline — a `{ v: ... }` box
         — declared in a block ahead of a native `for`; the post is the
         third clause, so a native `continue` runs it first, a `break`
         skips it, both the language's own. The block contains the
         header binding: two sequential loops may share a header name. *)
      match init with
      | Emo_ir.Let { mutable_ = true; name; init = init_expr } ->
          let saved_refs = env.refs in
          let saved_loops = env.loops in
          let init_code = expr env init_expr in
          env.refs <- name :: env.refs;
          let cond_code = Printf.sprintf "E.truthy(%s)" (expr env cond) in
          let post_code =
            match post with
            | Emo_ir.Assign_var { name = pn; value; _ }
              when List.mem pn env.refs ->
                Printf.sprintf "%s.v = %s" (ts_local pn) (expr env value)
            | Emo_ir.Assign_var { name = pn; _ } ->
                failwith
                  ("ts: the `for` post assigns the non-mutable `" ^ pn ^ "`")
            | _ -> failwith "ts: this `for` post clause"
          in
          env.loop_next <- env.loop_next + 1;
          let id = env.loop_next in
          let needs = ref false in
          env.loops <- (id, env.boundary, needs) :: saved_loops;
          let body_code = stmts env body ~tail:false in
          env.refs <- saved_refs;
          env.loops <- saved_loops;
          let body_code = wrap_loop_body id needs body_code in
          let loop =
            Printf.sprintf "{\nlet %s = { v: %s };\nfor (; %s; %s) {\n%s\n}\n}"
              (ts_local name) init_code cond_code post_code body_code
          in
          if tail then loop ^ "\nreturn E.VOID;" else loop
      | _ -> failwith "ts: the `for` header binds a `var`")
  | Break -> (
      match env.loops with
      | [] -> failwith "ts: `break` outside a loop"
      | (id, opened_at, needs) :: _ ->
          if env.boundary > opened_at then begin
            needs := true;
            Printf.sprintf "throw new EBreak(%d);" id
          end
          else "break;")
  | Continue -> (
      match env.loops with
      | [] -> failwith "ts: `continue` outside a loop"
      | (id, opened_at, needs) :: _ ->
          if env.boundary > opened_at then begin
            needs := true;
            Printf.sprintf "throw new EContinue(%d);" id
          end
          else "continue;")

(* A branch body is a block of its own, the way a loop body is: a `var`
   declared inside goes out of scope where the block closes, and its ref
   registration goes with it — a later binding of the same name in the
   enclosing body is a plain binding, not a read of the closed cell. *)
and scoped env (xs : Emo_ir.stmt list) ~(tail : bool) : string =
  let saved = env.refs in
  let code = stmts env xs ~tail in
  env.refs <- saved;
  code

and case env scrutinee (branches : Emo_ir.branch list) ~(tail : bool)
    (binding_msg : string option) : string =
  let s = fresh env in
  (* Guards may reference pattern bindings, so a guarded arm nests its
     guard inside the bindings' scope; the fall-through is duplicated
     into both escapes (arm chains are short). *)
  let rec chain bs =
    match bs with
    | [] -> (
        match binding_msg with
        | Some msg -> Printf.sprintf "E.bindingError(%s, %s);" (js_string msg) s
        | None -> Printf.sprintf "E.caseError(%s);" s)
    | b :: rest -> (
        let test = pattern_test s b.Emo_ir.pattern in
        let bindings =
          String.concat "\n" (pattern_bindings s b.Emo_ir.pattern)
        in
        let body = scoped env b.Emo_ir.body ~tail in
        let next = chain rest in
        match b.Emo_ir.guard with
        | Some g ->
            Printf.sprintf
              "if (%s) {\n\
               %s\n\
               if (E.truthy(%s)) {\n\
               %s\n\
               } else {\n\
               %s\n\
               }\n\
               } else {\n\
               %s\n\
               }"
              test bindings (expr env g) body next next
        | None ->
            Printf.sprintf "if (%s) {\n%s\n%s\n} else {\n%s\n}" test bindings
              body next)
  in
  Printf.sprintf "{\n  const %s = %s;\n  %s\n}" s (expr env scrutinee)
    (chain branches)

(* ---- Declarations ---- *)

(* The current program's const thunks (mangled names); set by
   [emit_program]. A const thunk memoizes into a module-level cache: the
   initializer runs once, every read returns the same value. *)
let const_thunks : string list ref = ref []

let emit_func env (f : Emo_ir.func) : string =
  env.refs <- [];
  let params =
    String.concat ", " (List.map (fun (p, _) -> ts_local p) f.fparams)
  in
  let saved_name = env.fname in
  let saved_params = env.fparams in
  let saved_receive = env.in_receive in
  let saved_boundary = env.boundary in
  let saved_loops = env.loops in
  env.fname <- f.Emo_ir.fname;
  env.fparams <- List.map (fun (p, _) -> ts_local p) f.Emo_ir.fparams;
  env.in_receive <- false;
  env.boundary <- 0;
  env.loops <- [];
  let tramp = trampoline env f in
  let body =
    stmts env
      (Emo_ir.check_params_stmt f.Emo_ir.fchecks f.Emo_ir.fbody)
      ~tail:true
  in
  env.fname <- saved_name;
  env.fparams <- saved_params;
  env.in_receive <- saved_receive;
  env.boundary <- saved_boundary;
  env.loops <- saved_loops;
  if f.Emo_ir.fparams = [] && List.mem f.Emo_ir.fname !const_thunks then
    (* A const thunk: the initializer runs once, the module-level cache
       serves every later read — an allocating initializer keeps its
       identity, as in the interpreter. No Emo value is ever the JS
       undefined, so it is the not-yet-run sentinel. *)
    Printf.sprintf
      "async function %s() {\n\
      \  if (%s__emo_cache === undefined) {\n\
      \    %s__emo_cache = E.guardValue(await (async () => {\n\
       %s\n\
      \    })());\n\
      \  }\n\
      \  return %s__emo_cache;\n\
       }"
      f.Emo_ir.fname f.Emo_ir.fname f.Emo_ir.fname (wrap_return body)
      f.Emo_ir.fname
  else if tramp then
    (* `break` closes the driver on the base case: a Void def falls off
       the end of its body, and without it the `for (;;)` spins forever
       (float.copy_range hung the typescript target this way). A body
       that ends in `return` or `continue` never reaches it. *)
    Printf.sprintf "async function %s(%s) {\n%s\n}" f.Emo_ir.fname params
      (wrap_return
         (Printf.sprintf "__emo_driver: for (;;) {\n%s\n  break;\n}" body))
  else
    Printf.sprintf "async function %s(%s) {\n%s\n}" f.Emo_ir.fname params
      (wrap_return body)

(* The `X.new(...)` entry points: the IR lowers constructor calls to
   the mangled factory name; the factory builds the class instance
   (the constructor runs init). *)
let emit_ctor_factory env (c : Emo_ir.class_) : string =
  let params =
    match c.Emo_ir.cinit with
    | Some init -> (
        match init.Emo_ir.fparams with
        | _ :: rest -> List.map fst rest
        | [] -> [])
    | None -> []
  in
  if c.Emo_ir.cinit = None then
    Printf.sprintf "async function %s() {\n  return new %s();\n}"
      (c.Emo_ir.cname ^ "__new") c.Emo_ir.cname
  else
    Printf.sprintf
      "async function %s(%s) {\n\
      \  const __o = new %s();\n\
      \  E.guardValue(await __o.__emo_init(%s));\n\
      \  return __o;\n\
       }"
      (c.Emo_ir.cname ^ "__new")
      (String.concat ", " params)
      c.Emo_ir.cname
      (String.concat ", " params)

(* A class's content fields, in init-assignment order — the equality
   surface (__eq) reads them. *)
let class_fields (c : Emo_ir.class_) : string list =
  match c.Emo_ir.cinit with
  | None -> []
  | Some init ->
      List.filter_map
        (fun (s : Emo_ir.stmt) ->
          match s with Emo_ir.Set_field { name; _ } -> Some name | _ -> None)
        init.Emo_ir.fbody

(* The class-member name behind a mangled method fname: the mangled
   form is `cname "__" member`; call sites dispatch on the member. *)
let member_name (c : Emo_ir.class_) (m : Emo_ir.func) : string =
  let prefix = c.Emo_ir.cname ^ "__" in
  let n = m.Emo_ir.fname in
  if String.starts_with ~prefix n then
    String.sub n (String.length prefix) (String.length n - String.length prefix)
  else n

let emit_class env (c : Emo_ir.class_) : string =
  env.refs <- [];
  let fields = class_fields c in
  let eq_method =
    let field_eqs =
      List.map
        (fun name -> Printf.sprintf "E.eq(this.%s, o.%s)" name name)
        fields
    in
    let conj =
      match field_eqs with [] -> "true" | xs -> String.concat " && " xs
    in
    Printf.sprintf
      "  __eq(o: any): boolean {\n    return o instanceof %s && %s;\n  }\n"
      c.Emo_ir.cname conj
  in
  (* The constructor is empty: `init` runs in the async `__emo_init`
     method the factory awaits, since an init body may await a call. *)
  let ctor = "  constructor() {}\n" in
  let init_method =
    match c.Emo_ir.cinit with
    | None -> ""
    | Some init ->
        let self_param, real_params =
          match init.Emo_ir.fparams with
          | self_ :: rest -> (fst self_, List.map fst rest)
          | [] -> ("self", [])
        in
        let saved = env.refs in
        let saved_name = env.fname in
        let saved_params = env.fparams in
        let saved_receive = env.in_receive in
        let saved_boundary = env.boundary in
        let saved_loops = env.loops in
        env.fname <- "";
        env.fparams <- [];
        env.in_receive <- false;
        env.boundary <- 0;
        env.loops <- [];
        let params_code = String.concat ", " real_params in
        let body =
          stmts env
            (Emo_ir.check_params_stmt init.Emo_ir.fchecks init.Emo_ir.fbody)
            ~tail:false
        in
        env.refs <- saved;
        env.fname <- saved_name;
        env.fparams <- saved_params;
        env.in_receive <- saved_receive;
        env.boundary <- saved_boundary;
        env.loops <- saved_loops;
        Printf.sprintf
          "  async __emo_init(%s) {\n    const %s = this;\n%s\n  }\n"
          params_code self_param (wrap_return body)
  in
  let methods =
    String.concat "\n"
      (List.map
         (fun (m : Emo_ir.func) ->
           env.refs <- [];
           let self_param, real_params =
             match m.Emo_ir.fparams with
             | self_ :: rest -> (fst self_, List.map fst rest)
             | [] -> ("self", [])
           in
           let saved_name = env.fname in
           let saved_params = env.fparams in
           let saved_receive = env.in_receive in
           let saved_boundary = env.boundary in
           let saved_loops = env.loops in
           env.fname <- "";
           env.fparams <- [];
           env.in_receive <- false;
           env.boundary <- 0;
           env.loops <- [];
           let params_code = String.concat ", " real_params in
           let body =
             stmts env
               (Emo_ir.check_params_stmt m.Emo_ir.fchecks m.Emo_ir.fbody)
               ~tail:true
           in
           env.fname <- saved_name;
           env.fparams <- saved_params;
           env.in_receive <- saved_receive;
           env.boundary <- saved_boundary;
           env.loops <- saved_loops;
           Printf.sprintf "  async %s(%s) {\n    const %s = this;\n%s\n  }"
             (Emo_ir.sanitize_ident (member_name c m))
             params_code self_param (wrap_return body))
         c.Emo_ir.cmethods)
  in
  Printf.sprintf
    "class %s {\n\
    \  static __emo = %S;\n\
    \  static __emoFields = [%s];\n\
     %s%s%s%s\n\
     }\n"
    c.Emo_ir.cname c.Emo_ir.cdisplay
    (String.concat ", " (List.map (fun f -> Printf.sprintf "%S" f) fields))
    ctor init_method eq_method methods

(* ---- The program ---- *)

(* The prelude rides the compiler as generated data
   (src/emo_codegen/ts, the C runtime's mechanism); nothing is read
   from beside the binary or the host build tree. It is the shared core
   plus the Node host. *)
let ts_prelude = Emo_ts_runtime_data.ts_prelude

let emit_program (program : Emo_ir.program) : string =
  const_thunks := program.Emo_ir.pconsts;
  let buf = Buffer.create (16 * 1024) in
  let env =
    {
      buf;
      refs = [];
      fresh = 0;
      fname = "";
      fparams = [];
      in_receive = false;
      boundary = 0;
      loops = [];
      loop_next = 0;
      root_receive = false;
      fforeigns =
        List.filter_map
          (fun (f : Emo_ir.func) ->
            if f.Emo_ir.fforeign <> None then Some f.Emo_ir.fname else None)
          program.Emo_ir.pfuncs;
    }
  in
  Buffer.add_string buf ts_prelude;
  Buffer.add_string buf "\n// ---- program ----\n";
  List.iter
    (fun (name, sigs) ->
      let entries =
        String.concat ", "
          (List.map (fun (m, a) -> Printf.sprintf "[%S, %d]" m a) sigs)
      in
      put env "E.interfaces[%S] = [%s];\n" name entries)
    program.Emo_ir.pinterfaces;
  List.iter
    (fun (c : Emo_ir.class_) ->
      put env "%s\n" (emit_class env c);
      put env "%s\n" (emit_ctor_factory env c))
    program.Emo_ir.pclasses;
  (* A const thunk's module-level cache: declared before the functions
     that read and fill it. A module-level `var`'s cell rides beside it
     — declared before the bodies that read and write it, its value
     fills inside the root body below. *)
  List.iter (fun c -> put env "let %s__emo_cache;\n" c) program.Emo_ir.pconsts;
  List.iter
    (fun (g, _) -> put env "let %s = { v: undefined };\n" (global_cell g))
    program.Emo_ir.pglobals;
  List.iter
    (fun (f : Emo_ir.func) ->
      if f.Emo_ir.fforeign = None then put env "%s\n" (emit_func env f))
    program.Emo_ir.pfuncs;
  (* An uncaught failure is reported and the process exits 70, the
     compiler's external-step code. *)
  (* The entry is a body of its own: the last def's mutable locals are
     not its locals, so none of their names may reach the entry's
     emission as a cell. *)
  env.refs <- [];
  env.fname <- "";
  env.fparams <- [];
  env.in_receive <- false;
  env.boundary <- 0;
  env.loops <- [];
  (* The module-level `var`s initialize in declaration order before the
     entry's own top level, mirroring the interpreter: each initializer
     evaluates once, and the cell keeps the value it lands. *)
  let global_inits =
    List.concat_map
      (fun (g, init) ->
        let init_code = expr env init in
        [ Printf.sprintf "%s.v = %s;" (global_cell g) init_code ])
      program.Emo_ir.pglobals
  in
  let root_code =
    match List.rev program.Emo_ir.pinit with
    | [] -> ""
    | last :: rev_rest ->
        let prefix = stmts env (List.rev rev_rest) ~tail:false in
        env.root_receive <-
          (match last with Emo_ir.Receive _ -> true | _ -> false);
        let last_code = stmt env last ~tail:false in
        env.root_receive <- false;
        if prefix = "" then last_code else prefix ^ "\n" ^ last_code
  in
  let root_body = String.concat "\n" (global_inits @ [ root_code ]) in
  put env
    "\n\
     E.runMain(async () => {\n\
     try {\n\
     %s\n\
     } finally {\n\
     E.endRoot();\n\
     }\n\
     }).catch((e: any) => {\n\
     if (e instanceof EHalt || e instanceof EReturn) return;\n\
    \      console.error(E.renderError(e));\n\
    \      process.exitCode = 70;\n\
     });\n"
    root_body;
  Buffer.contents buf

let emit_ts (program : Emo_ir.program) : string = emit_program program
