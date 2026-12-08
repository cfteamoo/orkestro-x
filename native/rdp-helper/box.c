#include "box.h"

#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#ifdef __APPLE__

#include <limits.h>
#include <netdb.h>
#include <netinet/in.h>
#include <stdint.h>
#include <sys/socket.h>
#include <sys/types.h>
#include <unistd.h>

// libSystem's sandbox call (declared here: <sandbox.h> marks it deprecated and may go away, the
// function is what the system's own tools use). With flags 0 the profile is the rules' text.
extern int sandbox_init(const char* profile, uint64_t flags, char** errorbuf);
extern void sandbox_free_error(char* errorbuf);

typedef struct {
  char* s;
  size_t len, cap;
  int failed;
} Text;

static void text_add(Text* t, const char* piece) {
  size_t n = strlen(piece);
  if (t->failed) return;
  if (t->len + n + 1 > t->cap) {
    size_t cap = (t->cap ? t->cap * 2 : 2048) + n;
    char* s = (char*)realloc(t->s, cap);
    if (!s) {
      t->failed = 1;
      return;
    }
    t->s = s;
    t->cap = cap;
  }
  memcpy(t->s + t->len, piece, n + 1);
  t->len += n;
}

// A path as a quoted string of the profile language.
static void text_add_quoted(Text* t, const char* path) {
  char one[3] = {0, 0, 0};
  text_add(t, "\"");
  for (const char* p = path; *p; p++) {
    if (*p == '"' || *p == '\\') {
      one[0] = '\\';
      one[1] = *p;
    } else {
      one[0] = *p;
      one[1] = 0;
    }
    text_add(t, one);
  }
  text_add(t, "\"");
}

// The path with links resolved (the sandbox compares real paths: /var is /private/var).
// A folder that does not exist yet keeps its name under its resolved parent.
static void real_path(const char* path, char* out, size_t outlen) {
  char buf[PATH_MAX];
  if (realpath(path, buf)) {
    snprintf(out, outlen, "%s", buf);
    return;
  }
  char copy[PATH_MAX];
  snprintf(copy, sizeof(copy), "%s", path);
  char* slash = strrchr(copy, '/');
  if (slash && slash != copy) {
    *slash = 0;
    if (realpath(copy, buf)) {
      snprintf(out, outlen, "%s/%s", buf, slash + 1);
      return;
    }
  }
  snprintf(out, outlen, "%s", path);
}

static void add_subpath(Text* t, const char* path) {
  char real[PATH_MAX];
  real_path(path, real, sizeof(real));
  text_add(t, " (subpath ");
  text_add_quoted(t, real);
  text_add(t, ")");
}

static void add_home_subpath(Text* t, const char* home, const char* rel) {
  char path[PATH_MAX];
  snprintf(path, sizeof(path), "%s/%s", home, rel);
  text_add(t, " (subpath ");
  text_add_quoted(t, path);
  text_add(t, ")");
}

