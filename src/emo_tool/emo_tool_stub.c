#include <caml/mlvalues.h>
#include <caml/alloc.h>
#include <caml/memory.h>
#include <caml/unixsupport.h>
#include <errno.h>
#include <time.h>

CAMLprim value emo_tool_monotonic(value v_unit) {
  CAMLparam1(v_unit);
  struct timespec ts;
  if (clock_gettime(CLOCK_MONOTONIC, &ts) < 0)
    unix_error(errno, "clock_gettime", Nothing);
  CAMLreturn(caml_copy_double((double)ts.tv_sec + (double)ts.tv_nsec / 1e9));
}
