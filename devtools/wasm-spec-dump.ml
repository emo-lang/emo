(* wast2json in the reference interpreter's own words.
 *
 * Built by devtools/vendor-wasm-spec as an executable inside a staged
 * copy of the WebAssembly/spec checkout's interpreter/ directory: the
 * `wasm` library gives this program the spec parser and encoder, and
 * its output has the shape vendor-wasm-spec reads (the command list
 * plus the module files beside it) for every test/core family the
 * installed wabt cannot parse — WasmGC's text first of all.
 *
 * Usage: wastdump <file.wast> -o <out.json>
 *)

open Wasm

let json_escape s =
  let b = Buffer.create (String.length s + 2) in
  Buffer.add_char b '"';
  String.iter
    (fun c ->
      match c with
      | '"' -> Buffer.add_string b "\\\""
      | '\\' -> Buffer.add_string b "\\\\"
      | '\n' -> Buffer.add_string b "\\n"
      | '\r' -> Buffer.add_string b "\\r"
      | '\t' -> Buffer.add_string b "\\t"
      | '\b' -> Buffer.add_string b "\\b"
      | '\012' -> Buffer.add_string b "\\f"
      | c when Char.code c < 0x20 ->
          Buffer.add_string b (Printf.sprintf "\\u%04x" (Char.code c))
      | c -> Buffer.add_char b c)
    s;
  Buffer.add_char b '"';
  Buffer.contents b

let u32 x = Int64.to_string (Int64.logand (Int64.of_int32 x) 0xffff_ffffL)
let u32_of_int x = Int64.to_string (Int64.logand (Int64.of_int x) 0xffff_ffffL)
let u64 x = Printf.sprintf "%Lu" x

let num_value (n : Value.num) =
  match n with
  | Value.I32 x -> ("i32", u32 x)
  | Value.I64 x -> ("i64", u64 x)
  | Value.F32 x -> ("f32", u32 (F32.to_bits x))
  | Value.F64 x -> ("f64", u64 (F64.to_bits x))

let value_json t v =
  Printf.sprintf "{\"type\": %s, \"value\": %s}" (json_escape t) (json_escape v)

let typed_value_json t = Printf.sprintf "{\"type\": %s}" (json_escape t)

let nan_class = function
  | Script.CanonicalNan -> "nan:canonical"
  | Script.ArithmeticNan -> "nan:arithmetic"

let nan_value_json
    (nanop : (Lib.void, Lib.void, Script.nan, Script.nan) Value.op) =
  match nanop with
  | Value.F32 nan -> value_json "f32" (nan_class nan)
  | Value.F64 nan -> value_json "f64" (nan_class nan)
  | _ -> failwith "nan pattern with an integer type"

let numpat_json = function
  | Script.NumPat n ->
      let t, v = num_value n.Source.it in
      value_json t v
  | Script.NanPat nanop -> nan_value_json nanop.Source.it

let lane_of_shape = function
  | V128.I8x16 () -> ("i8", 8)
  | V128.I16x8 () -> ("i16", 16)
  | V128.I32x4 () -> ("i32", 32)
  | V128.I64x2 () -> ("i64", 64)
  | V128.F32x4 () -> ("f32", 32)
  | V128.F64x2 () -> ("f64", 64)

let mask bits x =
  if bits >= 64 then u64 x
  else
    let m = Int64.pred (Int64.shift_left 1L bits) in
    Int64.to_string (Int64.logand x m)

let lane_num bits (n : Value.num) =
  match n with
  | Value.I32 x -> mask bits (Int64.logand (Int64.of_int32 x) 0xffff_ffffL)
  | Value.I64 x -> mask bits x
  | Value.F32 x ->
      mask bits (Int64.logand (Int64.of_int32 (F32.to_bits x)) 0xffff_ffffL)
  | Value.F64 x -> mask bits (F64.to_bits x)

