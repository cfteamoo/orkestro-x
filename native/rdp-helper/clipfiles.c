// Clipboard file transfer for the Orkestro RDP helper (MS-RDPECLIP file streams).
//
// Server → Mac:
//   1. The server's format list contains "FileGroupDescriptorW" → request it.
//   2. The answer is a FILEDESCRIPTORW array → announce the files to the parent (FILES).
//   3. The parent decides when to download (small sets automatically, large ones on request)
//      and sends a target folder (FDOWNLOAD). Files are fetched in 64 KB pieces, several asked
//      for ahead, with FileContents requests and written there, with progress (FPROGRESS).
//   4. FDONE tells the parent to put the files on the Mac clipboard.
// Mac → server:
//   1. The parent sends the paths copied in Finder (FLOCAL); folders are expanded.
//   2. We offer "FileGroupDescriptorW"; the server asks for the descriptor list and then
//      pulls file contents (size / ranges) while pasting, which we read from disk.
//
// Parent messages (see proto.h): 10 FILES, 11 FPROGRESS, 12 FDONE, 13 FERROR.
// FERROR carries an error code ("write-failed"…); the app shows it in the chosen language.

#include "clipfiles.h"
#include "compose.h"
#include "proto.h"

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <time.h>
#include <unistd.h>

#include <freerdp/channels/cliprdr.h>
#include <freerdp/utils/cliprdr_utils.h>
#include <winpr/file.h>
#include <winpr/shell.h>
#include <winpr/string.h>

#define MAX_LOCAL 4096
#define PROGRESS_STEP (1024 * 1024)

enum { DIR_DOWNLOAD = 0, DIR_UPLOAD = 1 };

static pthread_mutex_t g_lock = PTHREAD_MUTEX_INITIALIZER;

static void send_progress(int direction, UINT32 index, UINT32 count, uint64_t done, uint64_t total) {
  uint8_t b[25];
  b[0] = (uint8_t)direction;
  put_be32(b + 1, index);
  put_be32(b + 5, count);
  put_be64(b + 9, done);
  put_be64(b + 17, total);
  send_msg(11, b, sizeof(b));
}

static void send_error(const char* msg) { send_msg(13, msg, (uint32_t)strlen(msg)); }

/** mkdir -p for the parent folders of path (path itself excluded). The folders above the
    download folder exist and, in the sandbox, may answer "not permitted" instead of "exists":
    every level is tried, and opening the file afterwards tells whether it worked. */
static void make_parents(const char* path) {
  char buf[PATH_MAX];
  snprintf(buf, sizeof(buf), "%s", path);
  for (char* p = buf + 1; *p; p++) {
    if (*p == '/') {
      *p = 0;
      (void)mkdir(buf, 0755);
      *p = '/';
    }
  }
}

// =====================================================================================
// Server → Mac
// =====================================================================================
//
// Two sets at a time: the one the server announced last (g_rem), and the one being downloaded
// (g_dl), which is its own from cf_download() on. A server that can lock its clipboard
// (CB_CAN_LOCK_CLIPDATA) keeps a locked set until we let it go, whatever is copied after it, on
// the server or on the Mac: the download goes on. Without a lock the set is gone with the next
// copy: one on the server ends the download, one on the Mac is told to the server after it
// (cf_hold_local_copy).
//
// Pieces are asked for ahead. One at a time, each cost a round trip in which nothing came: at a
// ping of 350 ms a file crawled. How much is on the way follows the speed: about a second's worth,
// so that the picture of the session doesn't wait long behind a file.

typedef struct {
  char* rel;     // safe relative path, NULL = unsafe name (skipped)
  uint64_t size;
  BOOL haveSize;
  BOOL dir;
} RemoteEntry;

typedef struct {
  RemoteEntry* e;
  UINT32 n;
  UINT32 lock; // clipDataId, 0 = not locked
} RemoteSet;

/** A file with pieces on the way. */
typedef struct {
  BOOL used;
  UINT32 index;
  int fd;
  UINT32 waiting; // pieces on the way
  BOOL asked;     // all of it has been asked for
} OpenFile;

typedef struct {
  BOOL used;
  BOOL sizeOnly;
  UINT32 stream, index, cb;
  uint64_t pos, at; // at: when it was asked for (ms)
} Piece;

#define PIECE (64 * 1024)
#define MIN_AHEAD (256 * 1024)
#define MAX_AHEAD (4 * 1024 * 1024)
#define MAX_PIECES (MAX_AHEAD / PIECE)
#define RATE_SLOTS 16

static RemoteSet g_rem = {0};
static BOOL g_fgd_pending = FALSE;
static BOOL g_can_lock = FALSE;      // the server locks its clipboard
static BOOL g_lock_failed = FALSE;   // …but gave a locked set up after a copy on the Mac
static UINT32 g_lock_id = 0;
static UINT32 g_stream = 0;

