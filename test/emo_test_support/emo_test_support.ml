(* The child-process wait the test executables share.

   A program under test can block: the `beam`, `wasm` and node-hosted
   targets have no deadlock detection, so where the `c` target and the
   interpreter print `deadlock` and exit 70, those simply never return.
   An unbounded wait on a pipe that never closes leaves the runner
   sitting there with no output saying which test stopped — so every
   wait carries a deadline. On expiry the child's whole process group is
   killed and the test fails naming the command it ran, with whatever
   stdout and stderr arrived before the kill. *)

(* The number is host-shaped, not workload-shaped: the release's amd64
   leg runs the whole suite under QEMU emulation at several times
   native cost, where a legitimate command (the 8 MiB crypto goldens)
   outlasts a native-calibrated wait. *)
let deadline = 600.0

(* Runs [cmd] under the shell, capturing stdout and stderr apart, and
   returns them with the exit status. The loop ends only when both pipes
   have closed AND the child has been reaped, so a child that closes its
   stdout and stderr and then hangs is still stopped by the deadline
   rather than holding an unbounded [waitpid]. *)
let run_cmd ?(timeout = deadline) cmd =
  let out_r, out_w = Unix.pipe () in
  let err_r, err_w = Unix.pipe () in
  let pid =
    match Unix.fork () with
    | 0 ->
        (* Its own session, so the deadline can kill the group: a shell
           that forks for `cc ... && ar ...` leaves no orphan behind. *)
        (try ignore (Unix.setsid ()) with Unix.Unix_error _ -> ());
        Unix.close out_r;
        Unix.close err_r;
        Unix.dup2 out_w Unix.stdout;
        Unix.dup2 err_w Unix.stderr;
        (* /dev/null rather than a pipe nobody writes to: a program that
           reads stdin then sees EOF instead of blocking on it. *)
        let devnull = Unix.openfile "/dev/null" [ Unix.O_RDONLY ] 0 in
        Unix.dup2 devnull Unix.stdin;
        Unix.close out_w;
        Unix.close err_w;
        Unix.close devnull;
        (* Every other inherited descriptor goes: the test process's own
           files and logs must not reach the program under test — a
           shell fixture naming fd 11 must see it closed, whatever the
           runner happens to hold. *)
        let fd = ref 3 in
        while !fd < 256 do
          (try Unix.close (Obj.magic !fd : Unix.file_descr)
           with Unix.Unix_error _ -> ());
          incr fd
        done;
        (try Unix.execvp "/bin/sh" [| "/bin/sh"; "-c"; cmd |] with _ -> ());
        Unix._exit 127
    | pid ->
        Unix.close out_w;
        Unix.close err_w;
        pid
  in
  Unix.set_nonblock out_r;
  Unix.set_nonblock err_r;
  let buf_out = Buffer.create 1024 and buf_err = Buffer.create 256 in
  let open_out_fd = ref true and open_err_fd = ref true in
  let child_status : Unix.process_status option ref = ref None in
  let chunk = Bytes.create 65536 in
  let close_fd fd = try Unix.close fd with Unix.Unix_error _ -> () in
  let poll_child () =
    if !child_status = None then
      match Unix.waitpid [ Unix.WNOHANG ] pid with
      | 0, _ -> ()
      | _, st -> child_status := Some st
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> ()
      | exception Unix.Unix_error (Unix.ECHILD, _, _) -> ()
  in
  let drain fd buf on_eof =
    let rec go () =
      match Unix.read fd chunk 0 (Bytes.length chunk) with
      | 0 ->
          close_fd fd;
          on_eof ()
      | n ->
          Buffer.add_subbytes buf chunk 0 n;
          go ()
      | exception Unix.Unix_error (Unix.EINTR, _, _) -> go ()
      | exception Unix.Unix_error (Unix.EAGAIN, _, _) -> ()
      | exception Unix.Unix_error (Unix.EWOULDBLOCK, _, _) -> ()
    in
    go ()
  in
  let deadline_at = Emo_tool.monotonic () +. timeout in
  let rec loop () =
    poll_child ();
    if !open_out_fd then drain out_r buf_out (fun () -> open_out_fd := false);
    if !open_err_fd then drain err_r buf_err (fun () -> open_err_fd := false);
    poll_child ();
    if
      (!open_out_fd || !open_err_fd || Option.is_none !child_status)
      && Emo_tool.monotonic () < deadline_at
    then begin
      let remaining = deadline_at -. Emo_tool.monotonic () in
      let slice = min 0.05 (max 0.0 remaining) in
      let fds =
        (if !open_out_fd then [ out_r ] else [])
        @ if !open_err_fd then [ err_r ] else []
      in
      (try ignore (Unix.select fds [] [] slice)
       with Unix.Unix_error (Unix.EINTR, _, _) -> ());
      loop ()
    end
    else if !open_out_fd || !open_err_fd || Option.is_none !child_status then begin
      if !open_out_fd then close_fd out_r;
      if !open_err_fd then close_fd err_r;
      open_out_fd := false;
      open_err_fd := false;
      (try Unix.kill (-pid) Sys.sigkill with Unix.Unix_error _ -> ());
      (try Unix.kill pid Sys.sigkill with Unix.Unix_error _ -> ());
      (if Option.is_none !child_status then
         try ignore (Unix.waitpid [] pid) with Unix.Unix_error _ -> ());
      Alcotest.fail
        (Printf.sprintf
           "the command did not finish within %.0fs and was killed:\n\
            %s\n\
            --- stdout ---\n\
            %s\n\
            --- stderr ---\n\
            %s"
           timeout cmd (Buffer.contents buf_out) (Buffer.contents buf_err))
    end
  in
  loop ();
  (Buffer.contents buf_out, Buffer.contents buf_err, Option.get !child_status)

