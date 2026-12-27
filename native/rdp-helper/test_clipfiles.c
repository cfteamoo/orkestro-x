// Tests for clipfiles.c with a fake cliprdr channel (no RDP server needed).
// Build and run: bash native/rdp-helper/test.sh

#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include <freerdp/channels/cliprdr.h>
#include <freerdp/utils/cliprdr_utils.h>
#include <winpr/file.h>
#include <winpr/shell.h>
#include <winpr/string.h>

#include "clipfiles.h"
#include "compose.h"

// ---- captured parent messages ----
static char g_files_msg[8192];
static char g_done_msg[1024];
static char g_error_msg[1024];
static char g_log[1024];
static int g_progress_count = 0;
static unsigned long long g_last_done = 0, g_last_total = 0;

void send_msg(uint8_t type, const void* payload, uint32_t len) {
  const char* p = (const char*)payload;
  if (type == 10) snprintf(g_files_msg, sizeof(g_files_msg), "%.*s", (int)len, p);
  if (type == 12) snprintf(g_done_msg, sizeof(g_done_msg), "%.*s", (int)len, p);
  if (type == 13) snprintf(g_error_msg, sizeof(g_error_msg), "%.*s", (int)len, p);
  if (type == 11) {
    const unsigned char* b = (const unsigned char*)payload;
    unsigned long long d = 0, t = 0;
    for (int i = 0; i < 8; i++) d = (d << 8) | b[9 + i];
    for (int i = 0; i < 8; i++) t = (t << 8) | b[17 + i];
    g_last_done = d;
    g_last_total = t;
    g_progress_count++;
  }
}
void send_log(const char* s) { snprintf(g_log, sizeof(g_log), "%s", s); }
static int g_held_sent = 0;
void cf_send_held_copy(CliprdrClientContext* c) {
  (void)c;
  g_held_sent++;
}

// ---- fake channel ----
static UINT32 g_req_format = 0;
// Requests for file contents that the server has not answered yet.
static CLIPRDR_FILE_CONTENTS_REQUEST g_fc[256];
static int g_fc_n = 0, g_fc_most = 0;
static int g_fc_requests = 0;
static UINT32 g_locked = 0, g_unlocked = 0;
static BYTE* g_resp_data = NULL;
static UINT32 g_resp_len = 0;
static BYTE g_fc_resp[4 * 256 * 1024];
static UINT32 g_fc_resp_len = 0;
static UINT16 g_fc_resp_flags = 0;

static UINT fake_data_request(CliprdrClientContext* c, const CLIPRDR_FORMAT_DATA_REQUEST* r) {
  (void)c;
  g_req_format = r->requestedFormatId;
  return CHANNEL_RC_OK;
}
static UINT fake_fc_request(CliprdrClientContext* c, const CLIPRDR_FILE_CONTENTS_REQUEST* r) {
  (void)c;
  assert(g_fc_n < 256);
  g_fc[g_fc_n++] = *r;
  if (g_fc_n > g_fc_most) g_fc_most = g_fc_n;
  g_fc_requests++;
  return CHANNEL_RC_OK;
}
static UINT fake_lock(CliprdrClientContext* c, const CLIPRDR_LOCK_CLIPBOARD_DATA* l) {
  (void)c;
  g_locked = l->clipDataId;
  return CHANNEL_RC_OK;
}
static UINT fake_unlock(CliprdrClientContext* c, const CLIPRDR_UNLOCK_CLIPBOARD_DATA* l) {
  (void)c;
  g_unlocked = l->clipDataId;
  return CHANNEL_RC_OK;
}
static UINT fake_data_response(CliprdrClientContext* c, const CLIPRDR_FORMAT_DATA_RESPONSE* r) {
  (void)c;
  free(g_resp_data);
  g_resp_len = r->common.dataLen;
  g_resp_data = (BYTE*)malloc(g_resp_len ? g_resp_len : 1);
  if (r->requestedFormatData) memcpy(g_resp_data, r->requestedFormatData, g_resp_len);
  return CHANNEL_RC_OK;
}
static UINT fake_fc_response(CliprdrClientContext* c, const CLIPRDR_FILE_CONTENTS_RESPONSE* r) {
  (void)c;
  g_fc_resp_flags = r->common.msgFlags;
  g_fc_resp_len = r->cbRequested;
  if (r->requestedData && r->cbRequested) memcpy(g_fc_resp, r->requestedData, r->cbRequested);
  return CHANNEL_RC_OK;
}

