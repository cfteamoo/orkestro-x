#include "csandbox.h"

#include <stdio.h>

#ifdef __APPLE__

#include <stdint.h>

// libSystem's sandbox call (declared here: <sandbox.h> marks it deprecated and may go away, the
// function is what the system's own tools use). With flags 0 the profile is the rules' text.
// The RDP helper does the same (native/rdp-helper/box.c).
extern int sandbox_init(const char *profile, uint64_t flags, char **errorbuf);
extern void sandbox_free_error(char *errorbuf);

int orx_sandbox_apply(const char *profile, char *err, unsigned long errlen) {
  char *why = NULL;
  int rc = sandbox_init(profile, 0, &why);
  if (rc != 0) {
    if (err && errlen) snprintf(err, errlen, "%s", why ? why : "sandbox_init failed");
    if (why) sandbox_free_error(why);
    return rc;
  }
  return 0;
}

int orx_sandbox_available(void) { return 1; }

#else

int orx_sandbox_apply(const char *profile, char *err, unsigned long errlen) {
  (void)profile;
  if (err && errlen) snprintf(err, errlen, "no sandbox on this system");
  return -1;
}

int orx_sandbox_available(void) { return 0; }

#endif
