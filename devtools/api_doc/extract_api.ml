module Ast = Emo_ast
module Check = Emo_check
module Pkg = Emo_pkg

let read_file path =
  let ic = open_in_bin path in
  Fun.protect
    ~finally:(fun () -> close_in_noerr ic)
    (fun () -> really_input_string ic (in_channel_length ic))

let is_dir path = Sys.file_exists path && Sys.is_directory path

let list_dir path =
  Sys.readdir path |> Array.to_list
  |> List.filter (fun name -> name <> "" && name.[0] <> '.' && name <> "_build")
  |> List.sort String.compare

let str s = `String s
let str_list xs = `List (List.map str xs)
let type_str (t : Check.t) = Check.to_string t

type pkg_info = {
  short : string;
  manifest : Pkg.manifest;
  dir : string;
  version : string;
}

type unit_info = {
  pkg : pkg_info;
  section : string;
  file : string;
  rel_dirs : string list;
  module_path : string list;
  is_root : bool;
  in_units : bool;
  public : bool;
  source : string;
  lines : string array;
  items : Ast.item list;
  parse_diags : Emo_support.Diagnostic.t list;
}

let short_name name =
  match String.index_opt name '/' with
  | None -> name
  | Some i -> String.sub name (i + 1) (String.length name - i - 1)

let test_or_example rel_dirs stem =
  List.exists (fun d -> d = "test" || d = "examples" || d = "testdata") rel_dirs
  || stem = "test"
  ||
  let n = String.length stem in
  n > 5 && String.sub stem (n - 5) 5 = "_test"

let walk_package_files ?(project_mode = false) root short =
  let body_stem =
    if Sys.file_exists (Filename.concat root "main.emo") then "main" else short
  in
  let rec walk rel_dirs fs_dir =
    list_dir fs_dir
    |> List.fold_left
         (fun acc name ->
           let fs_path = Filename.concat fs_dir name in
           if is_dir fs_path then
             if Sys.file_exists (Filename.concat fs_path "package.emo") then acc
             else walk (rel_dirs @ [ name ]) fs_path @ acc
           else if Filename.check_suffix name ".emo" && name <> "package.emo"
           then
             let stem = Filename.remove_extension name in
             if project_mode && test_or_example rel_dirs stem then acc
             else
               let is_root = rel_dirs = [] && stem = body_stem in
               let module_path =
                 if is_root then [ short ] else short :: (rel_dirs @ [ stem ])
               in
               let internal = List.exists (String.equal "internal") rel_dirs in
               let in_units =
                 project_mode || short <> "wasm" || is_root || internal
               in
               let public =
                 (not internal) && (project_mode || short <> "wasm" || is_root)
               in
               (fs_path, rel_dirs, module_path, is_root, in_units, public)
               :: acc
           else acc)
         []
    |> List.sort (fun (a, _, _, _, _, _) (b, _, _, _, _, _) ->
        String.compare a b)
  in
  walk [] root

let walk_root_project_files root =
  let rec walk rel_dirs fs_dir =
    list_dir fs_dir
    |> List.fold_left
         (fun acc name ->
           let fs_path = Filename.concat fs_dir name in
           if is_dir fs_path then
             if Sys.file_exists (Filename.concat fs_path "package.emo") then acc
             else walk (rel_dirs @ [ name ]) fs_path @ acc
           else if Filename.check_suffix name ".emo" && name <> "package.emo"
           then
             let stem = Filename.remove_extension name in
             if test_or_example rel_dirs stem then acc
             else
               let module_path =
                 if rel_dirs = [] && stem = "main" then [ "main" ]
                 else rel_dirs @ [ stem ]
               in
               let is_root = rel_dirs = [] && stem = "main" in
               let internal = List.exists (String.equal "internal") rel_dirs in
               (fs_path, rel_dirs, module_path, is_root, true, not internal)
               :: acc
           else acc)
         []
    |> List.sort (fun (a, _, _, _, _, _) (b, _, _, _, _, _) ->
        String.compare a b)
  in
  walk [] root