static void set_name(FILEDESCRIPTORW* fd, const char* name) { ConvertUtf8ToWChar(name, fd->cFileName, 259); }

static BYTE pattern(uint64_t i) { return (BYTE)((i * 31 + 7) & 0xFF); }

/** Answer the request at `at` (short: with that many bytes only). */
static void serve(CliprdrClientContext* clip, int at, UINT32 only, UINT32 nosizeIndex, uint64_t nosizeLen) {
  CLIPRDR_FILE_CONTENTS_REQUEST r = g_fc[at];
  memmove(&g_fc[at], &g_fc[at + 1], (size_t)(--g_fc_n - at) * sizeof(r));
  CLIPRDR_FILE_CONTENTS_RESPONSE out;
  memset(&out, 0, sizeof(out));
  out.common.msgFlags = CB_RESPONSE_OK;
  out.streamId = r.streamId;
  static BYTE buf[256 * 1024];
  if (r.dwFlags & FILECONTENTS_SIZE) {
    assert(r.listIndex == nosizeIndex);
    for (int i = 0; i < 8; i++) buf[i] = (BYTE)(nosizeLen >> (8 * i));
    out.cbRequested = 8;
  } else {
    uint64_t pos = ((uint64_t)r.nPositionHigh << 32) | r.nPositionLow;
    out.cbRequested = only && only < r.cbRequested ? only : r.cbRequested;
    for (UINT32 i = 0; i < out.cbRequested; i++) buf[i] = pattern(pos + i);
  }
  out.requestedData = buf;
  cf_on_file_contents_response(clip, &out);
}

static void refuse(CliprdrClientContext* clip) {
  CLIPRDR_FILE_CONTENTS_RESPONSE out;
  memset(&out, 0, sizeof(out));
  out.common.msgFlags = CB_RESPONSE_FAIL;
  out.streamId = g_fc[0].streamId;
  memmove(&g_fc[0], &g_fc[1], (size_t)(--g_fc_n) * sizeof(g_fc[0]));
  cf_on_file_contents_response(clip, &out);
}

static void server_copies_text(CliprdrClientContext* clip) {
  CLIPRDR_FORMAT f = {.formatId = CF_UNICODETEXT, .formatName = NULL};
  CLIPRDR_FORMAT_LIST list;
  memset(&list, 0, sizeof(list));
  list.numFormats = 1;
  list.formats = &f;
  cf_new_server_copy(clip, &list);
  assert(!cf_on_server_format_list(clip, &list));
}

/** The server copies one file of `size` bytes. */
static void server_copies_file(CliprdrClientContext* clip, const char* name, UINT32 size) {
  char fgdName[] = "FileGroupDescriptorW";
  CLIPRDR_FORMAT f = {.formatId = 49159, .formatName = fgdName};
  CLIPRDR_FORMAT_LIST list;
  memset(&list, 0, sizeof(list));
  list.numFormats = 1;
  list.formats = &f;
  cf_new_server_copy(clip, &list);
  assert(cf_on_server_format_list(clip, &list));
  UINT32 len = 4 + 592;
  BYTE* fgd = (BYTE*)calloc(1, len);
  fgd[0] = 1;
  FILEDESCRIPTORW fd;
  memset(&fd, 0, sizeof(fd));
  fd.dwFlags = FD_ATTRIBUTES | FD_FILESIZE;
  fd.nFileSizeLow = size;
  set_name(&fd, name);
  memcpy(fgd + 4, &fd, 592);
  CLIPRDR_FORMAT_DATA_RESPONSE resp;
  memset(&resp, 0, sizeof(resp));
  resp.common.msgFlags = CB_RESPONSE_OK;
  resp.common.dataLen = len;
  resp.requestedFormatData = fgd;
  assert(cf_on_data_response(&resp));
  free(fgd);
}