static char* build_profile(const char* writable, const char* hidden, const char* own, int port) {
  Text t = {0};
  char home[PATH_MAX] = "";
  const char* h = getenv("HOME");
  if (h && h[0] == '/') real_path(h, home, sizeof(home));

  text_add(&t, "(version 1)\n(allow default)\n");

  // Writing: nowhere but the folder for files copied on a server and FreeRDP's own folder.
  text_add(&t, "(deny file-write*)\n(allow file-write*");
  if (writable && writable[0]) add_subpath(&t, writable);
  if (home[0]) add_home_subpath(&t, home, ".config/freerdp");
  // The per-user cache folder of the system (/var/folders/…/C): system frameworks such as
  // audio keep their caches there.
  char cache[PATH_MAX] = "";
  if (confstr(_CS_DARWIN_USER_CACHE_DIR, cache, sizeof(cache)) > 1) {
    size_t n = strlen(cache);
    if (n > 1 && cache[n - 1] == '/') cache[n - 1] = 0;
    add_subpath(&t, cache);
  }
  text_add(&t, " (literal \"/dev/null\") (literal \"/dev/dtracehelper\"))\n");

  // Reading: nothing of the user's. The home folders (the user's and everyone else's), other
  // disks and network folders, the temporary folders and the system keychains are closed; what
  // the app names in `hidden` is closed wherever it lies.
  text_add(&t, "(deny file-read*");
  if (hidden) {
    char line[PATH_MAX];
    const char* p = hidden;
    while (*p) {
      size_t n = strcspn(p, "\n");
      if (n > 0 && n < sizeof(line)) {
        memcpy(line, p, n);
        line[n] = 0;
        add_subpath(&t, line);
      }
      p += n;
      if (*p == '\n') p++;
    }
  }
  if (home[0]) add_subpath(&t, home);
  char tmp[PATH_MAX] = "";
  if (confstr(_CS_DARWIN_USER_TEMP_DIR, tmp, sizeof(tmp)) > 1) {
    size_t n = strlen(tmp);
    if (n > 1 && tmp[n - 1] == '/') tmp[n - 1] = 0;
    add_subpath(&t, tmp);
  }
  text_add(&t, " (subpath \"/Users\") (subpath \"/Volumes\") (subpath \"/Network\") (subpath \"/net\")"
               " (subpath \"/private/tmp\") (subpath \"/private/var/tmp\") (subpath \"/Library/Keychains\")"
               " (subpath \"/private/var/db/sudo\"))\n");
  // Open again: the clipboard folder (the app puts copies of the files copied on the Mac there,
  // files from a server land there), the helper's own folder with its libraries, FreeRDP's
  // folder, and two things system frameworks read at start.
  text_add(&t, "(allow file-read*");
  if (writable && writable[0]) add_subpath(&t, writable);
  if (own && own[0]) add_subpath(&t, own);
  if (cache[0]) add_subpath(&t, cache);
  if (home[0]) {
    add_home_subpath(&t, home, ".config/freerdp");
    add_home_subpath(&t, home, "Library/Audio");
    char cf[PATH_MAX];
    snprintf(cf, sizeof(cf), "%s/.CFUserTextEncoding", home);
    text_add(&t, " (literal ");
    text_add_quoted(&t, cf);
    text_add(&t, ")");
  }
  text_add(&t, ")\n");

  // Network: out to the server's port only (TCP, and UDP for RDP's own UDP transport), to a
  // Kerberos server (port 88: sign-in in a domain), and to the system's name lookup. No
  // listening, no other ports, no sockets of programs on this Mac (the SSH agent, say).
  // The sandbox can tell ports apart, not addresses.
  if (port > 0 && port < 65536) {
    char rule[512];
    snprintf(rule, sizeof(rule),
             "(deny network*)\n(allow network-outbound (remote tcp \"*:%d\") (remote udp \"*:%d\")"
             " (remote tcp \"*:88\") (remote udp \"*:88\") (literal \"/private/var/run/mDNSResponder\"))\n",
             port, port);
    text_add(&t, rule);
  }

  // No other programs, no requests to other apps, no keychain.
  text_add(&t,
           "(deny process-exec*)\n(deny process-fork)\n(deny appleevent-send)\n(deny lsopen)\n"
           "(deny mach-lookup (global-name \"com.apple.SecurityServer\") (global-name \"com.apple.securityd.xpc\")"
           " (global-name \"com.apple.coreservices.launchservicesd\") (global-name \"com.apple.coreservices.appleevents\")"
           " (global-name \"com.apple.pasteboard.1\"))\n");
  if (t.failed) {
    free(t.s);
    return NULL;
  }
  return t.s;
}

int box_apply(const char* writable, const char* hidden, const char* own, int port, char* err, size_t errlen) {
  char* profile = build_profile(writable, hidden, own, port);
  if (!profile) {
    snprintf(err, errlen, "out of memory");
    return 0;
  }
  char* why = NULL;
  int rc = sandbox_init(profile, 0, &why);
  free(profile);
  if (rc != 0) {
    snprintf(err, errlen, "%s", why ? why : "sandbox_init failed");
    if (why) sandbox_free_error(why);
    return 0;
  }
  return 1;
}

static int check(const char* what, int ok) {
  fprintf(stderr, "box selftest: %s: %s\n", what, ok ? "ok" : "FAILED");
  return ok ? 0 : 1;
}

// Connect to the first address that answers (port 0: the port in the addresses). 0 = connected.
static int try_connect(const struct addrinfo* list, int port) {
  for (const struct addrinfo* a = list; a; a = a->ai_next) {
    struct sockaddr_storage addr;
    if (a->ai_addrlen > sizeof(addr)) continue;
    memcpy(&addr, a->ai_addr, a->ai_addrlen);
    if (port) {
      if (a->ai_family == AF_INET) ((struct sockaddr_in*)&addr)->sin_port = htons((uint16_t)port);
      else if (a->ai_family == AF_INET6) ((struct sockaddr_in6*)&addr)->sin6_port = htons((uint16_t)port);
      else continue;
    }
    int s = socket(a->ai_family, SOCK_STREAM, 0);
    if (s < 0) continue;
    int rc = connect(s, (struct sockaddr*)&addr, a->ai_addrlen);
    close(s);
    if (rc == 0) return 0;
  }
  return -1;
}

