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
void send_log(const char* s) { (void)s; }

// ---- fake channel ----
static UINT32 g_req_format = 0;
static CLIPRDR_FILE_CONTENTS_REQUEST g_last_fc_req;
static int g_fc_requests = 0;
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
  g_last_fc_req = *r;
  g_fc_requests++;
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

  // Serve the requests like a server would.
  uint64_t nosizeLen = 1234;
  for (int guard = 0; guard < 100 && !g_done_msg[0] && !g_error_msg[0]; guard++) {
    CLIPRDR_FILE_CONTENTS_REQUEST r = g_last_fc_req;
    CLIPRDR_FILE_CONTENTS_RESPONSE out;
    memset(&out, 0, sizeof(out));
    out.common.msgFlags = CB_RESPONSE_OK;
    out.streamId = r.streamId;
    static BYTE buf[256 * 1024];
    if (r.dwFlags & FILECONTENTS_SIZE) {
      assert(r.listIndex == 3);
      for (int i = 0; i < 8; i++) buf[i] = (BYTE)(nosizeLen >> (8 * i));
      out.cbRequested = 8;
    } else {
      uint64_t pos = ((uint64_t)r.nPositionHigh << 32) | r.nPositionLow;
      for (UINT32 i = 0; i < r.cbRequested; i++) buf[i] = pattern(pos + i);
      out.cbRequested = r.cbRequested;
    }
    out.requestedData = buf;
    cf_on_file_contents_response(clip, &out);
  }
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
  clip.ClientFormatDataResponse = fake_data_response;
  clip.ClientFileContentsResponse = fake_fc_response;
  test_download(&clip);
  test_unsafe_name(&clip);
  test_upload(&clip);
  test_names(&clip);
  printf("all clipfiles tests passed\n");
  return 0;
}
