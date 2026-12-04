(* The language's core structures, one page each — `Array`, `Box`,
   `ArrayBuilder`, and the rest. The pages ride the binary as generated
   data (lang_data.ml), the same route the introduction pages take
   (emo_docs), so an installed emo answers with nothing beside it. The
   docs under docs/lang/ stay the source of truth.

   A page answers to two spellings, the structure's name and its file's
   base name — `ArrayBuilder` and `array_builder` — and passes through as
   the markdown it is written in: the reader is an AI harness, or a
   terminal that reads markdown, so there is no renderer. *)

let names : string list = List.map (fun (name, _, _) -> name) Lang_data.pages

let find (name : string) : string option =
  List.find_map
    (fun (page, file, markdown) ->
      if String.equal page name || String.equal file name then Some markdown
      else None)
    Lang_data.pages

(* The opening sentence of the page's first paragraph, for the listing:
   up to its first period, with the backticks dropped for a terminal,
   and without the mention of the page's own name that opens it — "An
   `Array` is ..." and "`ArrayBuilder` grows ..." both list from what the
   sentence says about the name, whatever its case or article. A page
   without a sentence is listed by name alone. *)
let summary_of (name : string) (markdown : string) : string =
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
  match opening with
  | None -> sentence
  | Some article ->
      let cut = String.length article + String.length name_low + 1 in
      String.sub sentence cut (String.length sentence - cut)

let list_page () : string =
  let width = 16 in
  let b = Buffer.create 512 in
  Buffer.add_string b "emo lang — the language's core structures\n\n";
  List.iter
    (fun (name, _, markdown) ->
      let padded =
        if String.length name >= width then name ^ " "
        else name ^ String.make (width - String.length name) ' '
      in
      Buffer.add_string b ("  " ^ padded);
      Buffer.add_string b (summary_of name markdown);
      Buffer.add_char b '\n')
    Lang_data.pages;
  Buffer.contents b

let run (structure : string option) : int =
  match structure with
  | None ->
      print_string (list_page ());
      flush stdout;
      0
  | Some name -> (
      match find name with
      | Some markdown ->
          print_string markdown;
          flush stdout;
          0
      | None ->
          prerr_endline (Printf.sprintf "emo lang: no page for `%s`" name);
          prerr_endline
            (Printf.sprintf "The pages it carries: %s"
               (String.concat ", " names));
          65)
