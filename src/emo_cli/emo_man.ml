(* The manual: every page the binary carries, under the one door `emo man`.
   Four shelves, each riding the binary as generated data — the same
   route the stdlib sources take (T24.2), so an installed emo reads its
   own manual with nothing beside it:

     docs/stdlib.md, docs/stdlib/    Man_data    a package's reference page
     docs/guide/                     Guide_data  a task guide beside the reference
     docs/intro/                    Docs_data   the language's introduction
     docs/lang/                     Lang_data   a core structure

   The docs stay the source of truth. The reader below handles the
   Markdown subset those pages are written in and lays a page out the
   way man lays out a page for a terminal; a piped run — a program
   reading, an AI harness — gets the page as the markdown it is written
   in. *)

type kind =
  | Package (* the bundled standard library, the overview among them *)
  | Guide (* a task guide beside the library's reference pages *)
  | Introduction (* the language's introduction pages *)
  | Structure (* the language's core structures *)

type page = { kind : kind; name : string; markdown : string }

let overview = "stdlib"
let package_names : string list = List.map fst Man_data.pages

let find_package (name : string) : string option =
  List.assoc_opt name Man_data.pages

let packages =
  List.map
    (fun (name, markdown) -> { kind = Package; name; markdown })
    Man_data.pages

let guides =
  List.map
    (fun (name, markdown) -> { kind = Guide; name; markdown })
    Guide_data.pages

let introductions =
  List.map
    (fun (name, markdown) -> { kind = Introduction; name; markdown })
    Docs_data.pages

(* A structure answers to its name alone — the type as a program spells
   it, `ArrayBuilder`, `Bytes`. Its file's base name is no second
   spelling: the package's name is its page's file name, so `bytes` is
   the package and `Bytes` the buffer. *)
let structures =
  List.map
    (fun (name, markdown) -> { kind = Structure; name; markdown })
    Lang_data.pages

(* The pages by the shelf they sit on. Two pages under one name would
   leave `find` answering by the table's order, so the table refuses to
   hold both. *)
let pages : page list =
  let all = packages @ guides @ introductions @ structures in
  let seen = Hashtbl.create 64 in
  List.iter
    (fun page ->
      if Hashtbl.mem seen page.name then
        invalid_arg
          (Printf.sprintf "Emo_man: two pages are named `%s`" page.name);
      Hashtbl.add seen page.name ())
    all;
  all

(* The page a name asks for, by that name exactly — case included:
   `Bytes` is the structure, `bytes` the package. *)
let find (name : string) : page option =
  List.find_opt (fun page -> page.name = name) pages

(* The Chinese mirror text embedded beside each English page, keyed by
   the English page's name. *)
let zh_markdown (item : page) : string option =
  match item.kind with
  | Package -> List.assoc_opt item.name Man_data.zh_pages
  | Guide -> List.assoc_opt item.name Guide_data.zh_pages
  | Introduction -> List.assoc_opt item.name Docs_data.zh_pages
  | Structure -> List.assoc_opt item.name Lang_data.zh_pages

let find_zh (name : string) : page option =
  match find name with
  | None -> None
  | Some item -> (
      match zh_markdown item with
      | Some markdown -> Some { item with markdown }
      | None -> None)

(* ---- the text ---- *)

let is_space c = c = ' ' || c = '\t' || c = '\r'

let is_alnum c =
  (c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z') || (c >= '0' && c <= '9')

let strip_cr line =
  let n = String.length line in
  if n > 0 && line.[n - 1] = '\r' then String.sub line 0 (n - 1) else line

let lines text = String.split_on_char '\n' text |> List.map strip_cr
let blank line = String.for_all (fun c -> c = ' ' || c = '\t') line

let starts_with prefix s =
  let n = String.length prefix in
  String.length s >= n && String.sub s 0 n = prefix

let rtrim s =
  let n = ref (String.length s) in
  while !n > 0 && is_space s.[!n - 1] do
    decr n
  done;
  String.sub s 0 !n

let split_ws s =
  let out = ref [] and cur = Buffer.create 16 in
  let flush () =
    if Buffer.length cur > 0 then begin
      out := Buffer.contents cur :: !out;
      Buffer.clear cur
    end
  in
  String.iter
    (fun c -> if is_space c then flush () else Buffer.add_char cur c)
    s;
  flush ();
  List.rev !out

let find_sub s ~(from : int) (needle : string) : int option =
  let n = String.length s and m = String.length needle in
  let rec go i =
    if i + m > n then None
    else if String.sub s i m = needle then Some i
    else go (i + 1)
  in
  if m = 0 then Some from else go from

(* ---- inline Markdown ---- *)

let link_at s i =
  let n = String.length s in
  let rec seek close j =
    if j >= n then None else if s.[j] = close then Some j else seek close (j + 1)
  in
  match seek ']' (i + 1) with
  | Some j when j + 1 < n && s.[j + 1] = '(' -> (
      match seek ')' (j + 2) with
      | Some k ->
          Some
            ( String.sub s (i + 1) (j - i - 1),
              String.sub s (j + 2) (k - j - 2),
              k + 1 )
      | None -> None)
  | _ -> None

let rec inline s =
  let n = String.length s in
  let out = Buffer.create n in
  let rec go i =
    if i >= n then ()
    else
      match s.[i] with
      | '`' -> (
          let j = ref (i + 1) in
          while !j < n && s.[!j] = '`' do
            incr j
          done;
          let run = !j - i in
          let fence = String.make run '`' in
          match find_sub s ~from:!j fence with
          | Some k ->
              Buffer.add_string out (String.sub s !j (k - !j));
              go (k + run)
          | None ->
              Buffer.add_string out fence;
              go !j)
      | '*' when i + 1 < n && s.[i + 1] = '*' -> (
          match find_sub s ~from:(i + 2) "**" with
          | Some k ->
              Buffer.add_string out (inline (String.sub s (i + 2) (k - i - 2)));
              go (k + 2)
          | None ->
              Buffer.add_char out '*';
              go (i + 1))
      | '*' when i + 1 < n && not (is_space s.[i + 1]) -> (
          let rec close j =
            if j >= n then None
            else if
              s.[j] = '*'
              && (not (is_space s.[j - 1]))
              && (j + 1 >= n || not (is_alnum s.[j + 1]))
            then Some j
            else close (j + 1)
          in
          match close (i + 1) with
          | Some k ->
              Buffer.add_string out (inline (String.sub s (i + 1) (k - i - 1)));
              go (k + 1)
          | None ->
              Buffer.add_char out '*';
              go (i + 1))
      | '[' -> (
          match link_at s i with
          | Some (label, target, next) ->
              Buffer.add_string out (link label target);
              go next
          | None ->
              Buffer.add_char out '[';
              go (i + 1))
      | c ->
          Buffer.add_char out c;
          go (i + 1)
  and link label target =
    let label = inline label in
    if
      (starts_with "http://" target || starts_with "https://" target)
      && label <> target
    then label ^ " (" ^ target ^ ")"
    else label
  in
  go 0;
  Buffer.contents out

(* ---- the page's own Markdown blocks ---- *)

let fence line = starts_with "```" line
let heading line = starts_with "#" line

let heading_level line =
  let rec count i =
    if i < String.length line && line.[i] = '#' then count (i + 1) else i
  in
  count 0

let bullet_prefix line =
  if starts_with "- " line then Some 2
  else if starts_with "* " line then Some 2
  else None

let number_prefix line =
  let n = String.length line in
  let rec digits i =
    if i < n && line.[i] >= '0' && line.[i] <= '9' then digits (i + 1) else i
  in
  let i = digits 0 in
  if i > 0 && i + 1 < n && line.[i] = '.' && line.[i + 1] = ' ' then Some (i + 2)
  else None

let split_row line =
  let line = String.trim line in
  let line =
    if starts_with "|" line then String.sub line 1 (String.length line - 1)
    else line
  in
  let line =
    if String.length line > 0 && line.[String.length line - 1] = '|' then
      String.sub line 0 (String.length line - 1)
    else line
  in
  String.split_on_char '|' line

let separator_cell cell =
  let cell = String.trim cell in
  cell <> "" && String.for_all (fun c -> c = '-' || c = ':' || c = ' ') cell

type block =
  | Code of string list
  | Heading of int * string
  | Table of string list list
  | Bullets of string list list
  | Numbered of (string * string list) list
  | Para of string list

let rec parse_blocks ls =
  match ls with
  | [] -> []
  | l :: rest when blank l -> parse_blocks rest
  | l :: rest when fence l ->
      let code, rest = take_code rest [] in
      Code code :: parse_blocks rest
  | l :: rest ->
      let chunk, rest = take_chunk (l :: rest) [] in
      classify chunk :: parse_blocks rest

and take_code ls acc =
  match ls with
  | [] -> (List.rev acc, [])
  | l :: rest when fence l -> (List.rev acc, rest)
  | l :: rest -> take_code rest (rtrim l :: acc)

and take_chunk ls acc =
  match ls with
  | [] -> (List.rev acc, [])
  | l :: rest when blank l -> (List.rev acc, l :: rest)
  | l :: rest -> take_chunk rest (l :: acc)

and classify chunk =
  match chunk with
  | [] -> Para []
  | first :: _ ->
      if heading first then
        let level = heading_level first in
        Heading
          ( level,
            String.sub first level (String.length first - level) |> String.trim
          )
      else if starts_with "|" first then Table (List.map split_row chunk)
      else if bullet_prefix first <> None then Bullets (take_items chunk)
      else if number_prefix first <> None then Numbered (take_numbers chunk)
      else Para chunk

and take_items chunk =
  let close items current =
    match current with [] -> items | _ -> List.rev current :: items
  in
  let rec go items current = function
    | [] -> List.rev (close items current)
    | l :: rest when bullet_prefix l <> None ->
        let body =
          match bullet_prefix l with
          | Some width -> String.sub l width (String.length l - width)
          | None -> l
        in
        go (close items current) [ body ] rest
    | l :: rest -> go items (l :: current) rest
  in
  go [] [] chunk

and take_numbers chunk =
  let close items current =
    match current with
    | None -> items
    | Some (marker, src) -> (marker, List.rev src) :: items
  in
  let rec go items current = function
    | [] -> List.rev (close items current)
    | l :: rest -> (
        match number_prefix l with
        | Some width ->
            let marker = String.sub l 0 (width - 2) in
            let body = String.sub l width (String.length l - width) in
            go (close items current) (Some (marker, [ body ])) rest
        | None -> (
            match current with
            | Some (marker, src) -> go items (Some (marker, l :: src)) rest
            | None -> go items current rest))
  in
  go [] None chunk

(* ---- layout ---- *)

let columns () =
  match
    Sys.getenv_opt "COLUMNS" |> Option.map int_of_string_opt |> Option.join
  with
  | Some n when n >= 40 -> min n 200
  | _ -> 80

let indent = "       "

let wrap ~(first : string) ~(rest : string) ~(width : int) (words : string list)
    : string list =
  let out = ref []
  and cur = Buffer.create 100
  and len = ref 0
  and started = ref false in
  let start prefix =
    Buffer.clear cur;
    Buffer.add_string cur prefix;
    len := String.length prefix;
    started := false
  in
  start first;
  List.iter
    (fun word ->
      let wl = String.length word in
      if !started && !len + 1 + wl > width then begin
        out := Buffer.contents cur :: !out;
        start rest
      end;
      if !started then begin
        Buffer.add_char cur ' ';
        incr len
      end;
      Buffer.add_string cur word;
      len := !len + wl;
      started := true)
    words;
  out := Buffer.contents cur :: !out;
  List.rev !out

let reflow ~first ~rest src =
  wrap ~first ~rest ~width:(columns ())
    (split_ws (inline (String.concat " " (List.map rtrim src))))

let render_table rows =
  let rows =
    List.filter (fun cells -> not (List.for_all separator_cell cells)) rows
  in
  let rows =
    List.map
      (List.map (fun cell -> String.trim (inline (String.trim cell))))
      rows
  in
  let ncols = List.fold_left (fun m r -> max m (List.length r)) 0 rows in
  let widths = Array.make (max ncols 1) 0 in
  List.iter
    (fun r ->
      List.iteri
        (fun i cell -> widths.(i) <- max widths.(i) (String.length cell))
        r)
    rows;
  (* A wide table shrinks to the page: the widest columns give up room
     until the row fits the terminal, never below a readable floor. *)
  let total () =
    Array.fold_left (fun m w -> m + w) 0 widths + (2 * (ncols - 1))
  in
  let avail = max 20 (columns () - 4) in
  let floor = 8 in
  while total () > avail && Array.exists (fun w -> w > floor) widths do
    let widest = ref 0 in
    Array.iteri (fun i w -> if w > widths.(!widest) then widest := i) widths;
    widths.(!widest) <- widths.(!widest) - 1
  done;
  let cell_lines i cell =
    if String.length cell <= widths.(i) then [ cell ]
    else wrap ~first:"" ~rest:"" ~width:widths.(i) (split_ws cell)
  in
  List.concat_map
    (fun r ->
      let wrapped =
        List.mapi (fun i cell -> cell_lines i cell) r
        |> List.map (fun lines -> if lines = [] then [ "" ] else lines)
      in
      let height =
        List.fold_left (fun m lines -> max m (List.length lines)) 1 wrapped
      in
      List.init height (fun line ->
          let b = Buffer.create 80 in
          Buffer.add_string b "    ";
          List.iteri
            (fun i lines ->
              if i > 0 then Buffer.add_string b "  ";
              let text =
                match List.nth_opt lines line with Some l -> l | None -> ""
              in
              Buffer.add_string b text;
              Buffer.add_string b
                (String.make (max 0 (widths.(i) - String.length text)) ' '))
            wrapped;
          rtrim (Buffer.contents b)))
    rows

let block_lines = function
  | Code code -> List.map (fun l -> if l = "" then "" else indent ^ l) code
  | Heading (level, text) ->
      if level <= 1 then [] else [ String.uppercase_ascii (inline text) ]
  | Table rows -> render_table rows
  | Bullets items ->
      List.concat_map
        (fun item -> reflow ~first:"    - " ~rest:"      " item)
        items
  | Numbered items ->
      List.concat_map
        (fun (marker, src) ->
          let first = "    " ^ marker ^ " " in
          reflow ~first ~rest:(String.make (String.length first) ' ') src)
        items
  | Para src -> reflow ~first:indent ~rest:indent src

let intersperse_blocks blocks =
  let rec go previous = function
    | [] -> []
    | (block, lines) :: rest ->
        let separator =
          match previous with None | Some (Heading _) -> [] | Some _ -> [ "" ]
        in
        separator @ lines @ go (Some block) rest
  in
  go None blocks

let render_blocks blocks =
  blocks |> List.map (fun block -> (block, block_lines block))
  |> List.filter (fun (_, lines) -> lines <> [])
  |> intersperse_blocks

let render_body markdown = render_blocks (parse_blocks (lines markdown))

(* ---- the overview's package table ---- *)

let cell_name cell =
  match String.index_opt cell '`' with
  | None -> None
  | Some i -> (
      match String.index_from_opt cell (i + 1) '`' with
      | None -> None
      | Some j -> Some (String.sub cell (i + 1) (j - i - 1)))

let overview_rows () =
  match find_package overview with
  | None -> []
  | Some markdown ->
      lines markdown
      |> List.filter_map (fun l ->
          if not (starts_with "|" l) then None
          else
            match split_row l |> List.map String.trim with
            | name_cell :: summary :: targets :: _ -> (
                match cell_name name_cell with
                | Some name when List.mem name package_names ->
                    Some (name, inline summary, inline targets)
                | _ -> None)
            | _ -> None)

let first_sentence markdown =
  let rec skip = function
    | [] -> []
    | l :: rest when blank l || heading l -> skip rest
    | ls -> ls
  in
  let rec until_blank acc = function
    | [] -> List.rev acc
    | l :: rest when blank l -> List.rev acc
    | l :: rest -> until_blank (l :: acc) rest
  in
  let text =
    inline (String.concat " " (until_blank [] (skip (lines markdown))))
  in
  match String.index_opt text '.' with
  | Some i -> String.trim (String.sub text 0 i)
  | None -> String.trim text

(* A package's one line: the overview's table names it, and a package
   without a row falls back to its doc's first sentence. *)
let package_summary name =
  if name = overview then "the standard library's packages and conventions"
  else
    match
      List.assoc_opt name
        (List.map (fun (n, s, _) -> (n, s)) (overview_rows ()))
    with
    | Some s -> s
    | None -> (
        match find_package name with Some md -> first_sentence md | None -> "")

(* An introduction page's first `# ` heading; a page without one is
   listed by name alone. *)
let introduction_summary (markdown : string) : string =
  let rec go = function
    | [] -> ""
    | l :: rest ->
        if String.length l >= 2 && l.[0] = '#' && l.[1] = ' ' then
          String.trim (String.sub l 2 (String.length l - 2))
        else go rest
  in
  go (String.split_on_char '\n' markdown)

(* A structure's opening sentence, for the listing and the NAME line: up
   to its first period, the backticks dropped for a terminal, and
   without the mention of the page's own name that opens it — "An
   `Array` is ..." and "`ArrayBuilder` grows ..." both read from what the
   sentence says about the name, whatever its case or article, so the
   line reads "Array — a fixed-length sequence ...". A page without a
   sentence is listed by name alone. *)
let structure_summary (name : string) (markdown : string) : string =
  let lines = String.split_on_char '\n' markdown in
  let heading (l : string) : bool =
    String.length l >= 2 && l.[0] = '#' && l.[1] = ' '
  in
  let rec after_heading = function
    | [] -> ""
    | l :: rest -> if heading l then first_text rest else after_heading rest
  and first_text = function
    | [] -> ""
    | l :: rest -> if String.trim l = "" then first_text rest else String.trim l
  in
  let without_backticks (s : string) : string =
    String.concat "" (String.split_on_char '`' s)
  in
  let text = without_backticks (after_heading lines) in
  let sentence =
    match String.index_opt text '.' with
    | Some i -> String.sub text 0 (i + 1)
    | None -> text
  in
  (* lowercase_ascii is byte for byte, so the lengths carry over *)
  let lower = String.lowercase_ascii sentence in
  let name_low = String.lowercase_ascii name in
  let opening =
    List.find_opt
      (fun (article : string) ->
        String.starts_with ~prefix:(article ^ name_low ^ " ") lower)
      [ "the "; "an "; "a "; "" ]
  in
  let rest =
    match opening with
    | None -> sentence
    | Some article ->
        let cut = String.length article + String.length name_low + 1 in
        let rest = String.sub sentence cut (String.length sentence - cut) in
        (* "`Array` is a ..." names a thing: the sentence's "is" has
           nothing left to join *)
        if starts_with "is " rest then String.sub rest 3 (String.length rest - 3)
        else rest
  in
  let n = String.length rest in
  if n > 0 && rest.[n - 1] = '.' then String.trim (String.sub rest 0 (n - 1))
  else rest

let summary (page : page) : string =
  match page.kind with
  | Package -> package_summary page.name
  | Guide -> first_sentence page.markdown
  | Introduction -> introduction_summary page.markdown
  | Structure -> structure_summary page.name page.markdown

(* A Chinese summary comes from the translated page itself: the first
   sentence ending at `。` (never cut at a dot inside `0.1.0`), with the
   Markdown inline marks stripped. *)
let first_sentence_zh (markdown : string) : string =
  let rec skip = function
    | [] -> []
    | l :: rest when blank l || heading l -> skip rest
    | ls -> ls
  in
  let rec until_blank acc = function
    | [] -> List.rev acc
    | l :: rest when blank l -> List.rev acc
    | l :: rest -> until_blank (l :: acc) rest
  in
  let text =
    inline (String.concat " " (until_blank [] (skip (lines markdown))))
  in
  let stop = ref (String.length text) in
  let n = String.length text in
  let found = ref false in
  for i = 0 to n - 3 do
    if
      (not !found)
      && text.[i] = '\xe3'
      && text.[i + 1] = '\x80'
      && text.[i + 2] = '\x82'
    then begin
      found := true;
      stop := i
    end
  done;
  String.trim (String.sub text 0 !stop)

let summary_for ~(zh : bool) (page : page) : string =
  if not zh then summary page
  else
    match page.kind with
    | Introduction -> introduction_summary page.markdown
    | Package | Guide | Structure -> first_sentence_zh page.markdown

let targets_of name =
  match List.find_opt (fun (n, _, _) -> n = name) (overview_rows ()) with
  | Some (_, _, targets) -> targets
  | None -> ""

(* What the listing says of a page: its summary, a package's followed by
   the targets the overview's table names for it. *)
let listing_text ?(zh = false) (page : page) : string =
  match page.kind with
  | Package ->
      let targets = targets_of page.name in
      let s = summary_for ~zh page in
      if targets = "" then s else s ^ " (" ^ targets ^ ")"
  | Guide | Introduction | Structure -> summary_for ~zh page

(* ---- the pages ---- *)

let emit b line =
  Buffer.add_string b line;
  Buffer.add_char b '\n'

let header ~(title : string) ~(section : int) ~(center : string) =
  let width = columns () in
  let left = String.uppercase_ascii title ^ Printf.sprintf "(%d)" section in
  let right = left in
  let room =
    width - String.length left - String.length right - String.length center
  in
  if room < 2 then left ^ "  " ^ center
  else
    let lpad = room / 2 in
    left ^ String.make lpad ' ' ^ center ^ String.make (room - lpad) ' ' ^ right

(* A page's section number and running title say which shelf it sits on,
   the way man's own sections do: 3 is the library's, 7 the language's. *)
let man_section = function
  | Package | Guide -> (3, "Emo Standard Library")
  | Introduction | Structure -> (7, "Emo Language")

let page ~(kind : kind) ~(name : string) ~(summary : string)
    ~(synopsis : string list) ~(body : string list) ~(see_also : string list) =
  let section, center = man_section kind in
  let b = Buffer.create 8192 in
  emit b (header ~title:name ~section ~center);
  emit b "";
  emit b "NAME";
  let name_line = indent ^ name ^ " — " in
  List.iter (emit b)
    (wrap ~first:name_line ~rest:indent ~width:(columns ()) (split_ws summary));
  emit b "";
  if synopsis <> [] then begin
    emit b "SYNOPSIS";
    List.iter (fun l -> emit b (indent ^ l)) synopsis;
    emit b ""
  end;
  emit b "DESCRIPTION";
  (* a section the body opens with never sits flush under this header *)
  (match body with
  | l :: _ when not (starts_with indent l) -> emit b ""
  | _ -> ());
  List.iter (emit b) body;
  emit b "";
  emit b "SEE ALSO";
  List.iter (fun l -> emit b (indent ^ l)) see_also;
  Buffer.contents b

let latest_version name =
  match Emo_pkg.Registry.versions Emo_pkg.Registry.Embedded ~name with
  | [] -> None
  | versions -> (
      match List.rev versions with
      | v :: _ -> Some (Emo_pkg.Version.to_string v)
      | [] -> None)

(* A package's SYNOPSIS is the pin the compiler resolves and the import
   that binds it; the overview and the language's pages have none. *)
let synopsis (page : page) : string list =
  match page.kind with
  | Package when page.name <> overview -> (
      match latest_version page.name with
      | Some version ->
          [
            Printf.sprintf "deps { \"%s\" = \"%s\" }" page.name version;
            Printf.sprintf "import \"%s\"" page.name;
          ]
      | None -> [])
  | Package | Guide | Introduction | Structure -> []

let see_also (page : page) : string list =
  match page.kind with
  | Package when page.name = overview ->
      [
        "emo man <package> — read a package's page"; "emo man — list the pages";
      ]
  | Package ->
      [
        "emo man — list the pages";
        "emo man stdlib — the standard library's overview";
      ]
  | Guide | Introduction | Structure -> [ "emo man — list the pages" ]

(* Whether the NAME line is the body's own opening sentence: a guide's
   and a structure's summary is cut from it, and so is a Chinese page's
   (a mirror has no separate listing row) and an English package page's
   when the overview table carries no row for it. *)
let body_opens_with_summary ~(zh : bool) (item : page) : bool =
  match item.kind with
  | Guide | Structure -> true
  | Package ->
      zh || not (List.exists (fun (n, _, _) -> n = item.name) (overview_rows ()))
  | Introduction -> false

(* The NAME line already says the body's opening sentence, so the laid
   out page starts with the sentence after it; the piped markdown keeps
   the file's own bytes. The cut runs on the raw paragraph text — reflow
   strips the inline marks later — and only a plain paragraph is cut, so
   a page opening on a table or a list keeps its body. *)
let without_opening_sentence ~(zh : bool) (blocks : block list) : block list =
  let rec split_headings acc = function
    | (Heading _ as h) :: rest -> split_headings (h :: acc) rest
    | rest -> (List.rev acc, rest)
  in
  let headings, rest = split_headings [] blocks in
  match rest with
  | Para src :: after -> (
      let text = String.concat " " src in
      let finish =
        if zh then
          (* past the full stop, byte for byte *)
          match find_sub text ~from:0 "。" with
          | Some k -> Some (k + String.length "。")
          | None -> None
        else
          match String.index_opt text '.' with
          | Some i -> Some (i + 1)
          | None -> None
      in
      match finish with
      | None -> blocks
      | Some k -> (
          let kept = String.trim (String.sub text k (String.length text - k)) in
          if kept = "" then headings @ after
          else headings @ (Para [ kept ] :: after)))
  | _ -> blocks

(* The page laid out for a terminal. *)
let page_text ?(zh = false) (item : page) : string =
  let body =
    if body_opens_with_summary ~zh item then
      render_blocks
        (without_opening_sentence ~zh (parse_blocks (lines item.markdown)))
    else render_body item.markdown
  in
  page ~kind:item.kind ~name:item.name ~summary:(summary_for ~zh item)
    ~synopsis:(synopsis item) ~body ~see_also:(see_also item)

(* ---- the listing ---- *)

let shelf_title = function
  | Package -> "STANDARD LIBRARY"
  | Guide -> "GUIDES"
  | Introduction -> "INTRODUCTION"
  | Structure -> "CORE STRUCTURES"

(* One line per page, the names padded to the shelf's widest with a
   gutter after it, each entry wrapped to the page. *)
let entries ?(zh = false) (shelf : page list) : string list =
  let width =
    List.fold_left (fun m page -> max m (String.length page.name)) 0 shelf
  in
  List.concat_map
    (fun page ->
      let item =
        if not zh then page
        else
          match zh_markdown page with
          | Some markdown -> { page with markdown }
          | None -> page
      in
      let padded =
        item.name ^ String.make (width - String.length item.name + 2) ' '
      in
      let first = indent ^ padded in
      wrap ~first
        ~rest:(String.make (String.length first) ' ')
        ~width:(columns ())
        (split_ws (listing_text ~zh item)))
    shelf

let list_page ?(zh = false) () =
  let b = Buffer.create 4096 in
  emit b (header ~title:"emo-man" ~section:1 ~center:"Emo Toolchain");
  emit b "";
  emit b "NAME";
  List.iter (emit b)
    (reflow ~first:indent ~rest:indent
       [
         (if zh then "emo man — 按中文摘要列出编译器内嵌的手册页"
          else "emo man — read the manual pages the binary carries");
       ]);
  emit b "";
  emit b "SYNOPSIS";
  emit b (indent ^ "emo man");
  emit b (indent ^ "emo man <page>");
  emit b (indent ^ "emo man --cn <page>");
  emit b "";
  emit b "DESCRIPTION";
  List.iter (emit b)
    (reflow ~first:indent ~rest:indent
       [
         (if zh then
            "本列表列出编译器内嵌的手册页及其 docs/zh-CN 中文译文摘要。页名与英文手册完全一致（区分大小写）。加 --cn \
             并给页名（如 emo man plot-guide --cn）时，中文页面在终端上按 man 页排版，在管道中原样输出中文 \
             Markdown；某页没有中文译文时报错退出 65，不静默回退英文。"
          else
            "The binary carries its own manual on four shelves: a reference \
             page for every package of the bundled standard library, the task \
             guides that walk the library's packages, the language's \
             introduction pages, and one page for each of its core structures. \
             Without one, the pages it carries are listed; with one, that page \
             is laid out for a terminal, and a piped run prints it as the \
             markdown it is written in. `--cn` reads a page's Chinese mirror \
             from docs/zh-CN the same way, or lists pages with Chinese \
             summaries.");
       ]);
  emit b "";
  List.iter (emit b)
    (reflow ~first:indent ~rest:indent
       [
         (if zh then
            "页名按列表所示精确书写：包名小写（如 emo man bytes --cn），核心结构按类型拼写（如 emo man Bytes \
             --cn；emo man string 无条目，emo man String 才有）。"
          else
            "A page is asked for by the name the listing shows, exactly: a \
             package in lowercase (emo man bytes), a core structure as its \
             type is spelled (emo man Bytes). A structure's page is not read \
             by its file's name — emo man string has no entry, emo man String \
             does.");
       ]);
  List.iter
    (fun (title, shelf) ->
      emit b "";
      emit b title;
      List.iter (emit b) (entries ~zh shelf))
    [
      ( shelf_title Package,
        List.sort (fun a b -> String.compare a.name b.name) packages );
      (shelf_title Guide, guides);
      (shelf_title Introduction, introductions);
      (shelf_title Structure, structures);
    ];
  emit b "";
  emit b "SEE ALSO";
  emit b (indent ^ "emo man <page> — read a page");
  Buffer.contents b

let executable path =
  try
    Unix.access path [ Unix.X_OK ];
    true
  with Unix.Unix_error _ -> false

(* The pager is used only when it can actually run: a stale or mistyped
   PAGER must not swallow the page. *)
let command_available command =
  match split_ws command with
  | [] -> false
  | word :: _ -> (
      if String.contains word '/' then executable word
      else
        match Sys.getenv_opt "PATH" with
        | None -> false
        | Some path ->
            String.split_on_char ':' path
            |> List.exists (fun dir ->
                executable
                  (Filename.concat (if dir = "" then "." else dir) word)))

(* The pager behind the environment's back, for a terminal that set
   neither MANPAGER nor PAGER: `less` — quitting at once when the page
   fits one screen, and leaving what was read in the scrollback — and
   `more` where less is not installed. A dumb terminal gets none. *)
let default_pager ~(term : string option) : string option =
  match term with
  | None | Some "dumb" -> None
  | Some _ ->
      if command_available "less" then Some "less -F -X"
      else if command_available "more" then Some "more"
      else None

(* The pager for a page, from the three settings that decide it: MANPAGER
   when it names a command that can run, else PAGER the same way, else
   the default. `PAGER=cat` is the way to ask for no pager. *)
let pager_of ~(manpager : string option) ~(pager : string option)
    ~(term : string option) : string option =
  let set = function
    | Some p when String.trim p <> "" && command_available p -> Some p
    | _ -> None
  in
  match set manpager with
  | Some _ as p -> p
  | None -> (
      match set pager with Some _ as p -> p | None -> default_pager ~term)

let pager () =
  pager_of
    ~manpager:(Sys.getenv_opt "MANPAGER")
    ~pager:(Sys.getenv_opt "PAGER") ~term:(Sys.getenv_opt "TERM")

let show text =
  match pager () with
  | Some command when Unix.isatty Unix.stdout -> (
      try
        let oc = Unix.open_process_out command in
        (try output_string oc text with Sys_error _ -> ());
        try ignore (Unix.close_process_out oc) with Sys_error _ -> ()
      with _ ->
        print_string text;
        flush stdout)
  | _ ->
      print_string text;
      flush stdout

(* A terminal reads a page laid out like a man page; a pipe reads it as
   written, the markdown a program — an AI harness, a script — is after. *)
let serve ~(zh : bool) (page : page) : int =
  if Unix.isatty Unix.stdout then show (page_text ~zh page)
  else begin
    print_string page.markdown;
    flush stdout
  end;
  0

let run ?(zh = false) (arg : string option) : int =
  match arg with
  | None ->
      show (list_page ~zh ());
      0
  | Some name -> (
      match find name with
      | None ->
          prerr_endline
            (Printf.sprintf "emo man: no manual entry for `%s`" name);
          prerr_endline "The binary carries the pages `emo man` lists.";
          65
      | Some base ->
          if zh then (
            match find_zh name with
            | Some page -> serve ~zh:true page
            | None ->
                prerr_endline
                  (Printf.sprintf "emo man: no Chinese translation for `%s`"
                     name);
                prerr_endline
                  ("Run `emo man " ^ name
                 ^ "` without `--cn` for the English page.");
                65)
          else serve ~zh:false base)