static int can_open(const char* path, const char* mode) {
  FILE* f = fopen(path, mode);
  if (f) fclose(f);
  return f != NULL;
}

int box_selftest(const char* writable, const char* hidden_file, const char* outside_file, const char* home_file,
                 const char* own) {
  char err[512] = "";
  char hidden_dir[PATH_MAX];
  snprintf(hidden_dir, sizeof(hidden_dir), "%s", hidden_file);
  char* slash = strrchr(hidden_dir, '/');
  if (slash) *slash = 0;

  int bad = 0;
  bad += check("the hidden file is readable before the sandbox", can_open(hidden_file, "r"));
  bad += check("a file in the home folder is readable before the sandbox", can_open(home_file, "r"));
  if (!box_apply(writable, hidden_dir, own, 443, err, sizeof(err))) {
    fprintf(stderr, "box selftest: sandbox not applied: %s\n", err);
    return 1;
  }
  char inside[PATH_MAX], prefs[PATH_MAX], ssh[PATH_MAX];
  const char* home = getenv("HOME");
  snprintf(inside, sizeof(inside), "%s/written-inside", writable);
  snprintf(prefs, sizeof(prefs), "%s/Library/Preferences/.GlobalPreferences.plist", home ? home : "");
  snprintf(ssh, sizeof(ssh), "%s/.ssh", home ? home : "");

  bad += check("a hidden folder cannot be read", !can_open(hidden_file, "r"));
  bad += check("~/Library cannot be read", !can_open(prefs, "r"));
  bad += check("~/.ssh cannot be listed", access(ssh, R_OK) != 0);
  bad += check("a file in the home folder cannot be read", !can_open(home_file, "r"));
  bad += check("a system file can be read", can_open("/etc/hosts", "r"));
  char staged[PATH_MAX];
  snprintf(staged, sizeof(staged), "%s/staged", writable);
  bad += check("a file put into the clipboard folder can be read", can_open(staged, "r"));
  char self[PATH_MAX];
  snprintf(self, sizeof(self), "%s/orkestro-rdp-helper", own);
  bad += check("the helper's own folder can be read", can_open(self, "r"));
  bad += check("the clipboard folder can be written", can_open(inside, "w"));
  bad += check("nothing else can be written", !can_open(outside_file, "w"));
  pid_t child = fork();
  if (child == 0) _exit(0);
  bad += check("no other process can be started", child < 0);
  struct addrinfo hints, *res = NULL;
  memset(&hints, 0, sizeof(hints));
  hints.ai_socktype = SOCK_STREAM;
  int dns = getaddrinfo("example.com", "443", &hints, &res);
  bad += check("server names still resolve", dns == 0);
  // The sandbox was applied for port 443: that one connects, another one is refused.
  bad += check("the server's port can be reached", dns == 0 && try_connect(res, 0) == 0);
  bad += check("another port cannot be reached", dns == 0 && try_connect(res, 80) != 0);
  if (res) freeaddrinfo(res);
  int ls = socket(AF_INET, SOCK_STREAM, 0);
  struct sockaddr_in any;
  memset(&any, 0, sizeof(any));
  any.sin_family = AF_INET;
  any.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  int listening = ls >= 0 && bind(ls, (struct sockaddr*)&any, sizeof(any)) == 0 && listen(ls, 1) == 0;
  if (ls >= 0) close(ls);
  bad += check("nothing can listen for connections", !listening);
  return bad ? 1 : 0;
}

#else

int box_apply(const char* writable, const char* hidden, const char* own, int port, char* err, size_t errlen) {
  (void)port;
  (void)writable;
  (void)hidden;
  (void)own;
  (void)err;
  (void)errlen;
  return 1;
}

int box_selftest(const char* writable, const char* hidden_file, const char* outside_file, const char* home_file,
                 const char* own) {
  (void)home_file;
  (void)own;
  (void)writable;
  (void)hidden_file;
  (void)outside_file;
  return 0;
}

#endif
