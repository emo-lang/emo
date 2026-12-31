let tc name f = Alcotest.test_case name `Quick f

(* True when the wait aborted instead of returning. *)
let aborts f = match f () with _ -> false | exception _ -> true

let deadline_tests =
  [
    tc "a command that finishes returns its streams and status" (fun () ->
        let out, err, status =
          Emo_test_support.run_cmd "echo out; echo err >&2"
        in
        Alcotest.(check string) "stdout" "out\n" out;
        Alcotest.(check string) "stderr" "err\n" err;
        Alcotest.(check bool) "exit status" true (status = Unix.WEXITED 0));
    tc "a command that never finishes is killed at the deadline" (fun () ->
        let started = Unix.gettimeofday () in
        let aborted =
          aborts (fun () -> Emo_test_support.run_cmd ~timeout:1.0 "sleep 30")
        in
        let elapsed = Unix.gettimeofday () -. started in
        (* The abort is the deadline's own signature — the helper gives up
           only after the wall-clock budget runs out — and the elapsed
           upper bound rules out riding out `sleep 30`'s natural end. No
           lower bound: a wall clock that steps mid-wait (a VM's sync is
           exactly that) shrinks the measured span without anything
           having gone wrong. *)
        Alcotest.(check bool) "aborted" true aborted;
        Alcotest.(check bool)
          "at the deadline, not at the command's own end" true (elapsed < 15.0));
    tc "the deadline kills the whole process group" (fun () ->
        (* The shell exits at once, but its backgrounded child outlives it
           holding the pipe open — the shape that hangs a runner with no
           deadline. Only a group kill reaches that child. *)
        let marker = Printf.sprintf "deadline-orphan-%d" (Unix.getpid ()) in
        let cmd =
          Printf.sprintf "sh -c 'sleep 2; echo late > %s' & echo started" marker
        in
        let aborted =
          aborts (fun () -> Emo_test_support.run_cmd ~timeout:1.0 cmd)
        in
        Alcotest.(check bool) "aborted" true aborted;
        Unix.sleepf 2.5;
        Alcotest.(check bool)
          "the backgrounded child was killed too" false (Sys.file_exists marker));
    tc "closing stdout and stderr early cannot escape the deadline" (fun () ->
        let started = Unix.gettimeofday () in
        let aborted =
          aborts (fun () ->
              Emo_test_support.run_cmd ~timeout:1.0 "exec 1>&- 2>&-; sleep 30")
        in
        let elapsed = Unix.gettimeofday () -. started in
        Alcotest.(check bool) "aborted" true aborted;
        Alcotest.(check bool) "bounded by the deadline" true (elapsed < 15.0));
  ]

let helper_tests =
  [
    tc "check_run accepts exit 0 with matching stdout" (fun () ->
        Emo_test_support.check_run "echo"
          (Emo_test_support.run_cmd "printf hello")
          "hello");
    tc "check_run fails a non-zero exit even when stdout matches" (fun () ->
        let aborted =
          aborts (fun () ->
              Emo_test_support.check_run "short node"
                (Emo_test_support.run_cmd "printf hi; echo crash >&2; exit 1")
                "hi")
        in
        Alcotest.(check bool) "refused" true aborted);
    tc "check_run fails a signal even when stdout matches" (fun () ->
        let aborted =
          aborts (fun () ->
              Emo_test_support.check_run "signalled"
                (Emo_test_support.run_cmd "kill -KILL $$")
                "")
        in
        Alcotest.(check bool) "refused" true aborted);
    tc "capture_io returns both streams and restores descriptors" (fun () ->
        let v, out, err =
          Emo_test_support.capture_io (fun () ->
              Printf.printf "out text";
              prerr_endline "err line";
              42)
        in
        Alcotest.(check int) "value" 42 v;
        Alcotest.(check string) "stdout" "out text" out;
        Alcotest.(check string) "stderr" "err line\n" err;
        let _, out2, err2 =
          Emo_test_support.capture_io (fun () ->
              ignore (Sys.command "echo child-out; echo child-err >&2"))
        in
        Alcotest.(check string) "child stdout captured" "child-out\n" out2;
        Alcotest.(check string) "child stderr captured" "child-err\n" err2);
    tc "check_build fails non-zero exit and passes expected exit" (fun () ->
        Emo_test_support.check_build (fun () -> 0);
        let aborted =
          aborts (fun () ->
              Emo_test_support.check_build (fun () ->
                  prerr_endline "cc: synthetic error";
                  70))
        in
        Alcotest.(check bool) "refused" true aborted);
  ]

let () =
  Alcotest.run ~bail:true "emo_test_support"
    [ ("deadline", deadline_tests); ("helpers", helper_tests) ]