static BOOL g_downloading = FALSE;
static RemoteSet g_dl = {0};
static char g_dl_dir[PATH_MAX];
static UINT32 g_dl_i = 0;            // the file being asked for
static uint64_t g_dl_pos = 0;        // asked for up to here in it
static BOOL g_dl_wait_size = FALSE;  // its size is on the way: nothing to ask for before that
static uint64_t g_dl_total = 0, g_dl_done = 0;
static uint64_t g_dl_started = 0, g_dl_told = 0; // ms: begun, progress last sent
static BOOL g_dl_mac_copied = FALSE; // something was copied on the Mac meanwhile
static BOOL g_held = FALSE;          // …and the server is told after the download
static Piece g_pieces[MAX_PIECES];
static OpenFile g_open[MAX_PIECES];
static uint64_t g_on_way = 0;
// Speed: bytes that came in each slot of 1/8 s.
static uint64_t g_slot_at[RATE_SLOTS], g_slot_bytes[RATE_SLOTS];
static uint64_t g_min_rtt = 0;

static uint64_t now_ms(void) {
  struct timespec t;
  clock_gettime(CLOCK_MONOTONIC, &t);
  return (uint64_t)t.tv_sec * 1000 + (uint64_t)t.tv_nsec / 1000000;
}

/** All of it, at its place in the file. */
static BOOL write_at(int fd, const BYTE* p, size_t n, uint64_t pos) {
  while (n) {
    ssize_t w = pwrite(fd, p, n, (off_t)pos);
    if (w < 0 && errno == EINTR) continue;
    if (w <= 0) return FALSE;
    p += w;
    n -= (size_t)w;
    pos += (uint64_t)w;
  }
  return TRUE;
}

static void free_set(RemoteSet* s) {
  for (UINT32 i = 0; i < s->n; i++) free(s->e[i].rel);
  free(s->e);
  memset(s, 0, sizeof(*s));
}

static void lock_set(CliprdrClientContext* clip, UINT32 id, BOOL lock) {
  if (!id || !clip) return;
  if (lock) {
    CLIPRDR_LOCK_CLIPBOARD_DATA l;
    memset(&l, 0, sizeof(l));
    l.common.msgType = CB_LOCK_CLIPDATA;
    l.clipDataId = id;
    if (clip->ClientLockClipboardData) (void)clip->ClientLockClipboardData(clip, &l);
  } else {
    CLIPRDR_UNLOCK_CLIPBOARD_DATA u;
    memset(&u, 0, sizeof(u));
    u.common.msgType = CB_UNLOCK_CLIPDATA;
    u.clipDataId = id;
    if (clip->ClientUnlockClipboardData) (void)clip->ClientUnlockClipboardData(clip, &u);
  }
}

/** With the lock held: the download is over, well or not. Returns the lock to let go of (0 = none). */
static UINT32 end_download_locked(void) {
  for (int i = 0; i < MAX_PIECES; i++) {
    if (g_open[i].used) close(g_open[i].fd);
    g_open[i].used = FALSE;
    g_pieces[i].used = FALSE;
  }
  g_on_way = 0;
  g_downloading = FALSE;
  UINT32 id = g_dl.lock;
  free_set(&g_dl);
  return id;
}

/** After end_download_locked(), without the lock: tell why (NULL = the user stopped it), let the
    server's set go, and tell the server what was copied on the Mac meanwhile. */
static void download_over(CliprdrClientContext* clip, UINT32 id, const char* error) {
  pthread_mutex_lock(&g_lock);
  BOOL held = g_held;
  g_held = FALSE;
  char text[256];
  snprintf(text, sizeof(text), "copy: download %s%s, %llu of %llu bytes in %llu ms%s%s", error ? "failed: " : "stopped",
           error ? error : "", (unsigned long long)g_dl_done, (unsigned long long)g_dl_total,
           (unsigned long long)(now_ms() - g_dl_started), id ? ", locked" : ", not locked",
           g_dl_mac_copied ? ", copied on the Mac meanwhile" : "");
  pthread_mutex_unlock(&g_lock);
  send_log(text);
  if (error) send_error(error);
  lock_set(clip, id, FALSE);
  if (held) cf_send_held_copy(clip);
}

static void forget_server_locks_locked(void);

void cf_reset(void) {
  pthread_mutex_lock(&g_lock);
  (void)end_download_locked();
  free_set(&g_rem);
  g_fgd_pending = FALSE;
  g_can_lock = g_lock_failed = g_held = FALSE;
  forget_server_locks_locked();
  pthread_mutex_unlock(&g_lock);
}

void cf_server_can_lock(BOOL can) {
  pthread_mutex_lock(&g_lock);
  g_can_lock = can;
  pthread_mutex_unlock(&g_lock);
}