let lane_json bits = function
  | Script.NumPat n -> json_escape (lane_num bits n.Source.it)
  | Script.NanPat nanop -> (
      match nanop.Source.it with
      | Value.F32 nan | Value.F64 nan -> json_escape (nan_class nan)
      | _ -> failwith "nan pattern with an integer type")

let v128_result_json shape lanes =
  let lt, bits = lane_of_shape shape in
  let vals = String.concat ", " (List.map (lane_json bits) lanes) in
  Printf.sprintf "{\"type\": \"v128\", \"lane_type\": %s, \"value\": [%s]}"
    (json_escape lt) vals

(* The parsed Value.vec carries the 16 packed bytes, not the lane shape;
   recover the lane shape from the literal's own source text. *)
let source_texts : (string, string) Hashtbl.t = Hashtbl.create 4

let source_text file =
  match Hashtbl.find_opt source_texts file with
  | Some t -> t
  | None ->
      let ic = open_in_bin file in
      let n = in_channel_length ic in
      let t = really_input_string ic n in
      close_in ic;
      Hashtbl.add source_texts file t;
      t

let offset_of_loc text (loc : Source.loc) =
  let line = ref 1 in
  let i = ref 0 in
  let n = String.length text in
  while !line < loc.Source.line && !i < n do
    if text.[!i] = '\n' then incr line;
    incr i
  done;
  !i + loc.Source.column

let shape_of_literal (lit : Script.literal) =
  let text = source_text lit.Source.at.Source.left.Source.file in
  let a = offset_of_loc text lit.Source.at.Source.left in
  let b = offset_of_loc text lit.Source.at.Source.right in
  let b = min b (String.length text) in
  let slice = if b > a then String.sub text a (b - a) else "" in
  let rec find i =
    if i + 11 > String.length slice then None
    else if String.sub slice i 11 = "v128.const" then Some i
    else find (i + 1)
  in
  let tok =
    match find 0 with
    | None -> None
    | Some i ->
        let j = ref (i + 11) in
        let is_space c = c = ' ' || c = '\t' || c = '\r' || c = '\n' in
        while !j < String.length slice && is_space slice.[!j] do
          incr j
        done;
        let k = !j in
        while
          !j < String.length slice
          &&
          let c = slice.[!j] in
          (c >= 'a' && c <= 'z')
          || (c >= 'A' && c <= 'Z')
          || (c >= '0' && c <= '9')
        do
          incr j
        done;
        if !j > k then Some (String.sub slice k (!j - k)) else None
  in
  match tok with
  | Some "i8x16" -> V128.I8x16 ()
  | Some "i16x8" -> V128.I16x8 ()
  | Some "i32x4" -> V128.I32x4 ()
  | Some "i64x2" -> V128.I64x2 ()
  | Some "f32x4" -> V128.F32x4 ()
  | Some "f64x2" -> V128.F64x2 ()
  | _ -> V128.I32x4 ()

let u16 x = Int64.to_string (Int64.logand (Int64.of_int x) 0xffffL)

let v128_literal_json lit (v : Value.vec) =
  match v with
  | Value.V128 bits ->
      let shape = shape_of_literal lit in
      let lt, _ = lane_of_shape shape in
      let bytes = Bytes.of_string (V128.to_bits bits) in
      let vals =
        match shape with
        | V128.I8x16 () ->
            List.init 16 (fun i -> u32_of_int (Bytes.get_int8 bytes i))
        | V128.I16x8 () ->
            List.init 8 (fun i -> u16 (Bytes.get_int16_le bytes (i * 2)))
        | V128.I32x4 () ->
            List.init 4 (fun i -> u32 (Bytes.get_int32_le bytes (i * 4)))
        | V128.I64x2 () ->
            List.init 2 (fun i -> u64 (Bytes.get_int64_le bytes (i * 8)))
        | V128.F32x4 () ->
            List.init 4 (fun i -> u32 (Bytes.get_int32_le bytes (i * 4)))
        | V128.F64x2 () ->
            List.init 2 (fun i -> u64 (Bytes.get_int64_le bytes (i * 8)))
      in
      Printf.sprintf "{\"type\": \"v128\", \"lane_type\": %s, \"value\": [%s]}"
        (json_escape lt)
        (String.concat ", " (List.map json_escape vals))

let heap_types = function
  | Types.FuncHT -> value_json "funcref" "null"
  | Types.ExternHT -> value_json "externref" "null"
  | ht ->
      Printf.sprintf "{\"type\": \"ref.null\", \"heap\": %s}"
        (json_escape (Types.string_of_heaptype ht))

let host_ref_json n = value_json "hostref" (u32 n)

let ref_value_json r =
  match r with
  | Script.HostRef n -> host_ref_json n
  | Extern.ExternRef (Script.HostRef n) -> value_json "externref" (u32 n)
  | Value.NullRef -> "{\"type\": \"ref.null\"}"
  | _ -> typed_value_json "ref"

let ref_pat_json = function
  | Script.RefPat r -> ref_value_json r.Source.it
  | Script.RefTypePat ht -> (
      match ht with
      | Types.FuncHT -> value_json "funcref" "0"
      | Types.ExternHT -> typed_value_json "externref"
      | _ -> typed_value_json (Types.string_of_heaptype ht ^ "ref"))
  | Script.NullPat ht -> heap_types ht

let rec result_json (r : Script.result) =
  match r.Source.it with
  | Script.NumResult np -> numpat_json np
  | Script.VecResult (Script.VecPat (Value.V128 (shape, lanes))) ->
      v128_result_json shape lanes
  | Script.RefResult rp -> ref_pat_json rp
  | Script.EitherResult rs ->
      Printf.sprintf "{\"type\": \"either\", \"results\": [%s]}"
        (String.concat ", " (List.map result_json rs))

let literal_json (lit : Script.literal) =
  match lit.Source.it with
  | Script.ValLit (Value.Num n) ->
      let t, v = num_value n in
      value_json t v
  | Script.ValLit (Value.Vec v) -> v128_literal_json lit v
  | Script.ValLit (Value.Ref r) -> ref_value_json r
  | Script.NullLit ht -> heap_types ht

let action_json (act : Script.action) =
  let var_field = function
    | Some (v : Script.var) ->
        Printf.sprintf "\"module\": %s, " (json_escape v.Source.it)
    | None -> ""
  in
  let name n = json_escape (Utf8.encode n) in
  match act.Source.it with
  | Script.Invoke (x_opt, field, args) ->
      Printf.sprintf "{\"type\": \"invoke\", %s\"field\": %s, \"args\": [%s]}"
        (var_field x_opt) (name field)
        (String.concat ", " (List.map literal_json args))
  | Script.Get (x_opt, field) ->
      Printf.sprintf "{\"type\": \"get\", %s\"field\": %s}" (var_field x_opt)
        (name field)

(* ---- materializing module files ---- *)

let module_counter = ref 0
let module_files : (string, string) Hashtbl.t = Hashtbl.create 16

let write_bytes path content =
  let oc = open_out_bin path in
  Fun.protect
    ~finally:(fun () -> close_out oc)
    (fun () -> output_string oc content)

let stem name =
  if Filename.extension name = ".wast" then Filename.chop_extension name
  else name

(* [malformed_text] marks assert_malformed's textual forms: those test
   the text parser, so wabt writes a .wat and the binary corpus skips it. *)
let materialize ~dir ~base ~malformed_text (def : Script.definition) =
  let n = !module_counter in
  incr module_counter;
  let filename ext buf =
    let name = Printf.sprintf "%s.%d.%s" base n ext in
    write_bytes (Filename.concat dir name) buf;
    name
  in
  match def.Source.it with
  | Script.Textual (m, cs) ->
      if malformed_text then
        (filename "wat" (Sexpr.to_string 80 (Arrange.module_ m)), "text")
      else (filename "wasm" (Encode.encode_with_custom (m, cs)), "binary")
  | Script.Encoded (_, s) -> (filename "wasm" s.Source.it, "binary")
  | Script.Quoted (_, s) -> (filename "wat" s.Source.it, "text")

let line_of (p : 'a Source.phrase) = p.Source.at.Source.left.Source.line

let run wast out_json =
  let script = Parse.Script.parse_file wast in
  let dir = Filename.dirname out_json in
  let base = stem (Filename.basename wast) in
  let commands = ref [] in
  let add line json =
    commands := Printf.sprintf "{\"line\": %d, %s}" line json :: !commands
  in
  let emit_module_def line var_opt def =
    let file, mtype = materialize ~dir ~base ~malformed_text:false def in
    (match var_opt with
    | Some (v : Script.var) -> Hashtbl.replace module_files v.Source.it file
    | None -> ());
    let name =
      match var_opt with
      | Some (v : Script.var) ->
          Printf.sprintf ", \"name\": %s" (json_escape v.Source.it)
      | None -> ""
    in
    let extra = if mtype = "text" then ", \"module_type\": \"text\"" else "" in
    add line
      (Printf.sprintf "\"type\": \"module\"%s, \"filename\": %s%s" name
         (json_escape file) extra)
  in
  let emit_assert_def line what def ~malformed_text text =
    let file, mtype = materialize ~dir ~base ~malformed_text def in
    add line
      (Printf.sprintf
         "\"type\": %s, \"filename\": %s, \"module_type\": %s, \"text\": %s"
         (json_escape what) (json_escape file) (json_escape mtype)
         (json_escape text))
  in
  let emit_module_assert line what def msg =
    let file, mtype = materialize ~dir ~base ~malformed_text:false def in
    add line
      (Printf.sprintf
         "\"type\": %s, \"filename\": %s, \"module_type\": %s, \"text\": %s"
         (json_escape what) (json_escape file) (json_escape mtype)
         (json_escape msg))
  in
  let file_for_var v =
    match Hashtbl.find_opt module_files v.Source.it with
    | Some f -> f
    | None -> failwith ("assertion names an unknown module " ^ v.Source.it)
  in
  let rec walk = function
    | [] -> ()
    | cmd :: rest -> (
        let line = line_of cmd in
        match cmd.Source.it with
        | Script.Module (var_opt, def) -> (
            match rest with
            | ({ Source.it = Script.Assertion ass; _ } as _next) :: rest'
              when match ass.Source.it with
                   | Script.AssertUnlinkable (None, _) -> true
                   | Script.AssertUninstantiable (None, _) -> true
                   | _ -> false ->
                let what, msg =
                  match ass.Source.it with
                  | Script.AssertUnlinkable (_, msg) ->
                      ("assert_unlinkable", msg)
                  | Script.AssertUninstantiable (_, msg) ->
                      ("assert_uninstantiable", msg)
                  | _ -> assert false
                in
                emit_module_assert (line_of def) what def msg;
                walk rest'
            | _ ->
                emit_module_def line var_opt def;
                walk rest)
        | Script.Instance _ -> walk rest
        | Script.Register (name, x_opt) ->
            let name_field =
              match x_opt with
              | Some (v : Script.var) ->
                  Printf.sprintf "\"name\": %s, " (json_escape v.Source.it)
              | None -> ""
            in
            add line
              (Printf.sprintf "\"type\": \"register\", %s\"as\": %s" name_field
                 (json_escape (Utf8.encode name)));
            walk rest
        | Script.Action act ->
            add line
              (Printf.sprintf "\"type\": \"action\", \"action\": %s"
                 (action_json act));
            walk rest
        | Script.Assertion ass ->
            (match ass.Source.it with
            | Script.AssertMalformed (def, msg) ->
                emit_assert_def (line_of def) "assert_malformed" def
                  ~malformed_text:true msg
            | Script.AssertInvalid (def, msg) ->
                emit_assert_def (line_of def) "assert_invalid" def
                  ~malformed_text:false msg
            | Script.AssertMalformedCustom (def, msg) ->
                emit_assert_def (line_of def) "assert_malformed_custom" def
                  ~malformed_text:true msg
            | Script.AssertInvalidCustom (def, msg) ->
                emit_assert_def (line_of def) "assert_invalid_custom" def
                  ~malformed_text:false msg
            | Script.AssertUnlinkable (Some v, msg) ->
                add (line_of ass)
                  (Printf.sprintf
                     "\"type\": \"assert_unlinkable\", \"filename\": %s, \
                      \"module_type\": \"binary\", \"text\": %s"
                     (json_escape (file_for_var v))
                     (json_escape msg))
            | Script.AssertUninstantiable (Some v, msg) ->
                add (line_of ass)
                  (Printf.sprintf
                     "\"type\": \"assert_uninstantiable\", \"filename\": %s, \
                      \"module_type\": \"binary\", \"text\": %s"
                     (json_escape (file_for_var v))
                     (json_escape msg))
            | Script.AssertUnlinkable (None, _)
            | Script.AssertUninstantiable (None, _) ->
                failwith "assertion without a module"
            | Script.AssertReturn (act, results) ->
                let exp = String.concat ", " (List.map result_json results) in
                add (line_of act)
                  (Printf.sprintf
                     "\"type\": \"assert_return\", \"action\": %s, \
                      \"expected\": [%s]"
                     (action_json act) exp)
            | Script.AssertException act ->
                add (line_of act)
                  (Printf.sprintf
                     "\"type\": \"assert_exception\", \"action\": %s"
                     (action_json act))
            | Script.AssertTrap (act, msg) ->
                add (line_of act)
                  (Printf.sprintf
                     "\"type\": \"assert_trap\", \"action\": %s, \"text\": %s"
                     (action_json act) (json_escape msg))
            | Script.AssertExhaustion (act, msg) ->
                add (line_of act)
                  (Printf.sprintf
                     "\"type\": \"assert_exhaustion\", \"action\": %s, \
                      \"text\": %s"
                     (action_json act) (json_escape msg)));
            walk rest
        | Script.Meta _ -> walk rest)
  in
  walk script;
  let body = String.concat ",\n  " (List.rev !commands) in
  let json =
    Printf.sprintf "{\"source_filename\": %s,\n \"commands\": [\n  %s]}\n"
      (json_escape wast) body
  in
  write_bytes out_json json

let () =
  let args = Array.to_list Sys.argv |> List.tl in
  let input = ref None and out = ref None in
  let rec go = function
    | [] -> ()
    | "-o" :: f :: rest ->
        out := Some f;
        go rest
    | f :: rest when String.length f > 0 && f.[0] = '-' -> go rest
    | f :: rest ->
        (match !input with None -> input := Some f | Some _ -> ());
        go rest
  in
  go args;
  let wast =
    match !input with
    | Some f -> f
    | None ->
        prerr_endline "usage: wastdump <file.wast> -o <out.json>";
        exit 2
  in
  let out =
    match !out with
    | Some f -> f
    | None ->
        prerr_endline "usage: wastdump <file.wast> -o <out.json>";
        exit 2
  in
  try run wast out with
  | Parse_error.Syntax (at, msg) ->
      Printf.eprintf "%s: syntax error: %s\n" (Source.string_of_region at) msg;
      exit 1
  | Custom.Syntax (at, msg) ->
      Printf.eprintf "%s: custom syntax error: %s\n"
        (Source.string_of_region at)
        msg;
      exit 1
  | exn ->
      Printf.eprintf "wastdump: %s\n" (Printexc.to_string exn);
      exit 1