static void clear_messages(void) { g_done_msg[0] = g_error_msg[0] = g_files_msg[0] = g_log[0] = 0; }

static void check_file(const char* dir, const char* name, uint64_t size) {
  char path[512];
  snprintf(path, sizeof(path), "%s/%s", dir, name);
  FILE* f = fopen(path, "rb");
  assert(f);
  for (uint64_t i = 0; i < size; i++) assert(fgetc(f) == pattern(i));
  assert(fgetc(f) == EOF);
  fclose(f);
}

// Pieces are asked for ahead, more as they come faster; short answers are completed.
static void test_ahead(CliprdrClientContext* clip) {
  char dir[] = "/tmp/orkestro-cf-ahead-XXXXXX";
  assert(mkdtemp(dir));
  const UINT32 size = 9 * 1024 * 1024 + 77;
  clear_messages();
  server_copies_file(clip, "big.bin", size);
  g_fc_most = 0;
  cf_download(clip, dir);
  assert(g_fc_n == 4); // 256 KB to begin with
  for (int i = 0; g_fc_n; i++) serve(clip, i % 3 == 0 ? g_fc_n / 2 : 0, i % 5 == 0 ? 1000 : 0, 99, 0);
  assert(!strcmp(g_done_msg, dir) && !g_error_msg[0]);
  assert(g_fc_most > 8 && g_fc_most <= 65);
  assert(strstr(g_log, "copy: downloaded 9437261 bytes"));
  check_file(dir, "big.bin", size);
  printf("ahead: ok (up to %d requests at a time)\n", g_fc_most);
}

