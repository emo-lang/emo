(* The Emo language server.

   Speaks LSP over stdio and serves:
   - diagnostics (lex, parse, check, and manifest/require pairing)
   - completion (keywords, built-ins, module names, declarations, members,
     packages)
   - hover and go-to-definition
   - document and workspace symbols
   - semantic tokens
   - code actions (adding a missing dependency to package.emo)
   - package commands and a package-info request for the client's view *)

module Ast = Emo_ast
module Ix = Lsp_index
module Resolve = Lsp_resolve
module Completion = Lsp_completion
module Protocol = Lsp_protocol
module Span = Emo_support.Span
module Diagnostic = Emo_support.Diagnostic

type state = {
  oc : out_channel;
  mutable root : string option;
  mutable registry : string option;
  mutable emo_path : string;
  mutable shutdown : bool;
  (* Directories already told about their missing package.emo, so the
     notice is said once per directory rather than on every keystroke. *)
  mutable untold_dirs : string list;
}

(* ---- Telling the client why nothing is indexed ---------------------- *)

let log_message state message =
  Protocol.notify state.oc ~method_:"window/logMessage"
    (`Assoc [ ("type", `Int 3); ("message", `String message) ])

let warning_message state message =
  Protocol.notify state.oc ~method_:"window/showMessage"
    (`Assoc [ ("type", `Int 2); ("message", `String message) ])

let no_manifest_message dir =
  Printf.sprintf
    "%s has no package.emo, so the editor indexes no project there. Run `emo \
     new <name>` to scaffold one, or run the `emo.package.init` command."
    dir

let note_no_manifest (state : state) (dir : string) : unit =
  let dir = Lsp_util.normalize_path dir in
  if not (List.mem dir state.untold_dirs) then (
    state.untold_dirs <- dir :: state.untold_dirs;
    log_message state (no_manifest_message dir))

(* ---- Position helpers ----------------------------------------------- *)

let pos line character =
  `Assoc [ ("line", `Int line); ("character", `Int character) ]

let range_of_span text starts (span : Span.t) : Yojson.Safe.t =
  let sl, sc = Lsp_util.offset_to_position text starts span.Span.start in
  let el, ec = Lsp_util.offset_to_position text starts span.Span.stop in
  `Assoc [ ("start", pos sl sc); ("end", pos el ec) ]

let range_of_span2 text starts (a : Span.t) (b : Span.t) : Yojson.Safe.t =
  let sl, sc = Lsp_util.offset_to_position text starts a.Span.start in
  let el, ec = Lsp_util.offset_to_position text starts b.Span.stop in
  `Assoc [ ("start", pos sl sc); ("end", pos el ec) ]

(* ---- Loading documents ---------------------------------------------- *)

let path_of_uri (uri : string) : string option = Lsp_util.uri_to_path uri

(* The text to serve for a request: the open buffer, else the file. *)
let text_and_path (uri : string) : (string * string) option =
  match Lsp_document.find uri with
  | Some doc -> Some (doc.text, doc.path)
  | None -> (
      match path_of_uri uri with
      | Some path -> (
          match Lsp_util.read_file path with
          | Some text -> Some (text, path)
          | None -> None)
      | None -> None)

let parse (file : string) (text : string) : Ast.item list * Diagnostic.t list =
  match Emo_parser.parse_program_with_diagnostics ~file ~source:text with
  | items, diagnostics -> (items, diagnostics)
  | exception Emo_lexer.Error d -> ([], [ d ])

(* ---- Project root and module path ----------------------------------- *)

let root_for_file (state : state) (file : string) : string option =
  Ix.find_root ?fallback:state.root file

let module_path_of_file (root : string) (file : string) : string list =
  let root = Lsp_util.normalize_path root in
  let file = Lsp_util.normalize_path file in
  if not (Lsp_util.is_within ~dir:root file) then []
  else
    let rel =
      if file = root then ""
      else
        let plen = String.length root in
        String.sub file (plen + 1) (String.length file - plen - 1)
    in
    if rel = "" then []
    else
      let no_ext = Filename.remove_extension rel in
      String.split_on_char '/' no_ext

let index_for_file (state : state) (file : string) : Ix.t =
  match root_for_file state file with
  | Some root -> Ix.get ?registry:state.registry root
  | None -> Ix.standalone ()

(* ---- Diagnostics ---------------------------------------------------- *)

let diagnostic_to_lsp (text : string) (starts : int array) (d : Diagnostic.t) :
    Yojson.Safe.t =
  let message =
    match d.Diagnostic.hint with
    | Some h -> d.Diagnostic.message ^ "\n\nhint: " ^ h
    | None -> d.Diagnostic.message
  in
  `Assoc
    [
      ("range", range_of_span text starts d.Diagnostic.span);
      ( "severity",
        `Int (match d.Diagnostic.severity with Error -> 1 | Warning -> 2) );
      ( "code",
        match d.Diagnostic.code with Some c -> `String c | None -> `Null );
      ("source", `String "emo");
      ("message", `String message);
    ]

(* Imports listed in a file, with their spans. *)
let imports_of (items : Ast.item list) : (string * Span.t) list =
  List.filter_map
    (fun (item : Ast.item) ->
      match item.Ast.item_desc with
      | Ast.Item_import name -> Some (name, item.Ast.item_span)
      | _ -> None)
    items

let manifest_deps (root : string) : (string * Emo_pkg.Version.t) list =
  let path = Filename.concat root "package.emo" in
  match Lsp_util.read_file path with
  | None -> []
  | Some source -> (
      match Emo_pkg.parse_manifest ~file:path ~source with
      | m -> m.Emo_pkg.deps
      | exception Emo_pkg.Manifest_error _ -> [])

(* Every import pairs with a manifest pin — a scoped name (`acme/tools`)
   and a standard-library short name alike — and a missing pin is a
   compile error in the compiler (E5006); surface it here as a
   quick-fixable diagnostic. For a standard-library name the hint names
   the version to add, read from a filesystem registry when one is
   configured and from the bundled standard library otherwise (an HTTP
   endpoint never hosts the top-level names, and the editor never waits
   on the network); a name the registry does not publish is E5009. *)
let missing_dep_diagnostics ?(registry : string option) (root : string)
    (items : Ast.item list) : Diagnostic.t list =
  if not (Lsp_util.file_exists (Filename.concat root "package.emo")) then []
  else
    let deps = manifest_deps root in
    let stdlib_registry =
      match registry with
      | Some endpoint when Lsp_util.is_directory endpoint ->
          Emo_pkg.Registry.Fs_dir endpoint
      | _ -> Emo_pkg.Registry.Embedded
    in
    List.filter_map
      (fun (name, span) ->
        if List.mem_assoc name deps then None
        else if String.contains name '/' then
          Some
            {
              Diagnostic.severity = Error;
              code = Some "E5006";
              message =
                Printf.sprintf
                  "`import \"%s\"` is not listed in package.emo deps" name;
              span;
              hint = Some "add the package to the manifest's deps block";
            }
        else
          match Emo_pkg.Registry.versions stdlib_registry ~name with
          | [] ->
              Some
                {
                  Diagnostic.severity = Error;
                  code = Some "E5009";
                  message =
                    Printf.sprintf
                      "`import \"%s\"` names no standard-library package" name;
                  span;
                  hint =
                    Some
                      "check the package name; same-package modules need no \
                       import";
                }
          | versions ->
              let highest = List.nth versions (List.length versions - 1) in
              Some
                {
                  Diagnostic.severity = Error;
                  code = Some "E5006";
                  message =
                    Printf.sprintf
                      "`import \"%s\"` is not listed in package.emo deps" name;
                  span;
                  hint =
                    Some
                      (Printf.sprintf
                         "add `\"%s\" = \"%s\"` to the manifest's deps block"
                         name
                         (Emo_pkg.Version.to_string highest));
                })
      (imports_of items)

let manifest_diagnostics ~(file : string) (text : string) : Diagnostic.t list =
  match Emo_pkg.parse_manifest ~file ~source:text with
  | _ -> []
  | exception Emo_pkg.Manifest_error d -> [ d ]
  | exception _ -> []

(* Raised by the expansion gate: the diagnostics it carries are the
   answer — the same refusal a build stops on, with the full check never
   running (docs/macros.md: a macro body that does not typecheck is
   rejected before it ever executes). *)
exception Expansion_failed of Diagnostic.t list

(* What one module's macro pass produced: the expanded items, or the
   diagnostics the gate or the expander refused with. *)
type expansion = Expanded of Ast.item list | Refused of Diagnostic.t list

(* The cross-module macro table, collected the way the build collects it
   (emo_project's program_macro_table): a raw scan over every indexed
   module but [exclude], pairing each `// #macro` def with its (module
   path, name). The index's parsed units are the scan — no file is read
   twice — and a module's own macros stay out: they ride its items,
   where a local name shadows an outside one. *)
let extra_macros_of (ix : Ix.t) ~(exclude : string list) :
    ((string list * string) * Ast.fun_def) list =
  List.concat_map
    (fun (path, unit_items) ->
      if path = exclude then []
      else
        List.filter_map
          (fun item ->
            match item.Ast.item_desc with
            | Ast.Item_def d
              when List.exists
                     (fun d -> d.Ast.directive_desc = Ast.Role_macro)
                     item.Ast.directives ->
                Some ((path, d.Ast.def_name), d)
            | _ -> None)
          unit_items)
    ix.Ix.units

(* One module through the macro gate and the expansion it guards: the
   gate checks the raw macro domain first (a broken macro body refuses
   the expansion), then the applications run and the generated
   declarations splice in. Files without directives take expand_macros'
   fast path untouched. *)
let expand_unit ~(modules : string list list) ~(packages : string list list)
    ~(package_deps : (string list * string list) list)
    ~(aliases : (string list * string list) list) ~(current : string list)
    ~(extra_macros : ((string list * string) * Ast.fun_def) list)
    (items : Ast.item list) : expansion =
  let precheck raw =
    match
      Emo_check.check_macro_domain ~modules ~packages ~package_deps ~aliases
        ~current ~extra_macros raw
    with
    | [] -> ()
    | ds -> raise (Expansion_failed ds)
  in
  let visible_extra =
    Emo_check.visible_macros ~packages ~package_deps ~current extra_macros
  in
  match Emo_eval.expand_macros ~precheck ~extra_macros:visible_extra items with
  | expanded -> Expanded expanded
  | exception Expansion_failed ds -> Refused ds
  | exception Emo_eval.Error d -> Refused [ d ]

let compute_diagnostics (state : state) (file : string) (text : string) :
    Diagnostic.t list =
  if Emo_pkg.is_manifest_file file then manifest_diagnostics ~file text
  else
    let items, parse_diags = parse file text in
    match parse_diags with
    | _ :: _ -> parse_diags
    | [] -> (
        match root_for_file state file with
        | None -> []
        | Some root ->
            let ix = Ix.get ?registry:state.registry root in
            let modules = List.map fst ix.modules in
            let current = module_path_of_file root file in
            (* Macro applications expand first, the way the build's parse
               cache expands them: every consumer — the checker included —
               sees the declarations the applications generate (`@eq`'s
               `eq?`, a memoize's wrapper) instead of the applications.
               A gate refusal answers for this module alone; the editor
               session of the file that owns a broken macro body reports
               it there. *)
            let expand path unit_items =
              expand_unit ~modules ~packages:ix.Ix.packages
                ~package_deps:ix.Ix.package_deps ~aliases:ix.Ix.aliases
                ~current:path
                ~extra_macros:(extra_macros_of ix ~exclude:path)
                unit_items
            in
            let diagnostics =
              match expand current items with
              | Refused ds -> ds
              | Expanded expanded ->
                  (* Pre-register every indexed module — project and
                     dependency alike — so a qualified member (`sync.done`,
                     `json.decode`) resolves in diagnostics, exactly as it
                     does in a full project check. The dependency walk's
                     package prefixes, declared deps, and main-entry
                     aliases ride along: the checker's visibility rule
                     keys on them, so a reference into a package resolves
                     the way a build resolves it. The type tables come
                     from the expanded units — a declaration a macro
                     generates in another module (`eq?` on a generated
                     struct) resolves here the way the build resolves it. *)
                  let units =
                    (current, expanded)
                    :: List.filter_map
                         (fun (path, unit_items) ->
                           if path = current then None
                           else
                             match expand path unit_items with
                             | Expanded expanded -> Some (path, expanded)
                             | Refused _ ->
                                 (* the broken module keeps its raw items;
                                    its own editor session reports it *)
                                 Some (path, unit_items))
                         (Ix.units_for ix ~current items)
                  in
                  let program, _ =
                    Emo_check.preregister_types ~packages:ix.Ix.packages
                      ~package_deps:ix.Ix.package_deps ~aliases:ix.Ix.aliases
                      ~units
                  in
                  let check_diags, _, _, _ =
                    Emo_check.check_module_typed ~modules ~current ~program
                      ~packages:ix.Ix.packages ~package_deps:ix.Ix.package_deps
                      ~aliases:ix.Ix.aliases expanded
                  in
                  check_diags
                  @ missing_dep_diagnostics ?registry:state.registry root items
            in
            (* Generated declarations carry spans from the macro's own
               file; a diagnostic born there names a foreign file, and
               mapping it onto this buffer would point at the wrong text.
               This module's own diagnostics are all spelled here, so the
               filter keeps them and drops only the foreign ones. *)
            List.filter
              (fun d -> String.equal d.Diagnostic.span.file file)
              diagnostics)

let publish_diagnostics (state : state) (uri : string) (file : string)
    (text : string) : unit =
  let starts = Lsp_util.line_starts text in
  if root_for_file state file = None then
    note_no_manifest state (Filename.dirname file);
  let diagnostics =
    List.map
      (diagnostic_to_lsp text starts)
      (compute_diagnostics state file text)
  in
  Protocol.notify state.oc ~method_:"textDocument/publishDiagnostics"
    (`Assoc [ ("uri", `String uri); ("diagnostics", `List diagnostics) ])

(* ---- Semantic tokens ------------------------------------------------ *)

let semantic_token_types =
  [|
    "namespace";
    "type";
    "class";
    "enum";
    "interface";
    "struct";
    "typeParameter";
    "parameter";
    "variable";
    "property";
    "enumMember";
    "event";
    "function";
    "method";
    "macro";
    "keyword";
    "modifier";
    "comment";
    "string";
    "number";
    "regexp";
    "operator";
  |]

let semantic_token_modifiers =
  [|
    "declaration";
    "definition";
    "readonly";
    "static";
    "deprecated";
    "abstract";
    "async";
    "modification";
    "documentation";
    "defaultLibrary";
  |]

let token_type_of ~(ix : Ix.t) ~(file : string)
    ~(decl_offsets : (int, unit) Hashtbl.t) (tok : Emo_lexer.Token.t) :
    (int * int) option =
  let open Emo_lexer.Token in
  let declared name =
    (* Prefer a struct/enum/interface/group declaration to give types a
       distinct colour. *)
    match
      List.filter
        (fun (s : Ix.symbol) -> s.Ix.file = file)
        (Ix.symbols_named ix name)
    with
    | s :: _ -> Some s
    | [] -> None
  in
  match tok.kind with
  | Keyword _ | True | False -> Some (15, 0)
  | Int64 _ | Byte _ | Float _ -> Some (19, 0)
  | Char _ | String_chunk _ | String_end | Interp_open | Interp_close ->
      Some (18, 0)
  | Upper_ident name -> (
      let mods =
        if Hashtbl.mem decl_offsets tok.span.Span.start then 1 else 0
      in
      match declared name with
      | Some s when s.Ix.kind = Ix.Kind.enum -> Some (3, mods)
      | Some s when s.Ix.kind = Ix.Kind.interface -> Some (4, mods)
      | Some s when s.Ix.kind = Ix.Kind.class_ -> Some (2, mods)
      | Some s when s.Ix.kind = Ix.Kind.struct_ -> Some (5, mods)
      | _ -> Some (1, mods))
  | Lower_ident name -> (
      let mods =
        if Hashtbl.mem decl_offsets tok.span.Span.start then 1 else 0
      in
      match declared name with
      | Some s when s.Ix.local -> Some (7, mods)
      | Some s when s.Ix.kind = Ix.Kind.namespace -> Some (0, mods)
      | Some s when s.Ix.kind = Ix.Kind.function_ -> Some (12, mods)
      | Some s when s.Ix.kind = Ix.Kind.method_ -> Some (13, mods)
      | Some s when s.Ix.kind = Ix.Kind.constant -> Some (8, mods)
      | Some s when s.Ix.kind = Ix.Kind.variable -> Some (8, mods)
      | _ -> Some (8, mods))
  | Op _ -> Some (21, 0)
  (* the reserved `// #`/`// @` directive lines highlight as macros *)
  | Directive _ -> Some (14, 0)
  | Eof -> None

let semantic_tokens (state : state) (file : string) (text : string) :
    Yojson.Safe.t =
  let starts = Lsp_util.line_starts text in
  let ix = index_for_file state file in
  let items, _ = parse file text in
  let decl_offsets : (int, unit) Hashtbl.t = Hashtbl.create 64 in
  List.iter
    (fun (s : Ix.symbol) ->
      if s.Ix.file = file then
        Hashtbl.replace decl_offsets s.Ix.span.Span.start ())
    (Ix.symbols_in_file ix file);
  List.iter
    (fun (s : Ix.symbol) ->
      Hashtbl.replace decl_offsets s.Ix.span.Span.start ())
    (Ix.collect_items ~file ~module_path:[] items);
  let toks =
    try Emo_lexer.Stream.to_list (Emo_lexer.lex ~file ~source:text)
    with Emo_lexer.Error _ -> []
  in
  let data = ref [] in
  let prev_line = ref 0 and prev_char = ref 0 in
  List.iter
    (fun (tok : Emo_lexer.Token.t) ->
      match token_type_of ~ix ~file ~decl_offsets tok with
      | None -> ()
      | Some (ty, mods) ->
          let sl, sc =
            Lsp_util.offset_to_position text starts tok.span.Span.start
          in
          let el, ec =
            Lsp_util.offset_to_position text starts tok.span.Span.stop
          in
          let length = if el = sl then ec - sc else ec in
          let length = max 0 length in
          let delta_line = sl - !prev_line in
          let delta_char = if delta_line = 0 then sc - !prev_char else sc in
          data :=
            !data
            @ [
                `Int delta_line;
                `Int delta_char;
                `Int length;
                `Int ty;
                `Int mods;
              ];
          prev_line := sl;
          prev_char := sc)
    toks;
  `Assoc [ ("data", `List !data) ]

(* ---- Symbols -------------------------------------------------------- *)

let symbol_kind_of_lsp (s : Ix.symbol) = s.Ix.kind

let location_of_symbol (s : Ix.symbol) : Yojson.Safe.t =
  let file = s.Ix.file in
  match Lsp_util.read_file file with
  | None ->
      `Assoc
        [
          ("uri", `String (Lsp_util.path_to_uri file));
          ("range", `Assoc [ ("start", pos 0 0); ("end", pos 0 0) ]);
        ]
  | Some text ->
      let starts = Lsp_util.line_starts text in
      `Assoc
        [
          ("uri", `String (Lsp_util.path_to_uri file));
          ("range", range_of_span text starts s.Ix.span);
        ]

let document_symbols_of_items (text : string) (starts : int array)
    (items : Ast.item list) : Yojson.Safe.t list =
  let node ~name ~detail ~kind ~span ~children =
    `Assoc
      [
        ("name", `String name);
        ("detail", `String detail);
        ("kind", `Int kind);
        ("range", range_of_span text starts span);
        ("selectionRange", range_of_span text starts span);
        ("children", `List children);
      ]
  in
  List.filter_map
    (fun (item : Ast.item) ->
      match item.Ast.item_desc with
      | Ast.Item_def d ->
          Some
            (node ~name:d.Ast.def_name ~detail:(Ix.def_signature d)
               ~kind:Ix.Kind.function_ ~span:d.Ast.def_span ~children:[])
      | Ast.Item_foreign f ->
          Some
            (node ~name:f.Ast.foreign_name ~detail:(Ix.foreign_signature f)
               ~kind:Ix.Kind.function_ ~span:f.Ast.foreign_span ~children:[])
      | Ast.Item_struct c ->
          let method_node (m : Ast.fun_def) =
            node ~name:m.Ast.def_name ~detail:(Ix.def_signature m)
              ~kind:Ix.Kind.method_ ~span:m.Ast.def_span ~children:[]
          in
          let field_node (f : Ast.field) =
            node ~name:f.Ast.field_name
              ~detail:("field " ^ f.Ast.field_name)
              ~kind:Ix.Kind.field ~span:f.Ast.field_span ~children:[]
          in
          let init_node =
            match c.Ast.struct_init with
            | Some i ->
                [
                  node ~name:"init"
                    ~detail:
                      ("def init(" ^ Ix.params_to_string i.Ast.def_params ^ ")")
                    ~kind:Ix.Kind.constructor ~span:i.Ast.def_span ~children:[];
                ]
            | None -> []
          in
          let children =
            init_node
            @ List.map method_node c.Ast.struct_methods
            @ List.map field_node c.Ast.struct_fields
          in
          Some
            (node ~name:c.Ast.struct_name ~detail:(Ix.struct_signature c)
               ~kind:Ix.Kind.struct_ ~span:c.Ast.struct_span ~children)
      | Ast.Item_class c ->
          let method_node (m : Ast.fun_def) =
            node ~name:m.Ast.def_name ~detail:(Ix.def_signature m)
              ~kind:Ix.Kind.method_ ~span:m.Ast.def_span ~children:[]
          in
          let field_node (f : Ast.field) =
            node ~name:f.Ast.field_name
              ~detail:("field " ^ f.Ast.field_name)
              ~kind:Ix.Kind.field ~span:f.Ast.field_span ~children:[]
          in
          let init_node =
            match c.Ast.class_init with
            | Some i ->
                [
                  node ~name:"init"
                    ~detail:
                      ("def init(" ^ Ix.params_to_string i.Ast.def_params ^ ")")
                    ~kind:Ix.Kind.constructor ~span:i.Ast.def_span ~children:[];
                ]
            | None -> []
          in
          let children =
            init_node
            @ List.map method_node c.Ast.class_methods
            @ List.map field_node c.Ast.class_fields
          in
          Some
            (node ~name:c.Ast.class_name ~detail:(Ix.class_signature c)
               ~kind:Ix.Kind.class_ ~span:c.Ast.class_span ~children)
      | Ast.Item_interface i ->
          let children =
            List.map
              (fun (m : Ast.method_sig) ->
                node ~name:m.Ast.sig_name
                  ~detail:
                    (Printf.sprintf "def %s(%s) %s" m.Ast.sig_name
                       (Ix.params_to_string m.Ast.sig_params)
                       (Ix.type_decl_to_string m.Ast.sig_return))
                  ~kind:Ix.Kind.method_ ~span:m.Ast.sig_span ~children:[])
              i.Ast.interface_methods
          in
          Some
            (node ~name:i.Ast.interface_name
               ~detail:("interface " ^ i.Ast.interface_name)
               ~kind:Ix.Kind.interface ~span:i.Ast.interface_span ~children)
      | Ast.Item_enum e ->
          let children =
            List.map
              (fun (m : Ast.member) ->
                node ~name:m.Ast.member_name
                  ~detail:(e.Ast.enum_name ^ "." ^ m.Ast.member_name)
                  ~kind:Ix.Kind.enum_member ~span:m.Ast.member_span ~children:[])
              e.Ast.enum_members
          in
          Some
            (node ~name:e.Ast.enum_name
               ~detail:("enum " ^ e.Ast.enum_name)
               ~kind:Ix.Kind.enum ~span:e.Ast.enum_span ~children)
      | Ast.Item_emo_group g ->
          let children =
            List.map
              (fun d ->
                node ~name:d.Ast.def_name ~detail:(Ix.def_signature d)
                  ~kind:Ix.Kind.function_ ~span:d.Ast.def_span ~children:[])
              g.Ast.group_defs
            @ List.map
                (fun (span, name, _, _) ->
                  node ~name
                    ~detail:(Printf.sprintf "const %s" name)
                    ~kind:Ix.Kind.constant ~span ~children:[])
                g.Ast.group_consts
          in
          Some
            (node ~name:g.Ast.group_name
               ~detail:("emo " ^ g.Ast.group_name)
               ~kind:Ix.Kind.namespace ~span:g.Ast.group_span ~children)
      | Ast.Item_stmt
          {
            Ast.stmt_desc =
              Ast.Binding
                {
                  mutable_;
                  pattern = { pattern_desc = Ast.Pattern_binding name; _ };
                  _;
                };
            stmt_span;
          } ->
          Some
            (node ~name
               ~detail:(if mutable_ then "var" else "const")
               ~kind:(if mutable_ then Ix.Kind.variable else Ix.Kind.constant)
               ~span:stmt_span ~children:[])
      | Ast.Item_stmt _ | Ast.Item_import _ -> None)
    items

(* ---- Running the CLI (package commands) ----------------------------- *)

let read_channel ic =
  let buf = Buffer.create 256 in
  let chunk = Bytes.create 4096 in
  let rec loop () =
    let n = input ic chunk 0 4096 in
    if n > 0 then (
      Buffer.add_subbytes buf chunk 0 n;
      loop ())
  in
  (try loop () with End_of_file -> ());
  Buffer.contents buf

(* Re-running the CLI for a package command.

   [bounded] marks the commands that are the toolchain working — `deps`,
   `check`, `build` — and so carry the build deadline. `emo run` executes
   the user's program, which may legitimately run forever, so it keeps an
   unbounded wait — and with it the inherited stdin that a program is
   entitled to, which the deadline's /dev/null would take away.

   Exit codes: the child's own, 128+n when a signal took it, 127 when it
   could not be run at all (the shell's convention), and 124 when the
   deadline killed it (what timeout(1) reports). *)
let run_emo (state : state) ~(cwd : string) ~(bounded : bool)
    (args : string list) : int * string =
  let cmd =
    Printf.sprintf "cd %s && exec %s %s 2>&1" (Filename.quote cwd)
      (Filename.quote state.emo_path)
      (String.concat " " (List.map Filename.quote args))
  in
  if not bounded then
    try
      let ic = Unix.open_process_in cmd in
      let output = read_channel ic in
      match Unix.close_process_in ic with
      | Unix.WEXITED code -> (code, output)
      | Unix.WSIGNALED n | Unix.WSTOPPED n -> (128 + n, output)
    with e -> (127, Printexc.to_string e)
  else
    match Emo_tool.run_capture cmd with
    | output, status -> (Emo_tool.exit_code status, output)
    | exception Emo_tool.Timeout { timeout; _ } ->
        ( 124,
          Printf.sprintf
            "the command did not finish within %.0fs and was killed" timeout )
    | exception e -> (127, Printexc.to_string e)

(* ---- Package info --------------------------------------------------- *)

let package_info (state : state) (root : string) : Yojson.Safe.t =
  let manifest_path = Filename.concat root "package.emo" in
  let manifest =
    match Lsp_util.read_file manifest_path with
    | None -> None
    | Some source -> (
        match Emo_pkg.parse_manifest ~file:manifest_path ~source with
        | m -> Some m
        | exception Emo_pkg.Manifest_error _ -> None)
  in
  let lock =
    match
      Emo_pkg.Lockfile.read (Filename.concat root Emo_pkg.Lockfile.filename)
    with
    | Ok entries -> entries
    | Error _ -> []
  in
  let registry =
    Option.map (fun r -> Emo_pkg.Registry.Fs_dir r) state.registry
  in
  let deps =
    match manifest with
    | None -> []
    | Some m ->
        List.map
          (fun (name, version) ->
            let locked =
              match
                List.find_opt (fun e -> e.Emo_pkg.Lockfile.dep = name) lock
              with
              | Some e ->
                  `Assoc
                    [
                      ( "version",
                        `String
                          (Emo_pkg.Version.to_string e.Emo_pkg.Lockfile.version)
                      );
                      ("checksum", `String e.Emo_pkg.Lockfile.checksum);
                    ]
              | None -> `Null
            in
            let available =
              match registry with
              | Some reg ->
                  `List
                    (List.map
                       (fun v -> `String (Emo_pkg.Version.to_string v))
                       (List.rev (Emo_pkg.Registry.versions reg ~name)))
              | None -> `List []
            in
            `Assoc
              [
                ("name", `String name);
                ("required", `String (Emo_pkg.Version.to_string version));
                ("locked", locked);
                ("available", available);
              ])
          m.Emo_pkg.deps
  in
  `Assoc
    [
      ("root", `String root);
      ( "manifest",
        match manifest with
        | None -> `Null
        | Some m ->
            `Assoc
              [
                ("path", `String manifest_path);
                ("name", `String m.Emo_pkg.name);
                ( "version",
                  `String (Emo_pkg.Version.to_string m.Emo_pkg.version) );
                ( "targets",
                  `List (List.map (fun t -> `String t) m.Emo_pkg.targets) );
                ("deps", `List deps);
              ] );
      ( "registry",
        match state.registry with Some r -> `String r | None -> `Null );
    ]

(* ---- Code actions: add a missing dependency ------------------------- *)

(* Find [needle] in [hay], returning its start offset. *)
let find_substring (hay : string) (needle : string) : int option =
  let n = String.length hay and m = String.length needle in
  let rec go i =
    if i + m > n then None
    else if String.sub hay i m = needle then Some i
    else go (i + 1)
  in
  if m = 0 then Some 0 else go 0

(* Where to insert a dependency line, and what text to insert. Prefers
   the `deps {` block; falls back to a fresh block before the closing
   brace. *)
let rec dep_insertion (source : string) (name : string) (version : string) :
    int * string =
  match find_substring source "deps" with
  | Some i -> (
      match String.index_from_opt source i '{' with
      | Some brace ->
          (brace + 1, Printf.sprintf "\n    \"%s\" = \"%s\"" name version)
      | None -> dep_block_insertion source name version)
  | None -> dep_block_insertion source name version

and dep_block_insertion (source : string) (name : string) (version : string) :
    int * string =
  let last_brace = String.rindex_opt source '}' in
  let offset =
    match last_brace with Some i -> i | None -> String.length source
  in
  (offset, Printf.sprintf "\n  deps {\n    \"%s\" = \"%s\"\n  }\n" name version)

let dep_edit (state : state) (root : string) (name : string) :
    Yojson.Safe.t option =
  let manifest_path = Filename.concat root "package.emo" in
  match Lsp_util.read_file manifest_path with
  | None -> None
  | Some source ->
      let version =
        match state.registry with
        | Some endpoint -> (
            let reg = Emo_pkg.Registry.Fs_dir endpoint in
            match List.rev (Emo_pkg.Registry.versions reg ~name) with
            | v :: _ -> Some (Emo_pkg.Version.to_string v)
            | [] -> None)
        | None -> None
      in
      let version = Option.value ~default:"0.1.0" version in
      let offset, insert = dep_insertion source name version in
      let starts = Lsp_util.line_starts source in
      let line, character = Lsp_util.offset_to_position source starts offset in
      Some
        (`Assoc
           [
             ( "changes",
               `Assoc
                 [
                   ( Lsp_util.path_to_uri manifest_path,
                     `List
                       [
                         `Assoc
                           [
                             ( "range",
                               `Assoc
                                 [
                                   ("start", pos line character);
                                   ("end", pos line character);
                                 ] );
                             ("newText", `String insert);
                           ];
                       ] );
                 ] );
           ])

let code_actions (state : state) (file : string) (text : string) :
    Yojson.Safe.t list =
  match root_for_file state file with
  | None -> []
  | Some root ->
      let items, _ = parse file text in
      let deps = manifest_deps root in
      List.filter_map
        (fun (name, _) ->
          if List.mem_assoc name deps then None
          else
            match dep_edit state root name with
            | None -> None
            | Some edit ->
                Some
                  (`Assoc
                     [
                       ( "title",
                         `String
                           (Printf.sprintf "Add `%s` to package.emo deps" name)
                       );
                       ("kind", `String "quickfix");
                       ("edit", edit);
                     ]))
        (imports_of items)

(* ---- Capabilities --------------------------------------------------- *)

let commands =
  [
    "emo.deps.resolve";
    "emo.deps.update";
    "emo.deps.list";
    "emo.package.init";
    "emo.check";
    "emo.build";
    "emo.run";
  ]

let capabilities () : Yojson.Safe.t =
  `Assoc
    [
      ( "textDocumentSync",
        `Assoc
          [
            ("openClose", `Bool true); ("change", `Int 1); ("save", `Bool true);
          ] );
      ( "completionProvider",
        `Assoc
          [
            (* No trigger characters: completion opens only on an explicit
               request, never by typing a dot or a quote. *)
            ("resolveProvider", `Bool false);
          ] );
      ("hoverProvider", `Bool true);
      ("definitionProvider", `Bool true);
      ("documentSymbolProvider", `Bool true);
      ("workspaceSymbolProvider", `Bool true);
      ( "semanticTokensProvider",
        `Assoc
          [
            ( "legend",
              `Assoc
                [
                  ( "tokenTypes",
                    `List
                      (Array.to_list
                         (Array.map (fun s -> `String s) semantic_token_types))
                  );
                  ( "tokenModifiers",
                    `List
                      (Array.to_list
                         (Array.map
                            (fun s -> `String s)
                            semantic_token_modifiers)) );
                ] );
            ("full", `Bool true);
            ("range", `Bool false);
          ] );
      ("codeActionProvider", `Bool true);
      ( "executeCommandProvider",
        `Assoc [ ("commands", `List (List.map (fun c -> `String c) commands)) ]
      );
      ( "workspace",
        `Assoc [ ("workspaceFolders", `Assoc [ ("supported", `Bool true) ]) ] );
    ]

(* The LSP InitializeResult wraps the capabilities; returning them bare is
   a protocol violation clients reject during initialization. *)
let initialize_result () : Yojson.Safe.t =
  `Assoc
    [
      ("capabilities", capabilities ());
      ("serverInfo", `Assoc [ ("name", `String "emo-lsp") ]);
    ]

(* ---- Request handlers ----------------------------------------------- *)

let completion_item_to_json (i : Completion.item) : Yojson.Safe.t =
  `Assoc
    ([
       ("label", `String i.Completion.label);
       ("kind", `Int i.Completion.kind);
       ("detail", `String i.Completion.detail);
       ("sortText", `String i.Completion.sort_text);
     ]
    @ (if i.Completion.insert_text = i.Completion.label then []
       else [ ("insertText", `String i.Completion.insert_text) ])
    @
    match i.Completion.documentation with
    | Some doc ->
        [
          ( "documentation",
            `Assoc [ ("kind", `String "markdown"); ("value", `String doc) ] );
        ]
    | None -> [])

let handle_completion (state : state) (params : Yojson.Safe.t) : Yojson.Safe.t =
  let uri =
    Lsp_util.string_field "uri" (Yojson.Safe.Util.member "textDocument" params)
  in
  let position = Yojson.Safe.Util.member "position" params in
  let line = Lsp_util.int_field "line" position in
  let character = Lsp_util.int_field "character" position in
  match text_and_path uri with
  | None -> `List []
  | Some (text, file) ->
      let starts = Lsp_util.line_starts text in
      let offset = Lsp_util.position_to_offset text starts ~line ~character in
      let ix = index_for_file state file in
      let items, _ = parse file (Completion.completion_source text offset) in
      let registry = state.registry in
      let result =
        Completion.items_for ~ix ~file ~items ~offset ~text ~registry
      in
      let start = Completion.replacement_start text offset in
      let sl, sc = Lsp_util.offset_to_position text starts start in
      let el, ec = Lsp_util.offset_to_position text starts offset in
      let range = `Assoc [ ("start", pos sl sc); ("end", pos el ec) ] in
      `List
        (List.map
           (fun (i : Completion.item) ->
             let json = completion_item_to_json i in
             match json with
             | `Assoc fields ->
                 `Assoc
                   (fields
                   @ [
                       ( "textEdit",
                         `Assoc
                           [
                             ("range", range);
                             ("newText", `String i.Completion.insert_text);
                           ] );
                     ])
             | other -> other)
           result)

(* The declarations under the cursor: a dotted name resolves through its
   receiver first, then as a bare name. A name no declaration carries may
   still name a module — the package a require binds, or a module path —
   and answers with the module's entry file. *)
let symbols_at (ix : Ix.t) (items : Ast.item list) (file : string)
    (text : string) (offset : int) : Ix.symbol list =
  match Resolve.member_symbols_at ix items file text offset with
  | Some syms -> syms
  | None -> (
      match Resolve.identifier_at text offset with
      | None -> []
      | Some (word, wstart, _) -> (
          let parts = String.split_on_char '.' word in
          let word, parts =
            match parts with
            | first :: rest
              when rest <> []
                   && offset <= wstart + String.length first
                   && first <> "self" ->
                (first, [ first ])
            | _ -> (word, parts)
          in
          let found =
            match List.rev parts with
            | last :: rev_recv when rev_recv <> [] -> (
                let recv = List.rev rev_recv in
                let members =
                  Resolve.resolve_receiver ix items file offset recv
                in
                let direct =
                  List.filter (fun (s : Ix.symbol) -> s.Ix.name = last) members
                in
                if direct <> [] then direct
                else
                  (* The language's own method surface: a member the index
                 does not carry, on a receiver whose type is builtin. *)
                  match
                    Lsp_completion.builtin_member_symbol ~items ~text ~offset
                      (String.concat "." recv) last
                  with
                  | Some s -> [ s ]
                  | None -> Resolve.definitions_for_name ix items file word)
            | _ -> Resolve.definitions_for_name ix items file word
          in
          match found with
          | _ :: _ -> found
          | [] -> Option.to_list (Resolve.module_symbol ix word)))

(* The `//` lines directly above a declaration — the buffer's own text
   for a symbol of the hovered file, the file on disk otherwise — as
   prose with the `//` markers stripped. Nothing answers when the line
   above the declaration is not a comment. *)
let doc_comment_of_symbol ~(buffer : string) ~(buffer_file : string)
    (s : Ix.symbol) : string option =
  if s.Ix.file = "" then None
  else
    let source =
      if Lsp_util.normalize_path s.Ix.file = Lsp_util.normalize_path buffer_file
      then Some buffer
      else Lsp_util.read_file s.Ix.file
    in
    match source with
    | None -> None
    | Some source -> (
        let starts = Lsp_util.line_starts source in
        let line, _ =
          Lsp_util.offset_to_position source starts s.Ix.span.Span.start
        in
        let lines = Array.of_list (String.split_on_char '\n' source) in
        let rec collect acc l =
          if l < 0 then acc
          else
            let text = lines.(l) in
            let trimmed = String.trim text in
            if Lsp_util.starts_with ~prefix:"//" trimmed then
              let prose =
                String.trim (String.sub trimmed 2 (String.length trimmed - 2))
              in
              collect (prose :: acc) (l - 1)
            else acc
        in
        match collect [] (line - 1) with
        | [] -> None
        | prose -> Some (String.concat "\n" prose))

(* The hover body: the signature fenced, the defining file beside it,
   the declaration's doc comment under both. A builtin's synthesized
   symbol carries no file and no doc. *)
let hover_value ~(detail : string) ~(file : string option)
    ~(doc : string option) : string =
  let fenced = Printf.sprintf "```emo\n%s\n```" detail in
  let uri =
    match file with
    | Some f -> Some (Printf.sprintf "`%s`" (Lsp_util.path_to_uri f))
    | None -> None
  in
  match (uri, doc) with
  | Some u, Some d -> Printf.sprintf "%s\n\n%s\n\n%s" fenced u d
  | Some u, None -> Printf.sprintf "%s\n\n%s" fenced u
  | None, Some d -> Printf.sprintf "%s\n\n%s" fenced d
  | None, None -> fenced

let hover_reply (value : string) : Yojson.Safe.t =
  `Assoc
    [
      ( "contents",
        `Assoc [ ("kind", `String "markdown"); ("value", `String value) ] );
    ]

let handle_hover (state : state) (params : Yojson.Safe.t) : Yojson.Safe.t =
  let td = Yojson.Safe.Util.member "textDocument" params in
  let uri = Lsp_util.string_field "uri" td in
  let position = Yojson.Safe.Util.member "position" params in
  let line = Lsp_util.int_field "line" position in
  let character = Lsp_util.int_field "character" position in
  match text_and_path uri with
  | None -> `Null
  | Some (text, file) -> (
      let starts = Lsp_util.line_starts text in
      let offset = Lsp_util.position_to_offset text starts ~line ~character in
      let ix = index_for_file state file in
      let items, _ = parse file text in
      match symbols_at ix items file text offset with
      | [] -> (
          (* The reserved surfaces — `Syntax` and the language's own
             builtin functions, capability types, and their methods —
             carry no declaration any index has, so the word under the
             cursor answers from the completion module's tables when the
             index came up empty. *)
          match Completion.builtin_hover_at ~items text offset with
          | Some value -> hover_reply value
          | None -> (
              (* a struct's type parameter, under the cursor inside the struct
                 that declares it *)
              match Completion.type_param_hover_at ~items ~text ~offset with
              | Some value -> hover_reply value
              | None -> (
                  match Lsp_completion.syntax_hover_at text offset with
                  | Some value -> hover_reply value
                  | None -> `Null)))
      | (s : Ix.symbol) :: _ ->
          let doc = doc_comment_of_symbol ~buffer:text ~buffer_file:file s in
          let file = if s.Ix.file = "" then None else Some s.Ix.file in
          hover_reply (hover_value ~detail:s.Ix.detail ~file ~doc))

let handle_definition (state : state) (params : Yojson.Safe.t) : Yojson.Safe.t =
  let td = Yojson.Safe.Util.member "textDocument" params in
  let uri = Lsp_util.string_field "uri" td in
  let position = Yojson.Safe.Util.member "position" params in
  let line = Lsp_util.int_field "line" position in
  let character = Lsp_util.int_field "character" position in
  match text_and_path uri with
  | None -> `List []
  | Some (text, file) ->
      let starts = Lsp_util.line_starts text in
      let offset = Lsp_util.position_to_offset text starts ~line ~character in
      let ix = index_for_file state file in
      let items, _ = parse file text in
      `List
        (List.map location_of_symbol
           (List.filter
              (fun (s : Ix.symbol) -> s.Ix.file <> "")
              (symbols_at ix items file text offset)))

let handle_document_symbols (state : state) (params : Yojson.Safe.t) :
    Yojson.Safe.t =
  let _ = state in
  let uri =
    Lsp_util.string_field "uri" (Yojson.Safe.Util.member "textDocument" params)
  in
  match text_and_path uri with
  | None -> `List []
  | Some (text, file) ->
      let starts = Lsp_util.line_starts text in
      let items, _ = parse file text in
      `List (document_symbols_of_items text starts items)

let handle_workspace_symbols (state : state) (params : Yojson.Safe.t) :
    Yojson.Safe.t =
  let query = String.lowercase_ascii (Lsp_util.string_field "query" params) in
  let roots = match state.root with Some r -> [ r ] | None -> [] in
  let symbols =
    List.concat_map
      (fun root ->
        let ix = Ix.get ?registry:state.registry root in
        if query = "" then ix.Ix.symbols
        else
          List.filter
            (fun (s : Ix.symbol) ->
              Lsp_util.starts_with ~prefix:query
                (String.lowercase_ascii s.Ix.name))
            ix.Ix.symbols)
      roots
  in
  let symbols =
    if query = "" then symbols
    else
      List.filter
        (fun (s : Ix.symbol) ->
          let name = String.lowercase_ascii s.Ix.name in
          let q = query in
          let n = String.length q in
          let rec contains i =
            if i + n > String.length name then false
            else if String.sub name i n = q then true
            else contains (i + 1)
          in
          n = 0 || contains 0)
        symbols
  in
  let symbols = List.filteri (fun i _ -> i < 200) symbols in
  `List
    (List.map
       (fun (s : Ix.symbol) ->
         `Assoc
           [
             ("name", `String s.Ix.name);
             ("kind", `Int (symbol_kind_of_lsp s));
             ("location", location_of_symbol s);
             ( "containerName",
               match s.Ix.container with Some c -> `String c | None -> `Null );
           ])
       symbols)

(* ---- Package commands ----------------------------------------------- *)

let handle_execute_command (state : state) (params : Yojson.Safe.t) :
    Yojson.Safe.t =
  let command = Lsp_util.string_field "command" params in
  let args =
    match Yojson.Safe.Util.member "arguments" params with
    | `List xs ->
        List.filter_map (function `String s -> Some s | _ -> None) xs
    | _ -> []
  in
  let root = Option.value ~default:(Sys.getcwd ()) state.root in
  let result code output =
    `Assoc
      [
        ("ok", `Bool (code = 0)); ("code", `Int code); ("output", `String output);
      ]
  in
  match command with
  | "emo.deps.resolve" ->
      let code, output =
        run_emo state ~cwd:root ~bounded:true [ "deps"; "resolve" ]
      in
      Ix.invalidate ~root ();
      result code output
  | "emo.deps.update" -> (
      match args with
      | name :: _ ->
          let code, output =
            run_emo state ~cwd:root ~bounded:true [ "deps"; "update"; name ]
          in
          Ix.invalidate ~root ();
          result code output
      | [] -> result 1 "emo.deps.update needs a package name")
  | "emo.deps.list" ->
      let code, output =
        run_emo state ~cwd:root ~bounded:true [ "deps"; "list" ]
      in
      result code output
  | "emo.package.init" ->
      let path = Filename.concat root "package.emo" in
      if Lsp_util.file_exists path then result 0 (path ^ " already exists")
      else
        let name =
          match args with
          | n :: _ -> n
          | [] -> "local/" ^ Filename.basename root
        in
        let template =
          Printf.sprintf
            {|package {
  // The package name — this init defaulted it to local/<directory>.
  // A plain name works while the project stays local; publishing
  // (`emo emoji publish`) asks for the owner/name form, e.g. "acme/hello".
  name = "%s"
  // This package's own version: exact major.minor.patch.
  version = "0.1.0"
  // The backends this package runs and builds on. Known targets:
  // "c", "wasm", "riscv64".
  targets = ["c", "wasm"]
  // Optional: system libraries the c target links, as bare names.
  // link = ["sqlite3"]

  // Dependencies — one per line, as  "name" = "exact version".
  // Versions are exact major.minor.patch pins, never ranges. The name
  // is what `import` names in your .emo files, and every one is
  // pinned here: a standard-library short name like "json" (the
  // compiler ships it) and a registry package's owner/name alike. The
  // package binds in code under its short name.
  deps {
    // "json" = "0.1.0"       then:  import "json"       binds `json`
    // "acme/leaf" = "1.0.0"  then:  import "acme/leaf"  binds `leaf`
  }
  // After editing deps: `emo deps add <name> <version>` pins a package
  // and locks it, `emo deps resolve` writes package.lock,
  // `emo deps update <name>` regenerates it after one pin changes, and
  // `emo deps list` shows the locked versions — builds never rewrite
  // the lockfile silently.
}
|}
            name
        in
        Lsp_util.write_file path template;
        result 0 ("created " ^ path)
  | "emo.check" | "emo.build" | "emo.run" -> (
      match args with
      | file :: _ ->
          let sub = String.sub command 4 (String.length command - 4) in
          (* `emo build` no longer defaults its target; the editor's build
             verb keeps the native one it always used. *)
          let argv =
            if String.equal sub "build" then [ sub; file; "-t"; "c" ]
            else [ sub; file ]
          in
          let code, output =
            run_emo state ~cwd:root ~bounded:(sub <> "run") argv
          in
          result code output
      | [] -> result 1 (command ^ " needs a file path"))
  | other -> result 1 ("unknown command: " ^ other)

let handle_package_info (state : state) (params : Yojson.Safe.t) : Yojson.Safe.t
    =
  let root =
    match Lsp_util.string_field "root" params with
    | "" -> Option.value ~default:(Sys.getcwd ()) state.root
    | r -> r
  in
  package_info state root

(* ---- Dispatch ------------------------------------------------------- *)

let handle_request (state : state) ~(id : Yojson.Safe.t) ~(method_ : string)
    (params : Yojson.Safe.t) : unit =
  let reply json = Protocol.respond state.oc ~id json in
  match method_ with
  | "initialize" ->
      let options = Lsp_util.nested_member "initializationOptions" params in
      (match Lsp_util.nested_member "registry" options with
      | `String r -> state.registry <- Some r
      | _ -> ());
      let root =
        match Yojson.Safe.Util.member "rootUri" params with
        | `String uri -> Lsp_util.uri_to_path uri
        | _ -> (
            match Yojson.Safe.Util.member "workspaceFolders" params with
            | `List (first :: _) -> (
                match Yojson.Safe.Util.member "uri" first with
                | `String uri -> Lsp_util.uri_to_path uri
                | _ -> None)
            | _ -> (
                match Yojson.Safe.Util.member "rootPath" params with
                | `String p -> Some p
                | _ -> None))
      in
      state.root <- root;
      (match root with
      | Some dir
        when not (Lsp_util.file_exists (Filename.concat dir "package.emo")) ->
          warning_message state (no_manifest_message dir)
      | _ -> ());
      (* LSP InitializeResult: the capabilities must sit under a
         `capabilities` member, with optional serverInfo alongside. *)
      reply (initialize_result ())
  | "shutdown" ->
      state.shutdown <- true;
      reply `Null
  | "textDocument/completion" -> reply (handle_completion state params)
  | "textDocument/hover" -> reply (handle_hover state params)
  | "textDocument/definition" -> reply (handle_definition state params)
  | "textDocument/documentSymbol" ->
      reply (handle_document_symbols state params)
  | "workspace/symbol" -> reply (handle_workspace_symbols state params)
  | "textDocument/semanticTokens/full" -> (
      let uri =
        Lsp_util.string_field "uri"
          (Yojson.Safe.Util.member "textDocument" params)
      in
      match text_and_path uri with
      | None -> reply (`Assoc [ ("data", `List []) ])
      | Some (text, file) -> reply (semantic_tokens state file text))
  | "textDocument/codeAction" -> (
      let uri =
        Lsp_util.string_field "uri"
          (Yojson.Safe.Util.member "textDocument" params)
      in
      match text_and_path uri with
      | None -> reply (`List [])
      | Some (text, file) -> reply (`List (code_actions state file text)))
  | "workspace/executeCommand" -> reply (handle_execute_command state params)
  | "emo/packageInfo" -> reply (handle_package_info state params)
  | _ ->
      Protocol.respond_error state.oc ~id ~code:(-32601)
        ~message:("method not found: " ^ method_)

let handle_notification (state : state) ~(method_ : string)
    (params : Yojson.Safe.t) : unit =
  match method_ with
  | "initialized" -> log_message state "Emo language server started"
  | "exit" -> if state.shutdown then exit 0 else exit 1
  | "textDocument/didOpen" ->
      let td = Yojson.Safe.Util.member "textDocument" params in
      let uri = Lsp_util.string_field "uri" td in
      let text = Lsp_util.string_field "text" td in
      let version = Lsp_util.int_field "version" td in
      let path = Option.value ~default:"" (path_of_uri uri) in
      ignore (Lsp_document.open_ uri ~path ~version ~text);
      publish_diagnostics state uri path text
  | "textDocument/didChange" -> (
      let td = Yojson.Safe.Util.member "textDocument" params in
      let uri = Lsp_util.string_field "uri" td in
      let version = Lsp_util.int_field "version" td in
      let text =
        match Yojson.Safe.Util.member "contentChanges" params with
        | `List changes -> (
            match List.rev changes with
            | last :: _ -> Lsp_util.string_field "text" last
            | [] -> "")
        | _ -> ""
      in
      match Lsp_document.find uri with
      | Some doc ->
          doc.Lsp_document.text <- text;
          doc.Lsp_document.version <- version;
          publish_diagnostics state uri doc.Lsp_document.path text
      | None ->
          publish_diagnostics state uri
            (Option.value ~default:"" (path_of_uri uri))
            text)
  | "textDocument/didSave" -> (
      let uri =
        Lsp_util.string_field "uri"
          (Yojson.Safe.Util.member "textDocument" params)
      in
      match Lsp_document.find uri with
      | Some doc ->
          (match root_for_file state doc.Lsp_document.path with
          | Some root -> Ix.invalidate ~root ()
          | None -> ());
          publish_diagnostics state uri doc.Lsp_document.path
            doc.Lsp_document.text
      | None -> ())
  | "textDocument/didClose" ->
      let uri =
        Lsp_util.string_field "uri"
          (Yojson.Safe.Util.member "textDocument" params)
      in
      Lsp_document.close uri;
      Protocol.notify state.oc ~method_:"textDocument/publishDiagnostics"
        (`Assoc [ ("uri", `String uri); ("diagnostics", `List []) ])
  | "workspace/didChangeConfiguration" -> (
      let settings = Lsp_util.nested_member "settings" params in
      let emo = Lsp_util.nested_member "emo" settings in
      match Lsp_util.nested_member "registry" emo with
      | `String r -> state.registry <- Some r
      | _ -> ())
  | "$/cancelRequest" | "workspace/didChangeWatchedFiles" -> ()
  | _ -> ()

(* ---- Main loop ------------------------------------------------------ *)

let default_emo_path () =
  match Sys.getenv_opt "EMO_BIN" with Some p when p <> "" -> p | _ -> "emo"

let main () : unit =
  set_binary_mode_in stdin true;
  set_binary_mode_out stdout true;
  let state =
    {
      oc = stdout;
      root = None;
      registry =
        (match Sys.getenv_opt "EMO_REGISTRY" with
        | Some r when r <> "" -> Some r
        | _ -> None);
      emo_path = default_emo_path ();
      shutdown = false;
      untold_dirs = [];
    }
  in
  let rec loop () =
    match Protocol.read stdin with
    | None -> ()
    | Some (Protocol.Request { id; method_; params }) ->
        (try handle_request state ~id ~method_ params
         with e ->
           Protocol.respond_error state.oc ~id ~code:(-32603)
             ~message:(Printexc.to_string e));
        loop ()
    | Some (Protocol.Notification { method_; params }) ->
        (try handle_notification state ~method_ params with _ -> ());
        loop ()
  in
  loop ()
