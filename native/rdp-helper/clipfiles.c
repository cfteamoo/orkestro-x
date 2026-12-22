// Clipboard file transfer for the Orkestro RDP helper (MS-RDPECLIP file streams).
//
// Server → Mac:
//   1. The server's format list contains "FileGroupDescriptorW" → request it.
//   2. The answer is a FILEDESCRIPTORW array → announce the files to the parent (FILES).
//   3. The parent decides when to download (small sets automatically, large ones on request)
//      and sends a target folder (FDOWNLOAD). Files are fetched one by one in 256 KB
//      chunks with FileContents requests and written there, with progress (FPROGRESS).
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
#include <limits.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/types.h>
#include <unistd.h>

#include <freerdp/channels/cliprdr.h>
#include <freerdp/utils/cliprdr_utils.h>
#include <winpr/file.h>
#include <winpr/shell.h>
#include <winpr/string.h>

#define CHUNK (256 * 1024)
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

typedef struct {
  char* rel; // relative path with '/' separators (NULL if unsafe: skipped)
  uint64_t size;
  BOOL haveSize;
  BOOL dir;
} RemoteEntry;

static RemoteEntry* g_rem = NULL;
static UINT32 g_rem_n = 0;
static BOOL g_fgd_pending = FALSE;

static BOOL g_downloading = FALSE;
static char g_dl_dir[PATH_MAX];
static UINT32 g_dl_i = 0;
static FILE* g_dl_fp = NULL;
static uint64_t g_dl_pos = 0;
static BOOL g_dl_size_req = FALSE;
static UINT32 g_stream = 0;
static uint64_t g_dl_done = 0, g_dl_total = 0;

static void free_remote_locked(void) {
  for (UINT32 i = 0; i < g_rem_n; i++) free(g_rem[i].rel);
  free(g_rem);
  g_rem = NULL;
  g_rem_n = 0;
}