BOOL cf_hold_local_copy(void) {
  pthread_mutex_lock(&g_lock);
  BOOL hold = g_downloading && (!g_dl.lock || g_lock_failed);
  if (g_downloading) g_dl_mac_copied = TRUE;
  if (hold) g_held = TRUE;
  pthread_mutex_unlock(&g_lock);
  return hold;
}

/** Server file name ("dir\\file") → safe relative path ("dir/file"), or NULL. */
static char* safe_rel(const WCHAR* name) {
  char* s = ConvertWCharNToUtf8Alloc(name, 260, NULL);
  if (!s || !s[0]) {
    free(s);
    return NULL;
  }
  for (char* p = s; *p; p++)
    if (*p == '\\') *p = '/';
  if (s[0] == '/' || strstr(s, "../") || !strcmp(s, "..") ||
      (strlen(s) >= 3 && !strcmp(s + strlen(s) - 3, "/.."))) {
    free(s);
    return NULL;
  }
  return s;
}

static UINT32 files_format(const CLIPRDR_FORMAT_LIST* list) {
  for (UINT32 i = 0; i < list->numFormats; i++) {
    const char* n = list->formats[i].formatName;
    if (n && !strcmp(n, "FileGroupDescriptorW")) return list->formats[i].formatId;
  }
  return 0;
}

void cf_new_server_copy(CliprdrClientContext* clip, const CLIPRDR_FORMAT_LIST* list) {
  BOOL files = files_format(list) != 0;
  pthread_mutex_lock(&g_lock);
  // Without a lock the files being downloaded went with the clipboard they were on.
  BOOL lost = g_downloading && !g_dl.lock;
  UINT32 dl = lost ? end_download_locked() : 0;
  UINT32 old = g_rem.lock;
  free_set(&g_rem);
  UINT32 id = 0;
  if (files && g_can_lock) {
    if (++g_lock_id == 0) g_lock_id = 1;
    id = g_rem.lock = g_lock_id;
  }
  g_fgd_pending = files;
  g_held = FALSE; // the server's copy is the last one now: one held back is not sent over it
  pthread_mutex_unlock(&g_lock);
  lock_set(clip, id, TRUE);
  lock_set(clip, old, FALSE);
  if (lost) download_over(clip, dl, "server-changed");
}

BOOL cf_on_server_format_list(CliprdrClientContext* clip, const CLIPRDR_FORMAT_LIST* list) {
  UINT32 id = files_format(list);
  if (!id) return FALSE;
  CLIPRDR_FORMAT_DATA_REQUEST req;
  memset(&req, 0, sizeof(req));
  req.common.msgType = CB_FORMAT_DATA_REQUEST;
  req.requestedFormatId = id;
  (void)clip->ClientFormatDataRequest(clip, &req);
  return TRUE;
}

BOOL cf_on_data_response(const CLIPRDR_FORMAT_DATA_RESPONSE* resp) {
  pthread_mutex_lock(&g_lock);
  if (!g_fgd_pending) {
    pthread_mutex_unlock(&g_lock);
    return FALSE;
  }
  g_fgd_pending = FALSE;

  FILEDESCRIPTORW* arr = NULL;
  UINT32 count = 0;
  if (resp->common.msgFlags != CB_RESPONSE_OK || !resp->requestedFormatData ||
      cliprdr_parse_file_list(resp->requestedFormatData, resp->common.dataLen, &arr, &count) != CHANNEL_RC_OK) {
    pthread_mutex_unlock(&g_lock);
    send_error("list-unreadable");
    return TRUE;
  }

  for (UINT32 i = 0; i < g_rem.n; i++) free(g_rem.e[i].rel);
  free(g_rem.e);
  g_rem.e = (RemoteEntry*)calloc(count ? count : 1, sizeof(RemoteEntry));
  g_rem.n = g_rem.e ? count : 0;
  // The list is sized from the names themselves: a name of 259 characters outside Latin takes
  // up to three bytes each in UTF-8, and a line that did not fit used to be left out.
  size_t cap = 256, used = 0;
  for (UINT32 i = 0; i < g_rem.n; i++) {
    const FILEDESCRIPTORW* fd = &arr[i];
    RemoteEntry* e = &g_rem.e[i];
    e->rel = safe_rel(fd->cFileName);
    e->dir = (fd->dwFlags & FD_ATTRIBUTES) && (fd->dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY);
    e->haveSize = (fd->dwFlags & FD_FILESIZE) != 0;
    e->size = ((uint64_t)fd->nFileSizeHigh << 32) | fd->nFileSizeLow;
    // "<0|1>\t<size, up to 20 digits>\t<name>\n"
    if (e->rel) cap += strlen(e->rel) + 32;
  }
  char* text = (char*)malloc(cap);
  for (UINT32 i = 0; i < g_rem.n; i++) {
    const RemoteEntry* e = &g_rem.e[i];
    if (text && e->rel) {
      int n = snprintf(text + used, cap - used, "%d\t%llu\t%s\n", e->dir ? 1 : 0, (unsigned long long)e->size, e->rel);
      if (n > 0 && (size_t)n < cap - used) used += (size_t)n;
    }
  }
  free(arr);
  pthread_mutex_unlock(&g_lock);
  if (text) {
    send_msg(10, text, (uint32_t)used);
    free(text);
  }
  return TRUE;
}