let discover_packages registry_root =
  let candidates =
    list_dir registry_root
    |> List.filter (fun name -> is_dir (Filename.concat registry_root name))
    |> List.fold_left
         (fun acc name ->
           let pkg_dir = Filename.concat registry_root name in
           list_dir pkg_dir
           |> List.fold_left
                (fun acc2 ver ->
                  let ver_dir = Filename.concat pkg_dir ver in
                  let manifest_path = Filename.concat ver_dir "package.emo" in
                  if is_dir ver_dir && Sys.file_exists manifest_path then
                    let m =
                      Pkg.parse_manifest ~file:manifest_path
                        ~source:(read_file manifest_path)
                    in
                    let info =
                      {
                        short = short_name m.Pkg.name;
                        manifest = m;
                        dir = ver_dir;
                        version = Pkg.Version.to_string m.Pkg.version;
                      }
                    in
                    info :: acc2
                  else acc2)
                acc)
         []
  in
  let latest =
    List.fold_left
      (fun acc p ->
        match List.find_opt (fun q -> q.short = p.short) acc with
        | None -> p :: acc
        | Some old ->
            if Pkg.Version.compare p.manifest.version old.manifest.version > 0
            then p :: List.filter (fun q -> q.short <> p.short) acc
            else acc)
      [] candidates
  in
  List.sort (fun a b -> String.compare a.short b.short) latest

let load_units pkgs =
  List.concat_map
    (fun pkg ->
      walk_package_files pkg.dir pkg.short
      |> List.map
           (fun (file, rel_dirs, module_path, is_root, in_units, public) ->
             let source = read_file file in
             let items, parse_diags =
               Emo_parser.parse_program_with_diagnostics ~file ~source
             in
             {
               pkg;
               section = pkg.short;
               file;
               rel_dirs;
               module_path;
               is_root;
               in_units;
               public;
               source;
               lines = Array.of_list (String.split_on_char '\n' source);
               items;
               parse_diags;
             }))
    pkgs

let trim_comment_line line =
  let s = String.trim line in
  if String.starts_with ~prefix:"//" s then
    let rest = String.sub s 2 (String.length s - 2) in
    let rest =
      if String.starts_with ~prefix:"/" rest then
        String.sub rest 1 (String.length rest - 1)
      else rest
    in
    String.trim rest
  else ""

let is_directive_line line =
  let s = trim_comment_line line in
  String.starts_with ~prefix:"#" s || String.starts_with ~prefix:"@" s

let join_doc lines =
  let text = String.concat "\n" lines |> String.trim in
  if text = "" then `Null else str text

let doc_before (lines : string array) line =
  let rec contiguous j acc =
    if j < 0 then acc
    else
      let raw = lines.(j) in
      let s = String.trim raw in
      if is_directive_line raw then contiguous (j - 1) acc
      else if String.starts_with ~prefix:"//" s then
        contiguous (j - 1) (trim_comment_line raw :: acc)
      else acc
  in
  match contiguous (line - 2) [] with [] -> `Null | ls -> join_doc ls

let first_item_line items =
  match items with [] -> 1 | (i : Ast.item) :: _ -> i.item_span.line

let file_overview (lines : string array) (first_item_line : int) =
  let limit = min (Array.length lines) (max 60 (first_item_line + 2)) in
  let rec first_block i =
    if i >= limit then []
    else
      let s = String.trim lines.(i) in
      if String.starts_with ~prefix:"//" s && not (is_directive_line lines.(i))
      then (
        let j = ref i in
        let acc = ref [] in
        while
          !j < limit
          &&
          let l = String.trim lines.(!j) in
          String.starts_with ~prefix:"//" l
          && not (is_directive_line lines.(!j))
        do
          acc := trim_comment_line lines.(!j) :: !acc;
          incr j
        done;
        List.rev !acc)
      else if s = "" || String.starts_with ~prefix:"import " s then
        first_block (i + 1)
      else []
  in
  match first_block 0 with [] -> `Null | ls -> join_doc ls

let inline_comment (lines : string array) line_no =
  if line_no < 1 || line_no > Array.length lines then `Null
  else
    let s = lines.(line_no - 1) in
    let n = String.length s in
    let rec scan i quote =
      if i >= n - 1 then None
      else
        let c = s.[i] in
        match quote with
        | Some q ->
            if c = '\\' then scan (i + 2) quote
            else if c = q then scan (i + 1) None
            else scan (i + 1) quote
        | None ->
            if c = '"' || c = '`' || c = '\'' then scan (i + 1) (Some c)
            else if c = '/' && s.[i + 1] = '/' then Some (i + 2)
            else scan (i + 1) None
    in
    match scan 0 None with
    | None -> `Null
    | Some pos ->
        let text = String.trim (String.sub s pos (n - pos)) in
        if text = "" then `Null else str text

let is_macro_item (item : Ast.item) =
  List.exists
    (fun (d : Ast.directive) ->
      match d.directive_desc with Ast.Role_macro -> true | _ -> false)
    item.Ast.directives

let param_json (name, (t : Check.t)) =
  `Assoc [ ("name", str name); ("type", str (type_str t)) ]

let params_json ps = `List (List.map param_json ps)

