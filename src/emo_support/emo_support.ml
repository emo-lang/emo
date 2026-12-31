module Severity = struct
  type t = Error | Warning

  let to_string = function Error -> "error" | Warning -> "warning"
end

module Span = struct
  type t = {
    file : string;
    line : int; (* 1-based line of the start *)
    col : int; (* 1-based column of the start *)
    start : int; (* byte offset of the first character *)
    stop : int; (* byte offset one past the last character *)
  }

  let make ~file ~line ~col ~start ~stop =
    if stop < start then invalid_arg "Span.make: stop precedes start";
    { file; line; col; start; stop }

  (* A synthetic position for runtime-generated diagnostics (the compiled
     backend's operations carry no source spans). *)
  let zero = { file = "<runtime>"; line = 1; col = 1; start = 0; stop = 0 }
  let to_string t = Printf.sprintf "%s:%d:%d" t.file t.line t.col

  let merge a b =
    if not (String.equal a.file b.file) then
      invalid_arg "Span.merge: spans belong to different files";
    if b.start < a.start then { b with stop = max a.stop b.stop }
    else { a with stop = max a.stop b.stop }
end

(* Unicode scalar values: a Char is one code point (Go's rune), not a
   byte. Decoding is strict — overlong forms, surrogates, and values past
   U+10FFFF are malformed, never repaired. *)
module Utf8 = struct
  let is_scalar cp =
    cp >= 0 && cp <= 0x10FFFF && not (cp >= 0xD800 && cp <= 0xDFFF)

  (* One scalar at byte [i]: (code point, width). None is malformed or a
     truncated tail. *)
  let decode_at (s : string) (i : int) : (int * int) option =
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
          if cp < 0x800 || not (is_scalar cp) then None else Some (cp, 3)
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

  let encode (cp : int) : string =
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

  (* The debug form's quoted string: double quotes around, the backslash
     and the quote escaped, the three common control characters spelled,
     every other control character as three-digit octal, and every other
     byte — multi-byte UTF-8 included — raw. The one rule the
     interpreter's structure dump and the REPL echo render a string by;
     OCaml's %S would decimal-escape every non-ASCII byte and show
     Chinese as \231\189\145. *)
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
end

module Diagnostic = struct
  type t = {
    severity : Severity.t;
    code : string option; (* stage-prefixed, e.g. "E2003" *)
    message : string;
    span : Span.t;
    hint : string option;
  }
end

module Render = struct
  let styled color code s =
    if color then "\027[" ^ code ^ "m" ^ s ^ "\027[0m" else s

  let source_line source line_no =
    let rec nth lines n =
      match (lines, n) with
      | [], _ -> ""
      | l :: _, 0 -> l
      | _ :: rest, k -> nth rest (k - 1)
    in
    nth (String.split_on_char '\n' source) (line_no - 1)

  let take n xs =
    let rec loop n xs acc =
      if n <= 0 then List.rev acc
      else
        match xs with
        | [] -> List.rev acc
        | x :: rest -> loop (n - 1) rest (x :: acc)
    in
    loop n xs []

  (* One diagnostic as a source excerpt:
        error[E2003]: message
          --> file:9:5
         |
         9 |     self.age = 36
         |     ^^^^^^^^^ hint *)
  (* The label and its carets: an error is red, a warning yellow. *)
  let color_code = function
    | Severity.Error -> "31;1"
    | Severity.Warning -> "33;1"

  let render ?(color = false) ?hint_limit ~source (d : Diagnostic.t) : string =
    let color_code = color_code d.Diagnostic.severity in
    let label = styled color color_code (Severity.to_string d.severity) in
    let head =
      match d.code with
      | Some code -> Printf.sprintf "%s[%s]: %s" label code d.message
      | None -> Printf.sprintf "%s: %s" label d.message
    in
    (* The excerpt comes from the span's file when it exists on disk —
       eval-stage diagnostics can span any project file; the caller's
       source covers synthetic spans and in-memory text. *)
    let source =
      if Sys.file_exists d.span.file && not (Sys.is_directory d.span.file) then (
        let ic = open_in_bin d.span.file in
        let text = really_input_string ic (in_channel_length ic) in
        close_in ic;
        text)
      else source
    in
    let line_text = source_line source d.span.line in
    let line_len = String.length line_text in
    let number = string_of_int d.span.line in
    let width = String.length number in
    let blank_gutter = String.make width ' ' ^ " |" in
    let caret_column = min d.span.col (line_len + 1) - 1 in
    let span_len = max 1 (d.span.stop - d.span.start) in
    let caret_count = max 1 (min span_len (line_len - caret_column)) in
    let carets = styled color color_code (String.make caret_count '^') in
    (* A one-line hint trails the caret; stack frames — even a lone one
       from an uncaught raise — and any other multi-line hint print under
       the excerpt, one per line, with [hint_limit] capping how many show. *)
    let caret_tail, hint_lines =
      match d.hint with
      | None -> ("", [])
      | Some h ->
          let lines = String.split_on_char '\n' h in
          let stack_like =
            match lines with
            | first :: _ -> String.starts_with ~prefix:"called from `" first
            | [] -> false
          in
          if List.length lines = 1 && not stack_like then (" " ^ h, [])
          else
            let lines =
              match hint_limit with
              | Some n when List.length lines > n ->
                  take n lines
                  @ [
                      Printf.sprintf "... %d more frame(s) hidden"
                        (List.length lines - n);
                    ]
              | _ -> lines
            in
            ("", List.map (fun line -> blank_gutter ^ " " ^ line) lines)
    in
    String.concat "\n"
      ([
         head;
         "  --> " ^ Span.to_string d.span;
         blank_gutter;
         number ^ " | " ^ line_text;
         blank_gutter ^ " " ^ String.make caret_column ' ' ^ carets ^ caret_tail;
       ]
      @ hint_lines)

  (* Every recoverable error from one stage, sorted by position and capped at
     [limit] (None renders all). A suppressed remainder is noted at the end. *)
  let render_all ?(color = false) ?hint_limit ~(limit : int option) ~source
      (diagnostics : Diagnostic.t list) : string =
    let sorted =
      List.sort
        (fun a b ->
          compare
            ( a.Diagnostic.span.line,
              a.Diagnostic.span.col,
              a.Diagnostic.span.start )
            ( b.Diagnostic.span.line,
              b.Diagnostic.span.col,
              b.Diagnostic.span.start ))
        diagnostics
    in
    let shown = match limit with Some n -> take n sorted | None -> sorted in
    let rendered = List.map (render ~color ?hint_limit ~source) shown in
    match limit with
    | Some n when List.length sorted > n ->
        String.concat "\n"
          (rendered
          @ [
              Printf.sprintf
                "  ... %d more error(s) hidden; raise --error-limit"
                (List.length sorted - n);
            ])
    | _ -> String.concat "\n" rendered
end

(* The printf format grammar, parsed once and shared by the checker's
   static validation and the interpreter's renderer. The semantics anchor
   on C17 §7.21.6.1; the pieces of C that have no Emo meaning (length
   modifiers, %n, %p, hex floats) are parse errors, not silent drops. *)
module Printf_format = struct
  type size = Fixed of int | Star

  type spec = {
    minus : bool; (* '-' : left-align *)
    plus : bool; (* '+' : always show the sign *)
    space : bool; (* ' ' : sign position for non-negative values *)
    hash : bool; (* '#' : alternate form *)
    zero : bool; (* '0' : zero-fill *)
    width : size option;
    prec : size option; (* None = conversion default; Some (Fixed 0) = `.0` *)
    conv : char;
  }

  type part = Text of string | Spec of spec

  exception Bad of string

  let width_limit = 999_999_999
  let is_digit c = c >= '0' && c <= '9'

  let saturate digits =
    let n = String.length digits in
    if n > 10 then width_limit
    else
      let v = ref 0 in
      String.iter
        (fun d -> v := (!v * 10) + (Char.code d - Char.code '0'))
        digits;
      Int.min !v width_limit

  let parse (fmt : string) : part list =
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
        if !i >= len then raise (Bad "printf: the format ends with a lone `%`");
        if fmt.[!i] = '%' then begin
          parts :=
            Spec
              {
                minus = false;
                plus = false;
                space = false;
                hash = false;
                zero = false;
                width = None;
                prec = None;
                conv = '%';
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
            else if !i < len && is_digit fmt.[!i] then begin
              let start = !i in
              while !i < len && is_digit fmt.[!i] do
                incr i
              done;
              Some (Fixed (saturate (String.sub fmt start (!i - start))))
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
                while !i < len && is_digit fmt.[!i] do
                  incr i
                done;
                (* `%.f` spells an explicit precision of zero in C. *)
                Some (Fixed (saturate (String.sub fmt start (!i - start))))
              end
            end
            else None
          in
          (* Length modifiers have no Emo reading: the numeric argument
             types are fixed-width already. Parse to reject, not to guess. *)
          if
            !i < len
            &&
            match fmt.[!i] with
            | 'h' | 'l' | 'L' | 'z' | 'j' | 't' -> true
            | _ -> false
          then
            raise
              (Bad
                 "printf: length modifiers (`h`, `l`, `ll`, `z`, ...) have no \
                  meaning in Emo");
          if !i < len && fmt.[!i] = '%' then
            raise (Bad "printf: `%%` cannot carry flags, width, or precision");
          if !i >= len then
            raise (Bad "printf: the format ends with a bare `%`");
          let conv = fmt.[!i] in
          incr i;
          (match conv with
          | 'd' | 'i' | 'u' | 'o' | 'x' | 'X' | 'c' | 's' | 'f' | 'F' | 'e'
          | 'E' | 'g' | 'G' ->
              parts :=
                Spec
                  {
                    minus = !minus;
                    plus = !plus;
                    space = !space;
                    hash = !hash;
                    zero = !zero;
                    width;
                    prec;
                    conv;
                  }
                :: !parts
          | 'a' | 'A' ->
              raise
                (Bad
                   (Printf.sprintf
                      "printf: hex-float conversion `%%%c` is not supported"
                      conv))
          | 'n' ->
              raise
                (Bad
                   "printf: `%n` is not supported (it writes through pointers)")
          | 'p' ->
              raise (Bad "printf: `%p` is not supported (Emo has no pointers)")
          | other ->
              raise
                (Bad (Printf.sprintf "printf: unknown conversion `%%%c`" other)));
          text_start := !i
        end
      end
    done;
    flush_text len;
    List.rev !parts

  (* How many array elements one format consumes: each conversion but
     `%%`, plus one per `*` width or precision. *)
  let rec consumed_slots (parts : part list) : int =
    match parts with
    | [] -> 0
    | Text _ :: rest -> consumed_slots rest
    | Spec s :: rest ->
        let star = function Some Star -> 1 | _ -> 0 in
        let own =
          (if s.conv = '%' then 0 else 1) + star s.width + star s.prec
        in
        own + consumed_slots rest
end

(* The built-in type names that name a runtime value kind: what `v.is(T)`
   accepts beyond the declared structs, interfaces, and enums. The checker
   reads them as `is` targets and the runtime answers them by kind — both
   sides share this one list. *)
let builtin_value_kind_names =
  [
    "Int64";
    "Byte";
    "Float64";
    "Bool";
    "Char";
    "String";
    "Bytes";
    "Pid";
    "Ref";
    "TcpConn";
    "TcpListener";
    "UdpSocket";
    "Void";
    "Array";
    "Map";
    "Box";
    "Atomic";
    "List";
    "ArrayBuilder";
  ]

let builtin_value_kind (name : string) : bool =
  List.mem name builtin_value_kind_names