static void request_contents(CliprdrClientContext* clip, const Piece* p, UINT32 lock, BOOL* failed) {
  CLIPRDR_FILE_CONTENTS_REQUEST req;
  memset(&req, 0, sizeof(req));
  req.common.msgType = CB_FILECONTENTS_REQUEST;
  req.streamId = p->stream;
  req.listIndex = p->index;
  req.dwFlags = p->sizeOnly ? FILECONTENTS_SIZE : FILECONTENTS_RANGE;
  req.nPositionLow = (UINT32)(p->pos & 0xFFFFFFFFu);
  req.nPositionHigh = (UINT32)(p->pos >> 32);
  req.cbRequested = p->sizeOnly ? 8 : p->cb;
  req.haveClipDataId = lock != 0;
  req.clipDataId = lock;
  if (clip->ClientFileContentsRequest(clip, &req) != CHANNEL_RC_OK) *failed = TRUE;
}

/** Bytes to have on the way: what came in about a second (longer on a line with a longer round
    trip), within limits. It starts with little and grows with what comes. */
static uint64_t ahead_locked(uint64_t now) {
  uint64_t span = 2 * g_min_rtt;
  if (span < 1000) span = 1000;
  if (span > 2000) span = 2000;
  uint64_t came = 0;
  for (int i = 0; i < RATE_SLOTS; i++)
    if (g_slot_bytes[i] && now - g_slot_at[i] * 125 <= span) came += g_slot_bytes[i];
  return came < MIN_AHEAD ? MIN_AHEAD : came > MAX_AHEAD ? MAX_AHEAD : came;
}

static void count_bytes_locked(uint64_t now, uint64_t n) {
  uint64_t slot = now / 125;
  int i = (int)(slot % RATE_SLOTS);
  if (g_slot_at[i] != slot) {
    g_slot_at[i] = slot;
    g_slot_bytes[i] = 0;
  }
  g_slot_bytes[i] += n;
}

static OpenFile* open_file_locked(UINT32 index) {
  for (int i = 0; i < MAX_PIECES; i++)
    if (g_open[i].used && g_open[i].index == index) return &g_open[i];
  return NULL;
}

static void close_if_done_locked(OpenFile* f) {
  if (!f || !f->used || !f->asked || f->waiting) return;
  close(f->fd);
  f->used = FALSE;
}

/** With the lock held: the next pieces to ask for, into `out` (room for MAX_PIECES). Opens the files
    they belong to. Returns an error code, or NULL. */
static const char* next_pieces_locked(Piece* out, int* n) {
  uint64_t now = now_ms(), ahead = ahead_locked(now);
  while (g_dl_i < g_dl.n && !g_dl_wait_size && g_on_way < ahead) {
    RemoteEntry* e = &g_dl.e[g_dl_i];
    if (!e->rel || e->dir) {
      g_dl_i++;
      continue;
    }
    Piece* p = NULL;
    for (int i = 0; i < MAX_PIECES && !p; i++)
      if (!g_pieces[i].used) p = &g_pieces[i];
    if (!p) return NULL;
    OpenFile* f = open_file_locked(g_dl_i);
    if (!f) {
      for (int i = 0; i < MAX_PIECES && !f; i++)
        if (!g_open[i].used) f = &g_open[i];
      if (!f) return NULL;
      char path[PATH_MAX];
      snprintf(path, sizeof(path), "%s/%s", g_dl_dir, e->rel);
      make_parents(path);
      int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
      if (fd < 0) return "create-failed";
      memset(f, 0, sizeof(*f));
      f->used = TRUE;
      f->index = g_dl_i;
      f->fd = fd;
      g_dl_pos = 0;
    }
    if (e->haveSize && g_dl_pos >= e->size) { // empty, or all of it is on the way
      f->asked = TRUE;
      close_if_done_locked(f);
      g_dl_i++;
      continue;
    }
    memset(p, 0, sizeof(*p));
    p->used = TRUE;
    p->stream = ++g_stream;
    p->index = g_dl_i;
    p->at = now;
    if (!e->haveSize) {
      p->sizeOnly = TRUE;
      g_dl_wait_size = TRUE;
    } else {
      uint64_t left = e->size - g_dl_pos;
      p->pos = g_dl_pos;
      p->cb = (UINT32)(left < PIECE ? left : PIECE);
      g_dl_pos += p->cb;
      g_on_way += p->cb;
    }
    f->waiting++;
    out[(*n)++] = *p;
  }
  return NULL;
}