let status_string = function
  | Unix.WEXITED n -> Printf.sprintf "exit %d" n
  | Unix.WSIGNALED n -> Printf.sprintf "signal %d" n
  | Unix.WSTOPPED n -> Printf.sprintf "stop signal %d" n

let clip limit s =
  if String.length s <= limit then s
  else
    Printf.sprintf "[first %d of %d bytes omitted]\n%s"
      (String.length s - limit)
      (String.length s)
      (String.sub s (String.length s - limit) limit)

let tail limit s =
  if String.length s <= limit then s
  else
    Printf.sprintf "[showing last %d of %d bytes]\n%s" limit (String.length s)
      (String.sub s (String.length s - limit) limit)

let first_diff a b =
  let n = min (String.length a) (String.length b) in
  let rec go i =
    if i >= n then if String.length a = String.length b then None else Some i
    else if a.[i] = b.[i] then go (i + 1)
    else Some i
  in
  go 0

let around s i =
  let start = max 0 (i - 80) in
  let stop = min (String.length s) (i + 80) in
  String.sub s start (stop - start)

(* Checks a process result without swallowing the process's fate: a
   non-zero exit or a signal is reported with its stderr and partial
   stdout even when the stdout matched, and an output mismatch on exit 0
   still carries stderr alongside the first differing bytes. *)
let check_run ?(expected_exit = 0) what (out, err, status) expected =
  match status with
  | Unix.WEXITED code when code = expected_exit ->
      if out <> expected then
        let diff = first_diff expected out in
        let at =
          match diff with
          | Some i -> i
          | None -> min (String.length expected) (String.length out)
        in
        let context =
          match diff with
          | Some _ ->
              Printf.sprintf
                "first difference at byte %d\n\
                 expected around it: %S\n\
                 got around it:      %S\n"
                at (around expected at) (around out at)
          | None -> ""
        in
        Alcotest.failf
          "%s: stdout mismatch (%s, stderr %d bytes; expected %d bytes, got %d \
           bytes)\n\
           %s--- stderr ---\n\
           %s\n\
           --- expected tail ---\n\
           %s\n\
           --- stdout tail ---\n\
           %s"
          what (status_string status) (String.length err)
          (String.length expected) (String.length out) context (clip 16384 err)
          (tail 8192 expected) (tail 8192 out)
  | _ ->
      Alcotest.failf
        "%s: expected process status %s, got %s\n\
         --- stderr ---\n\
         %s\n\
         --- stdout tail (expected %d bytes) ---\n\
         %s"
        what
        (status_string (Unix.WEXITED expected_exit))
        (status_string status) (clip 32768 err) (String.length expected)
        (tail 16384 out)

let check_status ?(expected = 0) what (out, err, status) =
  match status with
  | Unix.WEXITED code when code = expected -> ()
  | _ ->
      Alcotest.failf
        "%s: expected exit %d, got %s\n--- stderr ---\n%s\n--- stdout ---\n%s"
        what expected (status_string status) (clip 32768 err) (tail 16384 out)

(* Runs [f] with fd 1 and fd 2 redirected to fresh temporary files — a
   file rather than a pipe, so a child tool's output never fills a pipe
   buffer nobody is draining. Both OCaml stdio channels are flushed on
   entry and exit and descriptors restored before returning. *)