// Something else is copied while files are being downloaded.
static void test_copies_meanwhile(CliprdrClientContext* clip) {
  char dir[] = "/tmp/orkestro-cf-lock-XXXXXX";
  assert(mkdtemp(dir));
  const UINT32 size = 1024 * 1024;

  // A server that locks: the download goes on, asking for the locked files, and lets them go.
  cf_reset();
  cf_server_can_lock(TRUE);
  clear_messages();
  g_locked = g_unlocked = 0;
  server_copies_file(clip, "one.bin", size);
  UINT32 id = g_locked;
  assert(id);
  cf_download(clip, dir);
  assert(g_fc[0].haveClipDataId && g_fc[0].clipDataId == id);
  serve(clip, 0, 0, 99, 0);
  assert(!cf_hold_local_copy());                 // a copy on the Mac is told at once
  server_copies_file(clip, "two.bin", size);     // the server copies other files
  assert(g_locked != id && g_unlocked != id);
  assert(!g_error_msg[0] && !g_done_msg[0]);
  while (g_fc_n) {
    assert(g_fc[0].clipDataId == id);
    serve(clip, 0, 0, 99, 0);
  }
  assert(!strcmp(g_done_msg, dir) && !g_error_msg[0] && g_unlocked == id);
  check_file(dir, "one.bin", size);
  // The files copied meanwhile are still there to be downloaded.
  clear_messages();
  cf_download(clip, dir);
  assert(g_fc[0].clipDataId == g_locked);
  while (g_fc_n) serve(clip, 0, 0, 99, 0);
  assert(!strcmp(g_done_msg, dir));
  check_file(dir, "two.bin", size);

  // It gives the files up all the same after a copy on the Mac: said, and held back next time.
  clear_messages();
  server_copies_file(clip, "one.bin", size);
  cf_download(clip, dir);
  assert(!cf_hold_local_copy());
  refuse(clip);
  assert(!strcmp(g_error_msg, "server-refused") && strstr(g_log, "copied on the Mac meanwhile"));
  g_fc_n = 0;
  server_copies_file(clip, "one.bin", size);
  cf_download(clip, dir);
  assert(cf_hold_local_copy());
  while (g_fc_n) serve(clip, 0, 0, 99, 0);
  assert(g_held_sent == 1);

  // No lock: a copy on the Mac waits for the end; one on the server ends the download.
  cf_reset();
  clear_messages();
  g_locked = 0;
  server_copies_file(clip, "one.bin", size);
  assert(!g_locked);
  cf_download(clip, dir);
  assert(!g_fc[0].haveClipDataId);
  assert(cf_hold_local_copy());
  while (g_fc_n) serve(clip, 0, 0, 99, 0);
  assert(!strcmp(g_done_msg, dir) && g_held_sent == 2);
  assert(!cf_hold_local_copy());
  clear_messages();
  server_copies_file(clip, "one.bin", size);
  cf_download(clip, dir);
  assert(cf_hold_local_copy());
  server_copies_text(clip);
  assert(!strcmp(g_error_msg, "server-changed") && g_held_sent == 2); // the server's copy is the last
  clear_messages();
  while (g_fc_n) serve(clip, 0, 0, 99, 0); // late answers: nothing happens
  assert(!g_done_msg[0] && !g_error_msg[0]);
  // Nothing is left to download: said, not silence.
  cf_download(clip, dir);
  assert(!strcmp(g_error_msg, "server-changed"));

  // Stopped by the user.
  clear_messages();
  server_copies_file(clip, "one.bin", size);
  cf_download(clip, dir);
  cf_dismiss(clip);
  assert(!g_error_msg[0] && strstr(g_log, "stopped"));
  while (g_fc_n) serve(clip, 0, 0, 99, 0);
  assert(!g_done_msg[0]);
  printf("copies meanwhile: ok\n");
}