/** With the lock held: everything has come. */
static BOOL complete_locked(void) {
  if (g_dl_i < g_dl.n || g_dl_wait_size) return FALSE;
  for (int i = 0; i < MAX_PIECES; i++)
    if (g_pieces[i].used) return FALSE;
  return TRUE;
}

/** Asks for more, or ends the download. Called with the lock held, returns without it. `out` holds
    `n` pieces to ask for already. */
static void go_on(CliprdrClientContext* clip, Piece* out, int n) {
  const char* error = next_pieces_locked(out, &n);
  if (error) {
    UINT32 id = end_download_locked();
    pthread_mutex_unlock(&g_lock);
    download_over(clip, id, error);
    return;
  }
  if (complete_locked()) {
    char dir[PATH_MAX], text[128];
    snprintf(dir, sizeof(dir), "%s", g_dl_dir);
    uint64_t took = now_ms() - g_dl_started;
    // Small ones are not worth a line in the log.
    text[0] = 0;
    if (g_dl_done >= PROGRESS_STEP)
      snprintf(text, sizeof(text), "copy: downloaded %llu bytes in %llu ms", (unsigned long long)g_dl_done,
               (unsigned long long)took);
    BOOL held = g_held;
    g_held = FALSE;
    UINT32 id = end_download_locked();
    pthread_mutex_unlock(&g_lock);
    if (text[0]) send_log(text);
    send_msg(12, dir, (uint32_t)strlen(dir));
    lock_set(clip, id, FALSE);
    if (held) cf_send_held_copy(clip);
    return;
  }
  UINT32 lock = g_dl.lock;
  pthread_mutex_unlock(&g_lock);
  BOOL failed = FALSE;
  for (int i = 0; i < n && !failed; i++) request_contents(clip, &out[i], lock, &failed);
  if (failed) {
    pthread_mutex_lock(&g_lock);
    BOOL mine = g_downloading;
    UINT32 id = mine ? end_download_locked() : 0;
    pthread_mutex_unlock(&g_lock);
    if (mine) download_over(clip, id, "request-failed");
  }
}

void cf_download(CliprdrClientContext* clip, const char* dir) {
  pthread_mutex_lock(&g_lock);
  if (!clip || g_downloading) {
    pthread_mutex_unlock(&g_lock);
    return;
  }
  if (g_rem.n == 0) {
    // The server has copied something else since the files were announced.
    pthread_mutex_unlock(&g_lock);
    send_error("server-changed");
    return;
  }
  snprintf(g_dl_dir, sizeof(g_dl_dir), "%s", dir);
  g_dl = g_rem; // from here on this set is the download's
  memset(&g_rem, 0, sizeof(g_rem));
  g_downloading = TRUE;
  g_dl_i = 0;
  g_dl_pos = g_dl_done = g_dl_total = g_on_way = 0;
  g_dl_wait_size = FALSE;
  g_dl_mac_copied = g_held = FALSE;
  g_dl_started = now_ms();
  g_dl_told = 0;
  g_min_rtt = 0;
  memset(g_slot_bytes, 0, sizeof(g_slot_bytes));
  for (UINT32 i = 0; i < g_dl.n; i++) {
    RemoteEntry* e = &g_dl.e[i];
    if (!e->rel) continue;
    if (e->dir) {
      char path[PATH_MAX];
      snprintf(path, sizeof(path), "%s/%s/", g_dl_dir, e->rel);
      make_parents(path);
    } else if (e->haveSize) {
      g_dl_total += e->size;
    }
  }
  Piece out[MAX_PIECES];
  go_on(clip, out, 0);
}

void cf_dismiss(CliprdrClientContext* clip) {
  pthread_mutex_lock(&g_lock);
  if (g_downloading) {
    UINT32 id = end_download_locked();
    pthread_mutex_unlock(&g_lock);
    download_over(clip, id, NULL);
    return;
  }
  UINT32 id = g_rem.lock;
  free_set(&g_rem);
  pthread_mutex_unlock(&g_lock);
  lock_set(clip, id, FALSE);
}