let result_tuple_json (ret : Check.t) =
  match ret with
  | Check.TupleType (Check.EnumType "R" :: rest) ->
      `List (List.map (fun t -> str (type_str t)) rest)
  | _ -> `Null

let signature_text name ps ret =
  let args =
    String.concat ", " (List.map (fun (n, t) -> n ^ " " ^ type_str t) ps)
  in
  let ret_s = if ret = Check.Void then "" else " " ^ type_str ret in
  Printf.sprintf "def %s(%s)%s" name args ret_s

let source_slice source (sp : Emo_support.Span.t) max_len =
  if sp.start >= 0 && sp.stop >= sp.start && sp.stop <= String.length source
  then
    let raw = String.sub source sp.start (sp.stop - sp.start) in
    if String.length raw <= max_len then Some (String.trim raw) else None
  else None

let rec callee_path (e : Ast.expr) =
  match e.Ast.desc with
  | Ast.Ident n -> Some n
  | Ast.Member (inner, n) ->
      Option.map (fun p -> p ^ "." ^ n) (callee_path inner)
  | _ -> None

let rec stmt_end_offset (s : Ast.stmt) =
  match s.Ast.stmt_desc with
  | Ast.Return (Some e) | Ast.Expr_stmt e | Ast.Raise e -> e.Ast.span.stop
  | Ast.Binding { init; _ } | Ast.Assign { value = init; _ } ->
      init.Ast.span.stop
  | _ -> s.Ast.stmt_span.stop

let body_info source (body : Ast.stmt list) =
  let preview =
    match body with
    | first :: _ ->
        let last = List.hd (List.rev body) in
        let start = first.Ast.stmt_span.start and stop = stmt_end_offset last in
        if start >= 0 && stop >= start && stop <= String.length source then
          let raw = String.sub source start (stop - start) |> String.trim in
          if String.length raw <= 360 then Some raw else None
        else None
    | [] -> None
  in
  let delegate =
    match body with
    | [ { Ast.stmt_desc = Ast.Return (Some expr); _ } ]
    | [ { Ast.stmt_desc = Ast.Expr_stmt expr; _ } ] -> (
        match expr.Ast.desc with
        | Ast.Call (callee, _) -> (
            match callee_path callee with
            | Some name -> Some (name, source_slice source expr.Ast.span 200)
            | None -> None)
        | _ -> None)
    | _ -> None
  in
  (delegate, preview)