static void test_download(CliprdrClientContext* clip) {
  // Server clipboard: folder, a 600 KB file inside it, an empty file, a file without size.
  // (An unsafe name is tested on its own in test_unsafe_name: FreeRDP 3.34 rejects a whole list
  // that contains one, 3.33 kept the entries before it.)
  FILEDESCRIPTORW fd[4];
  memset(fd, 0, sizeof(fd));
  fd[0].dwFlags = FD_ATTRIBUTES;
  fd[0].dwFileAttributes = FILE_ATTRIBUTE_DIRECTORY;
  set_name(&fd[0], "Папка");
  fd[1].dwFlags = FD_ATTRIBUTES | FD_FILESIZE;
  fd[1].dwFileAttributes = FILE_ATTRIBUTE_NORMAL;
  fd[1].nFileSizeLow = 600 * 1024;
  set_name(&fd[1], "Папка\\a.bin");
  fd[2].dwFlags = FD_ATTRIBUTES | FD_FILESIZE;
  set_name(&fd[2], "empty.txt");
  fd[3].dwFlags = FD_ATTRIBUTES; // no size: helper must ask for it
  set_name(&fd[3], "nosize.txt");

  // Wire data built by hand like a Windows server sends it (u32 count + packed descriptors):
  // FreeRDP's own serializer rejects some of these entries.
  assert(sizeof(FILEDESCRIPTORW) == 592);
  UINT32 fgdLen = 4 + 4 * 592;
  BYTE* fgd = (BYTE*)calloc(1, fgdLen);
  fgd[0] = 4;
  memcpy(fgd + 4, fd, 4 * 592);

  char fgdName[] = "FileGroupDescriptorW";
  CLIPRDR_FORMAT fmts[2] = {{.formatId = 49159, .formatName = fgdName}, {.formatId = CF_UNICODETEXT, .formatName = NULL}};
  CLIPRDR_FORMAT_LIST list;
  memset(&list, 0, sizeof(list));
  list.numFormats = 2;
  list.formats = fmts;
  cf_new_server_copy(clip, &list);
  assert(cf_on_server_format_list(clip, &list));
  assert(g_req_format == 49159);

  CLIPRDR_FORMAT_DATA_RESPONSE resp;
  memset(&resp, 0, sizeof(resp));
  resp.common.msgFlags = CB_RESPONSE_OK;
  resp.common.dataLen = fgdLen;
  resp.requestedFormatData = fgd;
  assert(cf_on_data_response(&resp));
  assert(strstr(g_files_msg, "1\t0\tПапка\n"));
  assert(strstr(g_files_msg, "0\t614400\tПапка/a.bin\n"));
  assert(strstr(g_files_msg, "0\t0\tnosize.txt\n"));
  free(fgd);

  char dir[] = "/tmp/orkestro-cf-dl-XXXXXX";
  assert(mkdtemp(dir));
  cf_download(clip, dir);

  // Serve the requests like a server would, the last one first: each answer finds its place.
  uint64_t nosizeLen = 1234;
  for (int guard = 0; guard < 200 && g_fc_n; guard++) serve(clip, g_fc_n - 1, 0, 3, nosizeLen);
  assert(!g_error_msg[0]);
  assert(!strcmp(g_done_msg, dir));
  assert(g_last_done == 600 * 1024 + nosizeLen && g_last_total == g_last_done);

  char path[512];
  snprintf(path, sizeof(path), "%s/Папка/a.bin", dir);
  FILE* f = fopen(path, "rb");
  assert(f);
  for (uint64_t i = 0; i < 600 * 1024; i++) assert(fgetc(f) == pattern(i));
  assert(fgetc(f) == EOF);
  fclose(f);
  struct stat st;
  snprintf(path, sizeof(path), "%s/empty.txt", dir);
  assert(stat(path, &st) == 0 && st.st_size == 0);
  snprintf(path, sizeof(path), "%s/nosize.txt", dir);
  assert(stat(path, &st) == 0 && st.st_size == (off_t)nosizeLen);
  snprintf(path, sizeof(path), "/tmp/evil.txt");
  assert(stat(path, &st) != 0); // nothing written outside the target folder
  printf("download: ok (%d requests, %d progress events)\n", g_fc_requests, g_progress_count);
}

// A server list with a ".." name: the name is never announced and nothing is written outside the
// target folder. FreeRDP 3.34+ rejects the whole list ("list-unreadable"); 3.33 announced the safe
// entries before it.
static void test_unsafe_name(CliprdrClientContext* clip) {
  FILEDESCRIPTORW fd[2];
  memset(fd, 0, sizeof(fd));
  fd[0].dwFlags = FD_ATTRIBUTES | FD_FILESIZE;
  fd[0].nFileSizeLow = 3;
  set_name(&fd[0], "ok.txt");
  fd[1].dwFlags = FD_ATTRIBUTES | FD_FILESIZE;
  fd[1].nFileSizeLow = 10;
  set_name(&fd[1], "..\\evil.txt");
  UINT32 fgdLen = 4 + 2 * 592;
  BYTE* fgd = (BYTE*)calloc(1, fgdLen);
  fgd[0] = 2;
  memcpy(fgd + 4, fd, 2 * 592);

  g_files_msg[0] = 0;
  g_error_msg[0] = 0;
  g_req_format = 0;
  char fgdName[] = "FileGroupDescriptorW";
  CLIPRDR_FORMAT fmts[1] = {{.formatId = 49159, .formatName = fgdName}};
  CLIPRDR_FORMAT_LIST list;
  memset(&list, 0, sizeof(list));
  list.numFormats = 1;
  list.formats = fmts;
  cf_new_server_copy(clip, &list);
  assert(cf_on_server_format_list(clip, &list));
  assert(g_req_format == 49159);
  CLIPRDR_FORMAT_DATA_RESPONSE resp;
  memset(&resp, 0, sizeof(resp));
  resp.common.msgFlags = CB_RESPONSE_OK;
  resp.common.dataLen = fgdLen;
  resp.requestedFormatData = fgd;
  assert(cf_on_data_response(&resp));
  assert(!strstr(g_files_msg, "evil"));
  assert(!strcmp(g_error_msg, "list-unreadable") || strstr(g_files_msg, "ok.txt"));
  free(fgd);
  printf("unsafe name: ok (%s)\n", g_error_msg[0] ? "list rejected" : "name skipped");
}