UINT cf_on_file_contents_response(CliprdrClientContext* clip, const CLIPRDR_FILE_CONTENTS_RESPONSE* resp) {
  pthread_mutex_lock(&g_lock);
  Piece* p = NULL;
  for (int i = 0; g_downloading && i < MAX_PIECES && !p; i++)
    if (g_pieces[i].used && g_pieces[i].stream == resp->streamId) p = &g_pieces[i];
  if (!p) { // of a download that was stopped
    pthread_mutex_unlock(&g_lock);
    return CHANNEL_RC_OK;
  }
  if (resp->common.msgFlags != CB_RESPONSE_OK) {
    // Locked, and still gone after a copy on the Mac: this server is told of such copies only
    // after a download from now on.
    if (g_dl.lock && g_dl_mac_copied) g_lock_failed = TRUE;
    UINT32 id = end_download_locked();
    pthread_mutex_unlock(&g_lock);
    download_over(clip, id, "server-refused");
    return CHANNEL_RC_OK;
  }
  uint64_t now = now_ms();
  uint64_t rtt = now - p->at;
  if (!g_min_rtt || rtt < g_min_rtt) g_min_rtt = rtt ? rtt : 1;
  RemoteEntry* e = &g_dl.e[p->index];
  OpenFile* f = open_file_locked(p->index);
  Piece out[MAX_PIECES + 1];
  int n = 0;

  if (p->sizeOnly) {
    uint64_t size = 0;
    if (resp->cbRequested >= 8 && resp->requestedData) {
      for (int i = 7; i >= 0; i--) size = (size << 8) | resp->requestedData[i]; // little-endian
    }
    e->size = size;
    e->haveSize = TRUE;
    g_dl_total += size;
    g_dl_wait_size = FALSE;
    p->used = FALSE;
    if (f) f->waiting--;
  } else {
    UINT32 got = resp->requestedData ? resp->cbRequested : 0;
    if (got > p->cb) got = p->cb;
    if (got && (!f || !write_at(f->fd, resp->requestedData, got, p->pos))) {
      UINT32 id = end_download_locked();
      pthread_mutex_unlock(&g_lock);
      download_over(clip, id, "write-failed");
      return CHANNEL_RC_OK;
    }
    g_dl_done += got;
    count_bytes_locked(now, got);
    if (got && got < p->cb) { // part of the piece: the rest is asked for again
      g_on_way -= got;
      p->pos += got;
      p->cb -= got;
      p->stream = ++g_stream;
      p->at = now;
      out[n++] = *p;
    } else { // all of it, or the file ends here (it got shorter on the server)
      g_on_way -= p->cb;
      p->used = FALSE;
      if (f) {
        f->waiting--;
        close_if_done_locked(f);
      }
    }
    if (g_dl_done >= g_dl_total || now - g_dl_told >= 100) {
      g_dl_told = now;
      send_progress(DIR_DOWNLOAD, p->index, g_dl.n, g_dl_done, g_dl_total);
    }
  }
  go_on(clip, out, n);
  return CHANNEL_RC_OK;
}

// =====================================================================================
// Mac → server
// =====================================================================================

typedef struct {
  char* abs;
  uint64_t size;
  BOOL dir;
  FILE* fp;
  uint64_t served;
} LocalEntry;

static LocalEntry* g_loc = NULL;
static FILEDESCRIPTORW* g_loc_fd = NULL;
static UINT32 g_loc_n = 0, g_loc_cap = 0;
static BOOL g_loc_cut = FALSE; // the list was cut at MAX_LOCAL entries
static uint64_t g_up_total = 0, g_up_done = 0, g_up_reported = 0;
#define SERVE_MAX (1024 * 1024) // most bytes in one answer

// The server locks our set as we lock its own, and may go on asking for files of a set that is no
// longer on the Mac clipboard. Those are refused, as they were without locks: the same number in
// the list is another file now.
#define LOCKS 64
static uint32_t g_loc_gen = 1; // changes with every set
static struct {
  UINT32 id;
  uint32_t gen; // the set it locks, 0 = unused
} g_srv_locks[LOCKS];
static int g_srv_lock_last = 0;

static void forget_server_locks_locked(void) { memset(g_srv_locks, 0, sizeof(g_srv_locks)); }

static void clear_local_locked(void) {
  g_loc_gen = g_loc_gen == UINT32_MAX ? 1 : g_loc_gen + 1;
  for (UINT32 i = 0; i < g_loc_n; i++) {
    if (g_loc[i].fp) fclose(g_loc[i].fp);
    free(g_loc[i].abs);
  }
  free(g_loc);
  free(g_loc_fd);
  g_loc = NULL;
  g_loc_fd = NULL;
  g_loc_n = g_loc_cap = 0;
  g_loc_cut = FALSE;
  g_up_total = g_up_done = g_up_reported = 0;
}