let capture_io_result (f : unit -> 'a) : ('a, exn) result * string * string =
  Stdlib.flush Stdlib.stdout;
  Stdlib.flush Stdlib.stderr;
  let out_path = Filename.temp_file "emo-test-stdout-" ".log" in
  let err_path = Filename.temp_file "emo-test-stderr-" ".log" in
  let out_w = Unix.openfile out_path [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
  let err_w = Unix.openfile err_path [ Unix.O_WRONLY; Unix.O_TRUNC ] 0o600 in
  let saved_out = Unix.dup Unix.stdout in
  let saved_err = Unix.dup Unix.stderr in
  let read_file path =
    let ic = open_in_bin path in
    let n = in_channel_length ic in
    let s = really_input_string ic n in
    close_in ic;
    s
  in
  let cleanup () =
    Stdlib.flush Stdlib.stdout;
    Stdlib.flush Stdlib.stderr;
    (try Unix.dup2 saved_out Unix.stdout with Unix.Unix_error _ -> ());
    (try Unix.dup2 saved_err Unix.stderr with Unix.Unix_error _ -> ());
    (try Unix.close saved_out with Unix.Unix_error _ -> ());
    (try Unix.close saved_err with Unix.Unix_error _ -> ());
    (try Unix.close out_w with Unix.Unix_error _ -> ());
    try Unix.close err_w with Unix.Unix_error _ -> ()
  in
  Unix.dup2 out_w Unix.stdout;
  Unix.dup2 err_w Unix.stderr;
  Unix.close out_w;
  Unix.close err_w;
  let result =
    Fun.protect ~finally:cleanup (fun () ->
        match f () with v -> Ok v | exception exn -> Error exn)
  in
  let out_text = read_file out_path and err_text = read_file err_path in
  (try Sys.remove out_path with _ -> ());
  (try Sys.remove err_path with _ -> ());
  (result, out_text, err_text)

let capture_io (f : unit -> 'a) : 'a * string * string =
  match capture_io_result f with
  | Ok v, out, err -> (v, out, err)
  | Error exn, _, _ -> raise exn

(* Runs an in-process build with its compiler and subprocess diagnostics
   captured per case: on the expected exit code the build's progress
   chatter is discarded, and on any other exit code (or exception) the
   failure message carries what cc, erlc, ocamlopt or the emitter wrote. *)
let check_build ?(label = "build") ?(expected = 0) (f : unit -> int) : unit =
  match capture_io_result f with
  | Ok code, _, _ when code = expected -> ()
  | Ok code, out, err ->
      Alcotest.failf
        "%s: expected build exit %d, got exit %d\n\
         --- build stderr ---\n\
         %s\n\
         --- build stdout ---\n\
         %s"
        label expected code (clip 65536 err) (tail 32768 out)
  | Error exn, out, err ->
      Alcotest.failf
        "%s: build raised %s\n\
         --- build stderr ---\n\
         %s\n\
         --- build stdout ---\n\
         %s"
        label (Printexc.to_string exn) (clip 65536 err) (tail 32768 out)

(* Copies a source tree into a fresh directory, keeping modes and
   skipping dot entries — the compiler's own .emo-build scratch is local
   state, never package content. The test shards run concurrently in one
   sandbox, so a case that builds an example in place gets its own copy
   instead of racing another shard's .emo-build in the shared tree. *)
let copy_tree ~(src : string) ~(dst : string) : unit =
  let copy_file s d =
    let ic = open_in_bin s in
    Fun.protect
      ~finally:(fun () -> close_in_noerr ic)
      (fun () ->
        let oc = open_out_bin d in
        Fun.protect
          ~finally:(fun () -> close_out_noerr oc)
          (fun () ->
            let buf = Bytes.create 65536 in
            let rec go () =
              let n = input ic buf 0 (Bytes.length buf) in
              if n > 0 then begin
                output oc buf 0 n;
                go ()
              end
            in
            go ()))
  in
  let rec go src dst =
    let mode = (Unix.stat src).Unix.st_perm in
    (try Unix.mkdir dst mode with Unix.Unix_error (Unix.EEXIST, _, _) -> ());
    Array.iter
      (fun entry ->
        if String.length entry > 0 && entry.[0] <> '.' then
          let s = Filename.concat src entry in
          let d = Filename.concat dst entry in
          match (Unix.stat s).Unix.st_kind with
          | Unix.S_DIR -> go s d
          | Unix.S_REG ->
              copy_file s d;
              Unix.chmod d (Unix.stat s).Unix.st_perm
          | _ -> ())
      (Sys.readdir src)
  in
  go src dst

(* Parallel sharding for the Alcotest suites: `EMO_TEST_SHARD=i/n`
   (1 <= i <= n) keeps the cases whose position in the suite-wide
   sequence — groups in order, cases in order — is congruent to i - 1
   mod n. Numbering across groups (rather than inside each) keeps the
   shards balanced: every case of a small group lands in one shard
   under per-group modulo, piling the short groups onto the first
   shards. An unset or malformed value keeps the whole suite. *)
let sharded (suite : (string * 'a list) list) : (string * 'a list) list =
  match Sys.getenv_opt "EMO_TEST_SHARD" with
  | None -> suite
  | Some spec -> (
      match String.split_on_char '/' (String.trim spec) with
      | [ i; n ] -> (
          match (int_of_string_opt i, int_of_string_opt n) with
          | Some i, Some n when n > 0 && i >= 1 && i <= n ->
              let position = ref 0 in
              List.map
                (fun (name, cases) ->
                  ( name,
                    List.filter
                      (fun _ ->
                        let at = !position in
                        incr position;
                        at mod n = i - 1)
                      cases ))
                suite
          | _ -> suite)
      | _ -> suite)