static void write_file(const char* path, size_t n) {
  FILE* f = fopen(path, "wb");
  for (size_t i = 0; i < n; i++) fputc(pattern(i), f);
  fclose(f);
}

static void test_upload(CliprdrClientContext* clip) {
  char dir[] = "/tmp/orkestro-cf-up-XXXXXX";
  assert(mkdtemp(dir));
  char sub[512], a[512], b[512], ds[512];
  snprintf(sub, sizeof(sub), "%s/Отчёты", dir);
  mkdir(sub, 0755);
  snprintf(a, sizeof(a), "%s/one.txt", sub);
  write_file(a, 300000);
  snprintf(ds, sizeof(ds), "%s/.DS_Store", sub);
  write_file(ds, 10);
  snprintf(b, sizeof(b), "%s/top.bin", dir);
  write_file(b, 5);

  char lines[1024];
  snprintf(lines, sizeof(lines), "%s\n%s\n", sub, b);
  assert(cf_set_local_files(lines, strlen(lines)));
  assert(cf_has_local_files());

  CLIPRDR_FORMAT_DATA_REQUEST dr;
  memset(&dr, 0, sizeof(dr));
  dr.requestedFormatId = CF_LOCAL_FGD_ID;
  assert(cf_on_data_request(clip, &dr));
  FILEDESCRIPTORW* fd = NULL;
  UINT32 n = 0;
  assert(cliprdr_parse_file_list(g_resp_data, g_resp_len, &fd, &n) == CHANNEL_RC_OK);
  assert(n == 3); // folder, folder\one.txt, top.bin (.DS_Store skipped)
  char* n0 = ConvertWCharNToUtf8Alloc(fd[0].cFileName, 260, NULL);
  char* n1 = ConvertWCharNToUtf8Alloc(fd[1].cFileName, 260, NULL);
  char* n2 = ConvertWCharNToUtf8Alloc(fd[2].cFileName, 260, NULL);
  assert(!strcmp(n0, "Отчёты") && (fd[0].dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY));
  assert(!strcmp(n1, "Отчёты\\one.txt") && fd[1].nFileSizeLow == 300000);
  assert(!strcmp(n2, "top.bin") && fd[2].nFileSizeLow == 5);
  free(n0);
  free(n1);
  free(n2);
  free(fd);

  // Size, then the whole file in ranges.
  CLIPRDR_FILE_CONTENTS_REQUEST r;
  memset(&r, 0, sizeof(r));
  r.listIndex = 1;
  r.dwFlags = FILECONTENTS_SIZE;
  cf_on_file_contents_request(clip, &r);
  assert(g_fc_resp_flags == CB_RESPONSE_OK && g_fc_resp_len == 8);
  uint64_t size = 0;
  for (int i = 7; i >= 0; i--) size = (size << 8) | g_fc_resp[i];
  assert(size == 300000);

  uint64_t pos = 0;
  while (pos < size) {
    r.dwFlags = FILECONTENTS_RANGE;
    r.nPositionLow = (UINT32)pos;
    r.cbRequested = 100000;
    cf_on_file_contents_request(clip, &r);
    assert(g_fc_resp_flags == CB_RESPONSE_OK);
    for (UINT32 i = 0; i < g_fc_resp_len; i++) assert(g_fc_resp[i] == pattern(pos + i));
    pos += g_fc_resp_len;
  }
  assert(pos == 300000);
  // The server locked this set: served; after another copy on the Mac the number is another file.
  CLIPRDR_LOCK_CLIPBOARD_DATA lock;
  memset(&lock, 0, sizeof(lock));
  lock.clipDataId = 5;
  cf_on_server_lock(clip, &lock);
  r.haveClipDataId = TRUE;
  r.clipDataId = 5;
  r.nPositionLow = 0;
  cf_on_file_contents_request(clip, &r);
  assert(g_fc_resp_flags == CB_RESPONSE_OK);
  assert(cf_set_local_files(lines, strlen(lines)));
  cf_on_file_contents_request(clip, &r);
  assert(g_fc_resp_flags == CB_RESPONSE_FAIL);
  assert(cf_on_data_request(clip, &dr)); // the server reads the new list under that lock
  cf_on_file_contents_request(clip, &r);
  assert(g_fc_resp_flags == CB_RESPONSE_OK);
  r.haveClipDataId = FALSE;
  // A folder has no contents.
  r.listIndex = 0;
  cf_on_file_contents_request(clip, &r);
  assert(g_fc_resp_flags == CB_RESPONSE_FAIL);
  printf("upload: ok (progress %llu / %llu)\n", g_last_done, g_last_total);
  cf_clear_local_files();
  assert(!cf_has_local_files());
}