static BOOL add_entry_locked(const char* abs, const char* rel, BOOL dir, uint64_t size) {
  if (g_loc_n >= MAX_LOCAL) {
    g_loc_cut = TRUE;
    return FALSE;
  }
  if (g_loc_n == g_loc_cap) {
    UINT32 cap = g_loc_cap ? g_loc_cap * 2 : 32;
    LocalEntry* l = (LocalEntry*)realloc(g_loc, cap * sizeof(LocalEntry));
    FILEDESCRIPTORW* f = (FILEDESCRIPTORW*)realloc(g_loc_fd, cap * sizeof(FILEDESCRIPTORW));
    if (!l || !f) {
      if (l) g_loc = l;
      if (f) g_loc_fd = f;
      return FALSE;
    }
    g_loc = l;
    g_loc_fd = f;
    g_loc_cap = cap;
  }
  LocalEntry* e = &g_loc[g_loc_n];
  memset(e, 0, sizeof(*e));
  e->abs = strdup(abs);
  e->dir = dir;
  e->size = dir ? 0 : size;

  FILEDESCRIPTORW* fd = &g_loc_fd[g_loc_n];
  memset(fd, 0, sizeof(*fd));
  // FD_PROGRESSUI: Windows shows its own copy progress dialog while pasting.
  fd->dwFlags = FD_ATTRIBUTES | FD_FILESIZE | FD_PROGRESSUI;
  fd->dwFileAttributes = dir ? FILE_ATTRIBUTE_DIRECTORY : FILE_ATTRIBUTE_NORMAL;
  fd->nFileSizeHigh = (DWORD)(e->size >> 32);
  fd->nFileSizeLow = (DWORD)(e->size & 0xFFFFFFFFu);
  char* whole = ork_compose(rel);
  ConvertUtf8ToWChar(whole ? whole : rel, fd->cFileName, 259);
  free(whole);
  g_up_total += e->size;
  g_loc_n++;
  return TRUE;
}

/** Add a path; folders are expanded recursively ("folder\\sub\\file" names). */
static void add_path_locked(const char* abs, const char* rel) {
  struct stat st;
  if (stat(abs, &st) != 0) return;
  if (S_ISDIR(st.st_mode)) {
    if (!add_entry_locked(abs, rel, TRUE, 0)) return;
    DIR* d = opendir(abs);
    if (!d) return;
    struct dirent* de;
    while ((de = readdir(d))) {
      if (!strcmp(de->d_name, ".") || !strcmp(de->d_name, "..") || !strcmp(de->d_name, ".DS_Store")) continue;
      char cabs[PATH_MAX], crel[PATH_MAX];
      snprintf(cabs, sizeof(cabs), "%s/%s", abs, de->d_name);
      snprintf(crel, sizeof(crel), "%s\\%s", rel, de->d_name);
      add_path_locked(cabs, crel);
    }
    closedir(d);
  } else if (S_ISREG(st.st_mode)) {
    add_entry_locked(abs, rel, FALSE, (uint64_t)st.st_size);
  }
}

BOOL cf_set_local_files(const char* lines, size_t len) {
  pthread_mutex_lock(&g_lock);
  clear_local_locked();
  char* buf = (char*)malloc(len + 1);
  if (buf) {
    memcpy(buf, lines, len);
    buf[len] = 0;
    for (char* line = strtok(buf, "\n"); line; line = strtok(NULL, "\n")) {
      if (!line[0]) continue;
      const char* base = strrchr(line, '/');
      add_path_locked(line, base ? base + 1 : line);
    }
    free(buf);
  }
  BOOL have = g_loc_n > 0;
  BOOL cut = g_loc_cut;
  pthread_mutex_unlock(&g_lock);
  // More than MAX_LOCAL files and folders: the server gets the first ones only, and the app says so.
  if (cut) send_error("too-many-files");
  return have;
}

BOOL cf_has_local_files(void) {
  pthread_mutex_lock(&g_lock);
  BOOL have = g_loc_n > 0;
  pthread_mutex_unlock(&g_lock);
  return have;
}

void cf_clear_local_files(void) {
  pthread_mutex_lock(&g_lock);
  clear_local_locked();
  pthread_mutex_unlock(&g_lock);
}

UINT cf_on_server_lock(CliprdrClientContext* clip, const CLIPRDR_LOCK_CLIPBOARD_DATA* lock) {
  (void)clip;
  pthread_mutex_lock(&g_lock);
  g_srv_lock_last = (g_srv_lock_last + 1) % LOCKS;
  g_srv_locks[g_srv_lock_last].id = lock->clipDataId;
  g_srv_locks[g_srv_lock_last].gen = g_loc_gen;
  pthread_mutex_unlock(&g_lock);
  return CHANNEL_RC_OK;
}

UINT cf_on_server_unlock(CliprdrClientContext* clip, const CLIPRDR_UNLOCK_CLIPBOARD_DATA* unlock) {
  (void)clip;
  pthread_mutex_lock(&g_lock);
  for (int i = 0; i < LOCKS; i++)
    if (g_srv_locks[i].id == unlock->clipDataId) g_srv_locks[i].gen = 0;
  pthread_mutex_unlock(&g_lock);
  return CHANNEL_RC_OK;
}