static void abort_download_locked(void) {
  if (g_dl_fp) fclose(g_dl_fp);
  g_dl_fp = NULL;
  g_downloading = FALSE;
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

BOOL cf_on_server_format_list(CliprdrClientContext* clip, const CLIPRDR_FORMAT_LIST* list) {
  UINT32 id = 0;
  for (UINT32 i = 0; i < list->numFormats; i++) {
    const char* n = list->formats[i].formatName;
    if (n && !strcmp(n, "FileGroupDescriptorW")) {
      id = list->formats[i].formatId;
      break;
    }
  }
  pthread_mutex_lock(&g_lock);
  // The server's clipboard changed: whatever was being downloaded is stale.
  if (g_downloading) {
    abort_download_locked();
    send_error("server-changed");
  }
  free_remote_locked();
  g_fgd_pending = id != 0;
  pthread_mutex_unlock(&g_lock);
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

  g_rem = (RemoteEntry*)calloc(count ? count : 1, sizeof(RemoteEntry));
  g_rem_n = g_rem ? count : 0;
  // The list is sized from the names themselves: a name of 259 characters outside Latin takes
  // up to three bytes each in UTF-8, and a line that did not fit used to be left out.
  size_t cap = 256, used = 0;
  for (UINT32 i = 0; i < g_rem_n; i++) {
    const FILEDESCRIPTORW* fd = &arr[i];
    RemoteEntry* e = &g_rem[i];
    e->rel = safe_rel(fd->cFileName);
    e->dir = (fd->dwFlags & FD_ATTRIBUTES) && (fd->dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY);
    e->haveSize = (fd->dwFlags & FD_FILESIZE) != 0;
    e->size = ((uint64_t)fd->nFileSizeHigh << 32) | fd->nFileSizeLow;
    // "<0|1>\t<size, up to 20 digits>\t<name>\n"
    if (e->rel) cap += strlen(e->rel) + 32;
  }
  char* text = (char*)malloc(cap);
  for (UINT32 i = 0; i < g_rem_n; i++) {
    const RemoteEntry* e = &g_rem[i];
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

static void request_contents(CliprdrClientContext* clip, UINT32 stream, UINT32 index, BOOL sizeOnly, uint64_t pos,
                             UINT32 cb) {
  CLIPRDR_FILE_CONTENTS_REQUEST req;
  memset(&req, 0, sizeof(req));
  req.common.msgType = CB_FILECONTENTS_REQUEST;
  req.streamId = stream;
  req.listIndex = index;
  req.dwFlags = sizeOnly ? FILECONTENTS_SIZE : FILECONTENTS_RANGE;
  req.nPositionLow = (UINT32)(pos & 0xFFFFFFFFu);
  req.nPositionHigh = (UINT32)(pos >> 32);
  req.cbRequested = sizeOnly ? 8 : cb;
  if (clip->ClientFileContentsRequest(clip, &req) != CHANNEL_RC_OK) send_error("request-failed");
}

typedef struct {
  BOOL send;
  UINT32 stream, index, cb;
  BOOL sizeOnly;
  uint64_t pos;
  BOOL done;
} NextStep;

/** With the lock held: move to the next file that needs data. Fills what to request next. */
static NextStep advance_locked(void) {
  NextStep step = {0};
  while (g_dl_i < g_rem_n) {
    RemoteEntry* e = &g_rem[g_dl_i];
    if (!e->rel || e->dir) {
      g_dl_i++;
      continue;
    }
    char path[PATH_MAX];
    snprintf(path, sizeof(path), "%s/%s", g_dl_dir, e->rel);
    make_parents(path);
    g_dl_fp = fopen(path, "wb");
    if (!g_dl_fp) {
      abort_download_locked();
      send_error("create-failed");
      return step;
    }
    g_dl_pos = 0;
    if (e->haveSize && e->size == 0) { // empty file: nothing to fetch
      fclose(g_dl_fp);
      g_dl_fp = NULL;
      g_dl_i++;
      continue;
    }
    step.send = TRUE;
    step.stream = ++g_stream;
    step.index = g_dl_i;
    step.sizeOnly = !e->haveSize;
    g_dl_size_req = step.sizeOnly;
    step.pos = 0;
    step.cb = (UINT32)(e->size < CHUNK ? e->size : CHUNK);
    return step;
  }
  g_downloading = FALSE;
  step.done = TRUE;
  return step;
}

static void run_step(CliprdrClientContext* clip, NextStep s) {
  if (s.done) send_msg(12, g_dl_dir, (uint32_t)strlen(g_dl_dir));
  else if (s.send) request_contents(clip, s.stream, s.index, s.sizeOnly, s.pos, s.cb);
}

void cf_download(CliprdrClientContext* clip, const char* dir) {
  pthread_mutex_lock(&g_lock);
  if (!clip || g_rem_n == 0 || g_downloading) {
    pthread_mutex_unlock(&g_lock);
    return;
  }
  snprintf(g_dl_dir, sizeof(g_dl_dir), "%s", dir);
  g_downloading = TRUE;
  g_dl_i = 0;
  g_dl_done = 0;
  g_dl_total = 0;
  for (UINT32 i = 0; i < g_rem_n; i++) {
    RemoteEntry* e = &g_rem[i];
    if (!e->rel) continue;
    if (e->dir) {
      char path[PATH_MAX];
      snprintf(path, sizeof(path), "%s/%s/", g_dl_dir, e->rel);
      make_parents(path);
    } else {
      g_dl_total += e->size;
    }
  }
  NextStep s = advance_locked();
  pthread_mutex_unlock(&g_lock);
  run_step(clip, s);
}

void cf_dismiss(void) {
  pthread_mutex_lock(&g_lock);
  abort_download_locked();
  free_remote_locked();
  pthread_mutex_unlock(&g_lock);
}

UINT cf_on_file_contents_response(CliprdrClientContext* clip, const CLIPRDR_FILE_CONTENTS_RESPONSE* resp) {
  pthread_mutex_lock(&g_lock);
  if (!g_downloading || resp->streamId != g_stream || g_dl_i >= g_rem_n) {
    pthread_mutex_unlock(&g_lock);
    return CHANNEL_RC_OK;
  }
  if (resp->common.msgFlags != CB_RESPONSE_OK) {
    abort_download_locked();
    pthread_mutex_unlock(&g_lock);
    send_error("server-refused");
    return CHANNEL_RC_OK;
  }
  RemoteEntry* e = &g_rem[g_dl_i];
  NextStep s = {0};

  if (g_dl_size_req) {
    uint64_t size = 0;
    if (resp->cbRequested >= 8 && resp->requestedData) {
      for (int i = 7; i >= 0; i--) size = (size << 8) | resp->requestedData[i]; // little-endian
    }
    e->size = size;
    e->haveSize = TRUE;
    g_dl_total += size;
    g_dl_size_req = FALSE;
    if (size == 0) {
      fclose(g_dl_fp);
      g_dl_fp = NULL;
      g_dl_i++;
      s = advance_locked();
    } else {
      s.send = TRUE;
      s.stream = ++g_stream;
      s.index = g_dl_i;
      s.cb = (UINT32)(size < CHUNK ? size : CHUNK);
    }
  } else {
    size_t n = resp->cbRequested;
    if (n && resp->requestedData && fwrite(resp->requestedData, 1, n, g_dl_fp) != n) {
      abort_download_locked();
      pthread_mutex_unlock(&g_lock);
      send_error("write-failed");
      return CHANNEL_RC_OK;
    }
    g_dl_pos += n;
    g_dl_done += n;
    send_progress(DIR_DOWNLOAD, g_dl_i, g_rem_n, g_dl_done, g_dl_total);
    if (n == 0 || g_dl_pos >= e->size) {
      fclose(g_dl_fp);
      g_dl_fp = NULL;
      g_dl_i++;
      s = advance_locked();
    } else {
      uint64_t left = e->size - g_dl_pos;
      s.send = TRUE;
      s.stream = ++g_stream;
      s.index = g_dl_i;
      s.pos = g_dl_pos;
      s.cb = (UINT32)(left < CHUNK ? left : CHUNK);
    }
  }
  pthread_mutex_unlock(&g_lock);
  run_step(clip, s);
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

static void clear_local_locked(void) {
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

BOOL cf_on_data_request(CliprdrClientContext* clip, const CLIPRDR_FORMAT_DATA_REQUEST* req) {
  if (req->requestedFormatId != CF_LOCAL_FGD_ID) return FALSE;
  BYTE* data = NULL;
  UINT32 len = 0;
  pthread_mutex_lock(&g_lock);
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
  if (req->listIndex >= g_loc_n) {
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
  UINT32 cb = req->cbRequested > 4 * CHUNK ? 4 * CHUNK : req->cbRequested;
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