// Names from a Mac's disk with "й" and "ё" in two parts go to the server with whole characters.
static void test_names(CliprdrClientContext* clip) {
  const char* parts = "Счёт Йод.txt"; // "е" + U+0308, "И" + U+0306
  const char* whole = "Счёт Йод.txt";
  assert(strcmp(parts, whole));
  char* c = ork_compose(whole);
  assert(!c); // nothing to change
#ifdef __APPLE__
  c = ork_compose(parts);
  assert(c && !strcmp(c, whole));
  free(c);
  const char* expected = whole;
#else
  const char* expected = parts;
#endif
  char dir[] = "/tmp/orkestro-cf-names-XXXXXX";
  assert(mkdtemp(dir));
  char path[512];
  snprintf(path, sizeof(path), "%s/%s", dir, parts);
  write_file(path, 5);
  char lines[600];
  snprintf(lines, sizeof(lines), "%s\n", path);
  assert(cf_set_local_files(lines, strlen(lines)));
  CLIPRDR_FORMAT_DATA_REQUEST dr;
  memset(&dr, 0, sizeof(dr));
  dr.requestedFormatId = CF_LOCAL_FGD_ID;
  assert(cf_on_data_request(clip, &dr));
  FILEDESCRIPTORW* fd = NULL;
  UINT32 n = 0;
  assert(cliprdr_parse_file_list(g_resp_data, g_resp_len, &fd, &n) == CHANNEL_RC_OK);
  assert(n == 1);
  char* name = ConvertWCharNToUtf8Alloc(fd[0].cFileName, 260, NULL);
  assert(!strcmp(name, expected));
  free(name);
  free(fd);
  cf_clear_local_files();
  printf("names: ok\n");
}

int main(void) {
  CliprdrClientContext clip;
  memset(&clip, 0, sizeof(clip));
  clip.ClientFormatDataRequest = fake_data_request;
  clip.ClientFileContentsRequest = fake_fc_request;
  clip.ClientLockClipboardData = fake_lock;
  clip.ClientUnlockClipboardData = fake_unlock;
  clip.ClientFormatDataResponse = fake_data_response;
  clip.ClientFileContentsResponse = fake_fc_response;
  test_download(&clip);
  test_unsafe_name(&clip);
  test_ahead(&clip);
  test_copies_meanwhile(&clip);
  test_upload(&clip);
  test_names(&clip);
  printf("all clipfiles tests passed\n");
  return 0;
}