/** With the lock held: the request is for a set that the Mac clipboard no longer holds. */
static BOOL old_set_locked(const CLIPRDR_FILE_CONTENTS_REQUEST* req) {
  if (!req->haveClipDataId) return FALSE;
  for (int i = 0; i < LOCKS; i++)
    if (g_srv_locks[i].gen && g_srv_locks[i].id == req->clipDataId) return g_srv_locks[i].gen != g_loc_gen;
  return FALSE;
}

BOOL cf_on_data_request(CliprdrClientContext* clip, const CLIPRDR_FORMAT_DATA_REQUEST* req) {
  if (req->requestedFormatId != CF_LOCAL_FGD_ID) return FALSE;
  BYTE* data = NULL;
  UINT32 len = 0;
  pthread_mutex_lock(&g_lock);
  // The list the server gets now is what its last lock stands for (the set may have changed since).
  if (g_srv_locks[g_srv_lock_last].gen) g_srv_locks[g_srv_lock_last].gen = g_loc_gen;
  UINT rc = g_loc_n ? cliprdr_serialize_file_list(g_loc_fd, g_loc_n, &data, &len) : ERROR_INVALID_DATA;
  g_up_done = g_up_reported = 0;
  for (UINT32 i = 0; i < g_loc_n; i++) g_loc[i].served = 0;
  pthread_mutex_unlock(&g_lock);

  CLIPRDR_FORMAT_DATA_RESPONSE resp;
  memset(&resp, 0, sizeof(resp));
  resp.common.msgType = CB_FORMAT_DATA_RESPONSE;
  if (rc == CHANNEL_RC_OK) {
    resp.common.msgFlags = CB_RESPONSE_OK;
    resp.common.dataLen = len;
    resp.requestedFormatData = data;
  } else {
    resp.common.msgFlags = CB_RESPONSE_FAIL;
  }
  (void)clip->ClientFormatDataResponse(clip, &resp);
  free(data);
  return TRUE;
}

static UINT respond(CliprdrClientContext* clip, UINT32 stream, BOOL ok, const BYTE* data, UINT32 n) {
  CLIPRDR_FILE_CONTENTS_RESPONSE r;
  memset(&r, 0, sizeof(r));
  r.common.msgType = CB_FILECONTENTS_RESPONSE;
  r.common.msgFlags = ok ? CB_RESPONSE_OK : CB_RESPONSE_FAIL;
  r.streamId = stream;
  r.cbRequested = ok ? n : 0;
  r.requestedData = ok ? data : NULL;
  return clip->ClientFileContentsResponse(clip, &r);
}

UINT cf_on_file_contents_request(CliprdrClientContext* clip, const CLIPRDR_FILE_CONTENTS_REQUEST* req) {
  pthread_mutex_lock(&g_lock);
  if (req->listIndex >= g_loc_n || old_set_locked(req)) {
    pthread_mutex_unlock(&g_lock);
    return respond(clip, req->streamId, FALSE, NULL, 0);
  }
  LocalEntry* e = &g_loc[req->listIndex];

  if (req->dwFlags & FILECONTENTS_SIZE) {
    BYTE b[8];
    for (int i = 0; i < 8; i++) b[i] = (BYTE)(e->size >> (8 * i)); // little-endian
    pthread_mutex_unlock(&g_lock);
    return respond(clip, req->streamId, TRUE, b, 8);
  }
  if (e->dir) {
    pthread_mutex_unlock(&g_lock);
    return respond(clip, req->streamId, FALSE, NULL, 0);
  }

  uint64_t pos = ((uint64_t)req->nPositionHigh << 32) | req->nPositionLow;
  UINT32 cb = req->cbRequested > SERVE_MAX ? SERVE_MAX : req->cbRequested;
  BYTE* buf = (BYTE*)malloc(cb ? cb : 1);
  size_t n = 0;
  if (!e->fp) e->fp = fopen(e->abs, "rb");
  if (buf && e->fp && fseeko(e->fp, (off_t)pos, SEEK_SET) == 0) n = fread(buf, 1, cb, e->fp);
  BOOL ok = buf && e->fp && (n > 0 || cb == 0 || pos >= e->size);

  // Progress: bytes the server has pulled so far.
  if (ok && pos + n > e->served) {
    g_up_done += pos + n - e->served;
    e->served = pos + n;
  }
  BOOL fileDone = e->served >= e->size;
  if (fileDone && e->fp) {
    fclose(e->fp);
    e->fp = NULL;
  }
  BOOL report = ok && (fileDone || g_up_done - g_up_reported >= PROGRESS_STEP);
  if (report) g_up_reported = g_up_done;
  UINT32 index = req->listIndex, count = g_loc_n;
  uint64_t done = g_up_done, total = g_up_total;
  pthread_mutex_unlock(&g_lock);

  if (report) send_progress(DIR_UPLOAD, index, count, done, total);
  UINT rc = respond(clip, req->streamId, ok, buf, (UINT32)n);
  free(buf);
  return rc;
}
