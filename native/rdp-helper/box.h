// Isolation of the helper (macOS sandbox). The helper reads what a server sends; if a flaw in
// that code is ever used against it, the process must not be able to reach the saved passwords
// or change anything on the Mac.
#ifndef ORK_BOX_H
#define ORK_BOX_H

#include <stddef.h>

// Put the process into the sandbox. From then on it cannot be undone.
//   writable: the one folder the helper may write to (files copied on a server land there);
//   hidden:   folders it may not read, separated by '\n' (the app's connections and key).
//   own:      the folder of the helper itself (its libraries), which stays readable.
// Besides `hidden` the profile closes every home folder, other disks, network folders and the
// temporary folders for reading: of the user's files the helper sees only what the app has put
// into `writable`. It forbids every other write, starting programs, and asking other apps to
// do things.
// Returns 1 when the sandbox is on, 0 with a text in err when it could not be set up.
// On systems other than macOS: returns 1 and does nothing.
//   port:     the server's port — the only one (besides Kerberos' 88 and the name lookup) the helper may
//             connect to; it may not listen at all.
int box_apply(const char* writable, const char* hidden, const char* own, int port, char* err, size_t errlen);

// Build check on the Mac: applies the sandbox and tries what must and must not work.
// Returns the process exit code.
int box_selftest(const char* writable, const char* hidden_file, const char* outside_file, const char* home_file,
                 const char* own);

#endif