let fun_json ?(source = "") ?(body = []) ~name ~qualified ~ps ~ret ~doc ~line
    ~kind ~is_macro () =
  let delegate, preview = body_info source body in
  let delegate_name, delegate_expr =
    match delegate with
    | Some (n, e) -> (str n, match e with Some x -> str x | None -> `Null)
    | None -> (`Null, `Null)
  in
  `Assoc
    [
      ("kind", str kind);
      ("name", str name);
      ("qualified", str qualified);
      ("params", params_json ps);
      ("return_type", str (type_str ret));
      ("result_tuple", result_tuple_json ret);
      ("signature", str (signature_text name ps ret));
      ("doc", doc);
      ("delegate", delegate_name);
      ("delegate_expr", delegate_expr);
      ("body_preview", match preview with Some x -> str x | None -> `Null);
      ("line", `Int line);
      ("is_macro", `Bool is_macro);
    ]

let method_json ~source ~type_q (m : Ast.fun_def) (mi : Check.method_info) doc =
  let q = type_q ^ "." ^ m.Ast.def_name in
  fun_json ~source ~body:m.Ast.def_body ~name:m.Ast.def_name ~qualified:q
    ~ps:mi.Check.mparams ~ret:mi.mret ~doc ~line:m.def_span.line ~kind:"method"
    ~is_macro:false ()

let find_field_assign name stmts =
  let rec find_stmt (s : Ast.stmt) =
    let open Ast in
    match s.stmt_desc with
    | Assign
        {
          target = { desc = Member ({ desc = Self; _ }, n); _ } as target;
          value;
          _;
        }
      when n = name ->
        Some (s, target, value)
    | If { then_body; else_body; _ } -> (
        match List.find_map find_stmt then_body with
        | Some _ as r -> r
        | None -> Option.bind else_body (List.find_map find_stmt))
    | While { body; _ } | For { body; _ } -> List.find_map find_stmt body
    | Case { branches; _ } | Receive branches ->
        List.find_map
          (fun (b : branch) -> List.find_map find_stmt b.body)
          branches
    | _ -> None
  in
  List.find_map find_stmt stmts

let type_of_expr (types : (string * int * int, Check.t) Hashtbl.t)
    (e : Ast.expr) =
  let sp = e.Ast.span in
  Hashtbl.find_opt types (sp.file, sp.start, sp.stop)

let field_json ~types ~program ~q (lines : string array) init (f : Ast.field) =
  let default_type =
    match Hashtbl.find_opt program.Check.pfield_types (q, f.Ast.field_name) with
    | Some t -> t
    | None -> Check.Unknown
  in
  let typ = ref default_type in
  let doc = ref `Null in
  let line = ref f.Ast.field_span.line in
  (match init with
  | Some init_def -> (
      match find_field_assign f.Ast.field_name init_def.Ast.def_body with
      | Some (stmt, target, value) -> (
          line := stmt.Ast.stmt_span.line;
          (match type_of_expr types target with
          | Some t when t <> Check.Unknown -> typ := t
          | _ -> (
              match type_of_expr types value with
              | Some t -> typ := t
              | None -> ()));
          match doc_before lines stmt.Ast.stmt_span.line with
          | `Null -> doc := inline_comment lines stmt.Ast.stmt_span.line
          | x -> doc := x)
      | None -> ())
  | None -> ());
  `Assoc
    [
      ("name", str f.Ast.field_name);
      ("type", str (type_str !typ));
      ("doc", !doc);
      ("line", `Int !line);
    ]

let aggregate_json ~kind ~q ~type_params ~span ~lines ~source ~init ~methods
    ~fields ~program ~types =
  let info =
    match kind with
    | "struct" -> Hashtbl.find_opt program.Check.pstructs q
    | _ -> Hashtbl.find_opt program.Check.pclasses q
  in
  let info =
    match info with
    | Some i -> i
    | None -> failwith ("missing checker type info for " ^ q)
  in
  let constructor =
    match init with
    | Some init_def ->
        `Assoc
          [
            ( "params",
              params_json (Option.value info.Check.cinit_params ~default:[]) );
            ("has_init", `Bool true);
            ("doc", doc_before lines init_def.Ast.def_span.line);
            ("line", `Int init_def.Ast.def_span.line);
          ]
    | None ->
        `Assoc
          [
            ("params", `List []);
            ("has_init", `Bool false);
            ("doc", `Null);
            ("line", `Int span.Emo_support.Span.line);
          ]
  in
  let methods_json =
    `List
      (List.map
         (fun (m : Ast.fun_def) ->
           match List.assoc_opt m.Ast.def_name info.Check.cmethods with
           | Some mi ->
               method_json ~source ~type_q:q m mi
                 (doc_before lines m.Ast.def_span.line)
           | None -> failwith ("missing method info " ^ q ^ "." ^ m.def_name))
         methods)
  in
  let fields_json =
    `List (List.map (field_json ~types ~program ~q lines init) fields)
  in
  `Assoc
    [
      ("kind", str kind);
      ("name", `String (List.hd (List.rev (String.split_on_char '.' q))));
      ("qualified", str q);
      ("type_params", str_list type_params);
      ("doc", doc_before lines span.Emo_support.Span.line);
      ("line", `Int span.line);
      ("constructor", constructor);
      ("fields", fields_json);
      ("methods", methods_json);
    ]

let interface_json ~q (i : Ast.interface_def) ~program ~lines =
  let sigs =
    match Hashtbl.find_opt program.Check.pinterfaces q with
    | Some s -> s
    | None -> failwith ("missing interface info for " ^ q)
  in
  let methods =
    `List
      (List.map
         (fun (s : Ast.method_sig) ->
           match
             List.find_opt (fun (n, _, _) -> String.equal n s.Ast.sig_name) sigs
           with
           | Some (_, ps, ret) ->
               fun_json ~name:s.sig_name
                 ~qualified:(q ^ "." ^ s.Ast.sig_name)
                 ~ps ~ret
                 ~doc:(doc_before lines s.Ast.sig_span.line)
                 ~line:s.Ast.sig_span.line ~kind:"method" ~is_macro:false ()
           | None ->
               failwith ("missing interface method " ^ q ^ "." ^ s.sig_name))
         i.Ast.interface_methods)
  in
  `Assoc
    [
      ("kind", str "interface");
      ("name", str i.Ast.interface_name);
      ("qualified", str q);
      ("type_params", `List []);
      ("doc", doc_before lines i.Ast.interface_span.line);
      ("line", `Int i.Ast.interface_span.line);
      ("methods", methods);
    ]

let enum_json ~q (lines : string array) (e : Ast.enum_def) =
  let members =
    `List
      (List.map
         (fun (m : Ast.member) ->
           `Assoc
             [ ("name", str m.member_name); ("line", `Int m.member_span.line) ])
         e.Ast.enum_members)
  in
  `Assoc
    [
      ("kind", str "enum");
      ("name", str e.Ast.enum_name);
      ("qualified", str q);
      ("doc", doc_before lines e.Ast.enum_span.line);
      ("line", `Int e.Ast.enum_span.line);
      ("members", members);
    ]

let group_json ~program ~lines ~source (g : Ast.emo_group) =
  let ginfo = Hashtbl.find_opt program.Check.pgroups g.Ast.group_name in
  let defs = match ginfo with Some (ds, _) -> ds | None -> [] in
  let consts = match ginfo with Some (_, cs) -> cs | None -> [] in
  let defs_json =
    `List
      (List.map
         (fun (d : Ast.fun_def) ->
           match
             List.find_opt (fun (n, _, _) -> String.equal n d.Ast.def_name) defs
           with
           | Some (_, ps, ret) ->
               fun_json ~source ~body:d.Ast.def_body ~name:d.Ast.def_name
                 ~qualified:(g.Ast.group_name ^ "." ^ d.Ast.def_name)
                 ~ps ~ret
                 ~doc:(doc_before lines d.Ast.def_span.line)
                 ~line:d.Ast.def_span.line ~kind:"def" ~is_macro:false ()
           | None ->
               failwith
                 ("missing group def " ^ g.Ast.group_name ^ "." ^ d.def_name))
         g.Ast.group_defs)
  in
  let consts_json =
    `List
      (List.map
         (fun (_, name, _, _) ->
           let t = List.assoc_opt name consts in
           `Assoc
             [
               ("name", str name);
               ( "type",
                 str (match t with Some t -> type_str t | None -> "Unknown") );
             ])
         g.Ast.group_consts)
  in
  `Assoc
    [
      ("name", str g.Ast.group_name);
      ("doc", doc_before lines g.Ast.group_span.line);
      ("line", `Int g.Ast.group_span.line);
      ("functions", defs_json);
      ("constants", consts_json);
    ]

let constant_json ~source ~types ~program ~module_path ~lines (s : Ast.stmt) =
  match s.Ast.stmt_desc with
  | Ast.Binding
      {
        mutable_;
        pattern = { pattern_desc = Ast.Pattern_binding name; _ };
        annotation;
        init;
      } ->
      let t =
        match type_of_expr types init with
        | Some t -> t
        | None -> (
            match
              Hashtbl.find_opt program.Check.pvalues (module_path, name)
            with
            | Some t -> t
            | None -> Check.Unknown)
      in
      if t = Check.Unknown && annotation = None then None
      else
        let sp = init.Ast.span in
        let value =
          if
            sp.Emo_support.Span.start >= 0
            && sp.stop >= sp.start
            && sp.stop <= String.length source
          then
            let raw = String.sub source sp.start (sp.stop - sp.start) in
            if String.length raw <= 120 && not (String.contains raw '\n') then
              `String raw
            else `Null
          else `Null
        in
        Some
          (`Assoc
             [
               ("name", str name);
               ("qualified", str (String.concat "." module_path ^ "." ^ name));
               ("type", str (type_str t));
               ("mutable", `Bool mutable_);
               ("doc", doc_before lines s.Ast.stmt_span.line);
               ("line", `Int s.Ast.stmt_span.line);
               ("value", value);
             ])
  | _ -> None

let pdef_sig ~program ~path ~name =
  match Hashtbl.find_opt program.Check.pdefs (path, name) with
  | Some (Check.FuncType (ps, ret)) -> (ps, ret)
  | _ ->
      failwith
        ("missing def signature for " ^ String.concat "." path ^ "." ^ name)

let module_json ~program ~types (u : unit_info) =
  let functions = ref [] in
  let constants = ref [] in
  let structs = ref [] in
  let classes = ref [] in
  let interfaces = ref [] in
  let enums = ref [] in
  let groups = ref [] in
  List.iter
    (fun (item : Ast.item) ->
      match item.Ast.item_desc with
      | Ast.Item_def d ->
          let ps, ret =
            pdef_sig ~program ~path:u.module_path ~name:d.Ast.def_name
          in
          functions :=
            fun_json ~source:u.source ~body:d.Ast.def_body ~name:d.def_name
              ~qualified:(String.concat "." u.module_path ^ "." ^ d.def_name)
              ~ps ~ret
              ~doc:(doc_before u.lines d.Ast.def_span.line)
              ~line:d.def_span.line ~kind:"def" ~is_macro:(is_macro_item item)
              ()
            :: !functions
      | Ast.Item_foreign f ->
          let ps, ret =
            pdef_sig ~program ~path:u.module_path ~name:f.Ast.foreign_name
          in
          functions :=
            fun_json ~name:f.foreign_name
              ~qualified:(String.concat "." u.module_path ^ "." ^ f.foreign_name)
              ~ps ~ret
              ~doc:(doc_before u.lines f.foreign_span.line)
              ~line:f.foreign_span.line ~kind:"foreign" ~is_macro:false ()
            :: !functions
      | Ast.Item_struct s ->
          let q = String.concat "." (u.module_path @ [ s.Ast.struct_name ]) in
          structs :=
            aggregate_json ~kind:"struct" ~q ~type_params:s.struct_type_params
              ~span:s.struct_span ~lines:u.lines ~source:u.source
              ~init:s.struct_init ~methods:s.struct_methods
              ~fields:s.struct_fields ~program ~types
            :: !structs
      | Ast.Item_class c ->
          let q = String.concat "." (u.module_path @ [ c.Ast.class_name ]) in
          classes :=
            aggregate_json ~kind:"class" ~q ~type_params:c.class_type_params
              ~span:c.class_span ~lines:u.lines ~source:u.source
              ~init:c.class_init ~methods:c.class_methods ~fields:c.class_fields
              ~program ~types
            :: !classes
      | Ast.Item_interface i ->
          let q =
            String.concat "." (u.module_path @ [ i.Ast.interface_name ])
          in
          interfaces :=
            interface_json ~q i ~program ~lines:u.lines :: !interfaces
      | Ast.Item_enum e ->
          let q = String.concat "." (u.module_path @ [ e.Ast.enum_name ]) in
          enums := enum_json ~q u.lines e :: !enums
      | Ast.Item_emo_group g ->
          groups :=
            group_json ~program ~lines:u.lines ~source:u.source g :: !groups
      | Ast.Item_stmt s -> (
          match
            constant_json ~source:u.source ~types ~program
              ~module_path:u.module_path ~lines:u.lines s
          with
          | Some c -> constants := c :: !constants
          | None -> ())
      | Ast.Item_import _ -> ())
    u.items;
  let dotted = String.concat "." u.module_path in
  `Assoc
    [
      ("path", str dotted);
      ("is_root", `Bool u.is_root);
      ("file", str u.file);
      ("doc", file_overview u.lines (first_item_line u.items));
      ("functions", `List (List.rev !functions));
      ("constants", `List (List.rev !constants));
      ("structs", `List (List.rev !structs));
      ("classes", `List (List.rev !classes));
      ("interfaces", `List (List.rev !interfaces));
      ("enums", `List (List.rev !enums));
      ("groups", `List (List.rev !groups));
    ]

let binding_json (name, (v : Check.var_info)) =
  match v.Check.vtype with
  | Check.FuncType (ps, ret) ->
      `Assoc
        [
          ("name", str name);
          ("params", params_json ps);
          ("return_type", str (type_str ret));
          ("result_tuple", result_tuple_json ret);
        ]
  | _ -> failwith ("non-function binding for " ^ name)

let builtin_fn_json (name, ps, ret) =
  `Assoc
    [
      ("name", str name);
      ("params", params_json ps);
      ("return_type", str (type_str ret));
      ("result_tuple", result_tuple_json ret);
    ]

let diag_json (d : Emo_support.Diagnostic.t) =
  let open Emo_support in
  `Assoc
    [
      ("severity", str (Severity.to_string d.severity));
      ("code", match d.code with Some c -> str c | None -> `Null);
      ("message", str d.message);
      ("file", str d.span.file);
      ("line", `Int d.span.line);
    ]

let run_registry registry_root =
  let pkgs = discover_packages registry_root in
  let all_units = load_units pkgs in
  let unit_list = List.filter (fun (u : unit_info) -> u.in_units) all_units in
  let units =
    List.map (fun (u : unit_info) -> (u.module_path, u.items)) unit_list
  in
  let module_paths = List.map (fun (p, _) -> p) units in
  let packages = List.map (fun (p : pkg_info) -> [ p.short ]) pkgs in
  let package_deps =
    List.map
      (fun (p : pkg_info) -> ([ p.short ], List.map fst p.manifest.Pkg.deps))
      pkgs
  in
  let aliases =
    List.filter_map
      (fun (p : pkg_info) ->
        if Sys.file_exists (Filename.concat p.dir "main.emo") then
          Some ([ p.short; "main" ], [ p.short ])
        else None)
      pkgs
  in
  let module_paths = module_paths @ List.map (fun (p, _) -> p) aliases in
  let program, pre_diags =
    Check.preregister_types ~packages ~package_deps ~aliases ~units
  in
  let types_by_file = Hashtbl.create 256 in
  let check_diags = ref [] in
  List.iter
    (fun (u : unit_info) ->
      let target =
        if List.mem "c" u.pkg.manifest.Pkg.targets then "c"
        else List.hd u.pkg.manifest.Pkg.targets
      in
      let diags, _, _, types =
        Check.check_module_typed ~modules:module_paths ~packages ~package_deps
          ~aliases ~current:u.module_path ~program ~target u.items
      in
      Hashtbl.replace types_by_file u.file types;
      check_diags := List.rev_append diags !check_diags)
    unit_list;
  let all_diags =
    List.concat_map (fun (u : unit_info) -> u.parse_diags) all_units
    @ pre_diags @ List.rev !check_diags
  in
  let errors =
    List.filter
      (fun (d : Emo_support.Diagnostic.t) ->
        d.severity = Emo_support.Severity.Error)
      all_diags
  in
  let modules_json_for pkg =
    let public_units =
      List.filter
        (fun (u : unit_info) -> u.pkg.short = pkg.short && u.public)
        all_units
    in
    `List
      (List.map
         (fun u ->
           let types =
             match Hashtbl.find_opt types_by_file u.file with
             | Some t -> t
             | None -> Hashtbl.create 1
           in
           module_json ~program ~types u)
         public_units)
  in
  let package_json pkg =
    let m = pkg.manifest in
    `Assoc
      [
        ("name", str pkg.short);
        ("version", str pkg.version);
        ("targets", str_list m.Pkg.targets);
        ("deps", str_list (List.map fst m.Pkg.deps));
        ("link", str_list m.Pkg.link);
        ("pkg_config", str_list m.Pkg.pkg_config);
        ("frameworks", str_list m.Pkg.frameworks);
        ("dir", str pkg.dir);
        ( "doc",
          match
            List.find_opt
              (fun (u : unit_info) -> u.pkg.short = pkg.short && u.is_root)
              all_units
          with
          | Some r -> file_overview r.lines (first_item_line r.items)
          | None -> `Null );
        ("modules", modules_json_for pkg);
      ]
  in
  let out =
    `Assoc
      [
        ("packages", `List (List.map package_json pkgs));
        ( "builtin_functions",
          `List (List.map builtin_fn_json Check.builtin_functions) );
        ( "raw_memory_builtins",
          `List (List.map binding_json Check.raw_mem_bindings) );
        ( "gc_heap_builtins",
          `List (List.map binding_json Check.gc_heap_bindings) );
        ( "runtime_doors",
          `List (List.map binding_json Check.runtime_impl_bindings) );
        ("errors", `List (List.map diag_json errors));
      ]
  in
  Yojson.Safe.pretty_to_channel stdout out;
  output_char stdout '\n'

let json_string_list j =
  match j with `List xs -> List.map Yojson.Safe.Util.to_string xs | _ -> []

let load_plan_mount section_fallback (j : Yojson.Safe.t) =
  let open Yojson.Safe.Util in
  let dir = j |> member "dir" |> to_string in
  let short = j |> member "short" |> to_string in
  let manifest_path = Filename.concat dir "package.emo" in
  let m =
    Pkg.parse_manifest ~file:manifest_path ~source:(read_file manifest_path)
  in
  let pkg =
    { short; manifest = m; dir; version = Pkg.Version.to_string m.Pkg.version }
  in
  let root_project = j |> member "root_project" |> to_bool in
  let public_section = j |> member "public_section" |> to_bool in
  let section =
    match j |> member "section" with `String s -> s | _ -> section_fallback
  in
  let files =
    if root_project then walk_root_project_files dir
    else walk_package_files ~project_mode:true dir short
  in
  let units =
    List.map
      (fun (file, rel_dirs, module_path, is_root, in_units, public) ->
        let source = read_file file in
        let items, parse_diags =
          Emo_parser.parse_program_with_diagnostics ~file ~source
        in
        {
          pkg;
          section;
          file;
          rel_dirs;
          module_path;
          is_root;
          in_units;
          public = public && public_section;
          source;
          lines = Array.of_list (String.split_on_char '\n' source);
          items;
          parse_diags;
        })
      files
  in
  let alias =
    if (not root_project) && Sys.file_exists (Filename.concat dir "main.emo")
    then Some ([ short; "main" ], [ short ])
    else None
  in
  (units, alias)

let dedup_units units =
  let seen = Hashtbl.create 256 in
  List.filter
    (fun (u : unit_info) ->
      if Hashtbl.mem seen u.file then false
      else (
        Hashtbl.replace seen u.file ();
        true))
    units

let dedup_errors diags =
  let seen = Hashtbl.create 128 in
  List.filter
    (fun (d : Emo_support.Diagnostic.t) ->
      let key =
        Printf.sprintf "%s\x00%s\x00%d\x00%s"
          (match d.code with Some c -> c | None -> "")
          d.span.file d.span.line d.message
      in
      if Hashtbl.mem seen key then false
      else (
        Hashtbl.replace seen key ();
        true))
    diags

let run_plan plan_path =
  let plan_json = Yojson.Safe.from_string (read_file plan_path) in
  let open Yojson.Safe.Util in
  let projects =
    plan_json |> member "clusters" |> to_list
    |> List.map (fun (c : Yojson.Safe.t) ->
        let id = c |> member "id" |> to_string in
        let mount_results =
          c |> member "mounts" |> to_list |> List.map (load_plan_mount "")
        in
        let all_units = dedup_units (List.concat_map fst mount_results) in
        let unit_list =
          List.filter (fun (u : unit_info) -> u.in_units) all_units
        in
        let units =
          List.map (fun (u : unit_info) -> (u.module_path, u.items)) unit_list
        in
        let aliases = List.filter_map snd mount_results in
        let module_paths =
          List.sort_uniq compare
            (List.map (fun (u : unit_info) -> u.module_path) unit_list
            @ List.map fst aliases)
        in
        let packages =
          c |> member "packages" |> to_list |> List.map json_string_list
        in
        let package_deps =
          c |> member "package_deps" |> to_list
          |> List.map (fun (p : Yojson.Safe.t) ->
              ( p |> member "path" |> json_string_list,
                p |> member "deps" |> json_string_list ))
        in
        let program, pre_diags =
          Check.preregister_types ~packages ~package_deps ~aliases ~units
        in
        let types_by_file = Hashtbl.create 256 in
        let check_diags = ref [] in
        List.iter
          (fun (u : unit_info) ->
            let targets = u.pkg.manifest.Pkg.targets in
            let target =
              if List.mem "c" targets then "c" else List.hd targets
            in
            let diags, _, _, types =
              Check.check_module_typed ~modules:module_paths ~packages
                ~package_deps ~aliases ~current:u.module_path ~program ~target
                u.items
            in
            Hashtbl.replace types_by_file u.file types;
            check_diags := List.rev_append diags !check_diags)
          unit_list;
        let all_diags =
          List.concat_map (fun (u : unit_info) -> u.parse_diags) all_units
          @ pre_diags @ List.rev !check_diags
        in
        let errors =
          dedup_errors
            (List.filter
               (fun (d : Emo_support.Diagnostic.t) ->
                 d.severity = Emo_support.Severity.Error)
               all_diags)
        in
        let types_for u =
          match Hashtbl.find_opt types_by_file u.file with
          | Some t -> t
          | None -> Hashtbl.create 1
        in
        let sections =
          c |> member "sections" |> to_list
          |> List.map (fun (s : Yojson.Safe.t) ->
              let key = s |> member "key" |> to_string in
              let public_units =
                List.filter
                  (fun (u : unit_info) -> u.section = key && u.public)
                  all_units
              in
              let modules =
                `List
                  (List.map
                     (fun u -> module_json ~program ~types:(types_for u) u)
                     public_units)
              in
              `Assoc
                [
                  ("key", str key);
                  ("name", s |> member "name");
                  ("version", s |> member "version");
                  ("targets", s |> member "targets");
                  ("deps", s |> member "deps");
                  ("link", s |> member "link");
                  ("pkg_config", s |> member "pkg_config");
                  ("frameworks", s |> member "frameworks");
                  ("dir", s |> member "dir");
                  ("import_name", s |> member "import_name");
                  ("is_root_project", s |> member "is_root_project");
                  ("mount_short", s |> member "mount_short");
                  ("modules", modules);
                ])
        in
        `Assoc
          [
            ("id", str id);
            ("project_dir", c |> member "project_dir");
            ("sections", `List sections);
            ("errors", `List (List.map diag_json errors));
          ])
  in
  let all_errors =
    List.concat_map
      (fun j ->
        match j with
        | `Assoc fields -> (
            match List.assoc_opt "errors" fields with
            | Some (`List es) -> es
            | _ -> [])
        | _ -> [])
      projects
  in
  let out =
    `Assoc [ ("projects", `List projects); ("errors", `List all_errors) ]
  in
  Yojson.Safe.pretty_to_channel stdout out;
  output_char stdout '\n'

let () =
  if Array.length Sys.argv = 3 && Sys.argv.(1) = "--plan" then
    run_plan Sys.argv.(2)
  else if Array.length Sys.argv = 2 then run_registry Sys.argv.(1)
  else (
    Printf.eprintf
      "usage: extract_api <registry-root> | extract_api --plan <plan.json>\n";
    exit 2)
