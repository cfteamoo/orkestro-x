// Tests for parts of helper.c with fakes, no RDP server needed: the text and image clipboard
// (which format is fetched when the server copies, how responses are matched to requests, how
// the Mac image is offered and served), the certificate question to the app and which failures
// are tried once more after a fresh VPN.
// Build and run: bash native/rdp-helper/test.sh

#define main helper_main
#include "helper.c"
#undef main

#include <assert.h>

// ---- fake channel ----
static UINT32 g_requested[16];
static int g_nreq = 0;
static int g_responses = 0, g_resp_ok = -1;
static UINT32 g_resp_len = 0;
static UINT32 g_offered[8];
static int g_noffered = -1;

static UINT fake_list_response(CliprdrClientContext* c, const CLIPRDR_FORMAT_LIST_RESPONSE* r) {
  (void)c;
  (void)r;
  return CHANNEL_RC_OK;
}

static UINT fake_request(CliprdrClientContext* c, const CLIPRDR_FORMAT_DATA_REQUEST* r) {
  (void)c;
  g_requested[g_nreq++] = r->requestedFormatId;
  return CHANNEL_RC_OK;
}

static UINT fake_data_response(CliprdrClientContext* c, const CLIPRDR_FORMAT_DATA_RESPONSE* r) {
  (void)c;
  g_responses++;
  g_resp_ok = r->common.msgFlags == CB_RESPONSE_OK;
  g_resp_len = r->common.dataLen;
  return CHANNEL_RC_OK;
}

static UINT fake_list(CliprdrClientContext* c, const CLIPRDR_FORMAT_LIST* l) {
  (void)c;
  g_noffered = (int)l->numFormats;
  for (UINT32 i = 0; i < l->numFormats && i < 8; i++) g_offered[i] = l->formats[i].formatId;
  return CHANNEL_RC_OK;
}

// ---- messages to the parent, captured in a temporary file ----
static FILE* g_out = NULL;

typedef struct {
  int type;
  uint32_t len;
  uint8_t* data;
} Msg;

/** The next message written since the last call (type -1 when there is none). */
static Msg next_msg(void) {
  static long pos = 0;
  Msg m = {-1, 0, NULL};
  fflush(g_out);
  fseek(g_out, pos, SEEK_SET);
  uint8_t h[5];
  if (fread(h, 1, 5, g_out) != 5) return m;
  m.type = h[0];
  m.len = ((uint32_t)h[1] << 24) | ((uint32_t)h[2] << 16) | ((uint32_t)h[3] << 8) | h[4];
  m.data = (uint8_t*)malloc(m.len + 1);
  assert(fread(m.data, 1, m.len, g_out) == m.len);
  m.data[m.len] = 0;
  pos = ftell(g_out);
  fseek(g_out, 0, SEEK_END);
  return m;
}

static void server_copies(CliprdrClientContext* clip, const UINT32* ids, char** names, UINT32 n) {
  CLIPRDR_FORMAT f[8];
  for (UINT32 i = 0; i < n; i++) {
    f[i].formatId = ids[i];
    f[i].formatName = names ? names[i] : NULL;
  }
  CLIPRDR_FORMAT_LIST list;
  memset(&list, 0, sizeof(list));
  list.numFormats = n;
  list.formats = f;
  assert(clip_server_format_list(clip, &list) == CHANNEL_RC_OK);
}

static void server_sends(CliprdrClientContext* clip, const void* data, UINT32 len) {
  CLIPRDR_FORMAT_DATA_RESPONSE r;
  memset(&r, 0, sizeof(r));
  r.common.msgFlags = CB_RESPONSE_OK;
  r.common.dataLen = len;
  r.requestedFormatData = (const BYTE*)data;
  clip_server_data_response(clip, &r);
}

static void server_pastes(CliprdrClientContext* clip, UINT32 formatId) {
  CLIPRDR_FORMAT_DATA_REQUEST r;
  memset(&r, 0, sizeof(r));
  r.requestedFormatId = formatId;
  clip_server_data_request(clip, &r);
}

static void test_server_copy_choice(CliprdrClientContext* clip) {
  char* names[3] = {NULL, NULL, "PNG"};
  // Text wins over the picture of an Excel range.
  UINT32 excel[3] = {CF_UNICODETEXT, CF_DIB, 0xC123};
  server_copies(clip, excel, names, 3);
  assert(g_requested[g_nreq - 1] == CF_UNICODETEXT);
  server_sends(clip, (const WCHAR*)u"hi", 6);
  Msg m = next_msg();
  assert(m.type == 4 && !strcmp((char*)m.data, "hi"));
  free(m.data);

  // A screenshot with PNG: the PNG is fetched.
  UINT32 shot[3] = {CF_DIB, CF_BITMAP, 0xC123};
  server_copies(clip, shot, names, 3);
  assert(g_requested[g_nreq - 1] == 0xC123);
  server_sends(clip, "\x89PNG....", 8);
  m = next_msg();
  assert(m.type == 15 && m.len == 9 && m.data[0] == 0 && !memcmp(m.data + 1, "\x89PNG", 4));
  free(m.data);

  // Only bitmaps: the DIB.
  UINT32 dib[2] = {CF_DIB, CF_DIBV5};
  server_copies(clip, dib, NULL, 2);
  assert(g_requested[g_nreq - 1] == CF_DIB);
  server_sends(clip, "BMPDATA", 7);
  m = next_msg();
  assert(m.type == 15 && m.len == 8 && m.data[0] == 1);
  free(m.data);
  printf("ok: server copy choice\n");
}

static void test_responses_in_order(CliprdrClientContext* clip) {
  // The server copies an image, then text, before the image arrives: each response is read
  // as what was asked for.
  char* names[1] = {"PNG"};
  UINT32 png[1] = {0xC200};
  UINT32 text[1] = {CF_UNICODETEXT};
  server_copies(clip, png, names, 1);
  server_copies(clip, text, NULL, 1);
  server_sends(clip, "\x89PNG-image", 10);
  server_sends(clip, (const WCHAR*)u"ok", 6);
  Msg a = next_msg(), b = next_msg();
  assert(a.type == 15 && a.data[0] == 0);
  assert(b.type == 4 && !strcmp((char*)b.data, "ok"));
  free(a.data);
  free(b.data);

  // Too large an image is not passed on.
  server_copies(clip, png, names, 1);
  UINT32 big = MAX_IMAGE_BYTES + 1;
  uint8_t* data = (uint8_t*)calloc(big, 1);
  server_sends(clip, data, big);
  free(data);
  Msg e = next_msg();
  assert(e.type == 13 && !strcmp((char*)e.data, "image-too-large"));
  free(e.data);
  printf("ok: responses matched to requests\n");
}

static void test_mac_image(CliprdrClientContext* clip) {
  clip_set_local_image();
  assert(g_noffered == 2 && g_offered[0] == CF_LOCAL_PNG_ID && g_offered[1] == CF_DIB);

  // The server pastes twice (DIB, then PNG): the parent is asked for each, answers in order.
  int before = g_responses;
  server_pastes(clip, CF_DIB);
  server_pastes(clip, CF_LOCAL_PNG_ID);
  Msg r1 = next_msg(), r2 = next_msg();
  assert(r1.type == 16 && r1.len == 1 && r1.data[0] == 1);
  assert(r2.type == 16 && r2.len == 1 && r2.data[0] == 0);
  free(r1.data);
  free(r2.data);
  assert(g_responses == before);
  clip_image_data((const uint8_t*)"DIB!", 4);
  assert(g_responses == before + 1 && g_resp_ok == 1 && g_resp_len == 4);
  clip_image_data(NULL, 0); // the parent had no image: a failed response
  assert(g_responses == before + 2 && g_resp_ok == 0);
  clip_image_data((const uint8_t*)"extra", 5); // nothing is waiting: ignored
  assert(g_responses == before + 2);

  // Text replaces the image: an image request now fails at once, without asking the parent.
  clip_set_local_text("abc", 3);
  assert(g_noffered == 1 && g_offered[0] == CF_UNICODETEXT);
  server_pastes(clip, CF_DIB);
  assert(g_responses == before + 3 && g_resp_ok == 0);
  assert(next_msg().type == -1);

  // The Mac clipboard was cleared: nothing is offered.
  clip_set_local_image();
  assert(g_noffered == 2);
  clip_set_local_text(NULL, 0);
  assert(g_noffered == 0);
  printf("ok: Mac image offered and served\n");
}

static void put_msg(int fd, uint8_t type, const void* data, uint32_t len) {
  uint8_t h[5] = {type, (uint8_t)(len >> 24), (uint8_t)(len >> 16), (uint8_t)(len >> 8), (uint8_t)len};
  assert(write(fd, h, 5) == 5);
  if (len) assert(write(fd, data, len) == (ssize_t)len);
}

static void test_certificate(void) {
  int fds[2];
  assert(pipe(fds) == 0);
  int saved = dup(STDIN_FILENO);
  dup2(fds[0], STDIN_FILENO);
  const char* pem = "-----BEGIN CERTIFICATE-----\nAAAA\n-----END CERTIFICATE-----\n";
  // Something unrelated arrives first (a resize), then the answer: yes.
  uint8_t resize[4] = {0, 1, 0, 2};
  put_msg(fds[1], 3, resize, 4);
  uint8_t yes = 1, no = 0;
  put_msg(fds[1], 14, &yes, 1);
  assert(ork_verify_x509(NULL, (const BYTE*)pem, strlen(pem), "dc01", 3389, 0) == 1);
  Msg m = next_msg();
  assert(m.type == 17 && !strncmp((char*)m.data, "dc01\n3389\n0\n-----BEGIN", 22));
  free(m.data);
  // The same certificate again (a retry): accepted without asking.
  assert(ork_verify_x509(NULL, (const BYTE*)pem, strlen(pem), "dc01", 3389, 0) == 1);
  assert(next_msg().type == -1);
  // Another one, declined.
  const char* other = "-----BEGIN CERTIFICATE-----\nBBBB\n-----END CERTIFICATE-----\n";
  put_msg(fds[1], 14, &no, 1);
  assert(ork_verify_x509(NULL, (const BYTE*)other, strlen(other), "dc01", 3389, 0) == 0);
  m = next_msg();
  assert(m.type == 17);
  free(m.data);
  // The app went away while asking: no.
  close(fds[1]);
  const char* third = "-----BEGIN CERTIFICATE-----\nCCCC\n-----END CERTIFICATE-----\n";
  assert(ork_verify_x509(NULL, (const BYTE*)third, strlen(third), "dc01", 3389, 0) == 0);
  free(next_msg().data);
  dup2(saved, STDIN_FILENO);
  close(fds[0]);
  printf("ok: certificate question\n");
}

static void test_no_answer_retry(void) {
  // Only "the server never answered" is retried: nothing has been sent to it then.
  assert(no_answer(FREERDP_ERROR_CONNECT_FAILED));
  assert(no_answer(FREERDP_ERROR_DNS_NAME_NOT_FOUND));
  assert(!no_answer(FREERDP_ERROR_AUTHENTICATION_FAILED));
  assert(!no_answer(FREERDP_ERROR_CONNECT_LOGON_FAILURE));
  assert(!no_answer(FREERDP_ERROR_CONNECT_WRONG_PASSWORD));
  assert(!no_answer(FREERDP_ERROR_TLS_CONNECT_FAILED));
  // The option comes from the app only right after it brought the VPN up.
  assert(g_opt.retry == 0);
  parse_options("gfx=auto;cert=0;retry=1");
  assert(g_opt.retry == 1);
  parse_options("retry=0");
  assert(g_opt.retry == 0);
  // With a second try ahead, the first one gives up sooner; the second waits the usual time.
  g_host = "dc01";
  g_port = 3389;
  g_user = "u";
  g_width = 1024;
  g_height = 768;
  g_opt.retry = 1;
  rdpContext* c = make_context(CONNECTION_TYPE_LAN);
  assert(c && freerdp_settings_get_uint32(c->settings, FreeRDP_TcpConnectTimeout) == FIRST_TRY_TIMEOUT_MS);
  freerdp_client_context_free(c);
  g_first_try = 0;
  c = make_context(CONNECTION_TYPE_LAN);
  assert(c && freerdp_settings_get_uint32(c->settings, FreeRDP_TcpConnectTimeout) == 15000);
  freerdp_client_context_free(c);
  g_opt.retry = 0;
  g_first_try = 1;
  c = make_context(CONNECTION_TYPE_LAN);
  assert(c && freerdp_settings_get_uint32(c->settings, FreeRDP_TcpConnectTimeout) == 15000);
  freerdp_client_context_free(c);
  printf("ok: no-answer retry\n");
}

// A cursor whose place another one took: the app is told to forget it. Not at the end of the
// session, when FreeRDP frees them all.
static void test_cursor_gone(void) {
  orkPointer a, b;
  memset(&a, 0, sizeof(a));
  memset(&b, 0, sizeof(b));
  a.id = 7;
  b.id = 8;
  ork_pointer_free(NULL, &a.pointer);
  Msg m = next_msg();
  assert(m.type == 18 && m.len == 4 && m.data[3] == 7);
  free(m.data);
  g_ending = 1;
  ork_pointer_free(NULL, &a.pointer);
  g_ending = 0;
  ork_pointer_set(NULL, &b.pointer);
  m = next_msg();
  assert(m.type == 6 && m.data[3] == 8); // nothing was said in between
  free(m.data);
  printf("ok: cursors no longer needed\n");
}

static int tcp_option(int fd, int name) {
  int v = -1;
  socklen_t len = sizeof(v);
  assert(getsockopt(fd, IPPROTO_TCP, name, &v, &len) == 0);
  return v;
}

// A line that goes silent is noticed in about half a minute: the connection FreeRDP makes has
// the options for it, macOS's own ones included.
static void test_line_watch(void) {
  int l = socket(AF_INET, SOCK_STREAM, 0);
  struct sockaddr_in a;
  memset(&a, 0, sizeof(a));
  a.sin_family = AF_INET;
  a.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
  socklen_t len = sizeof(a);
  assert(l >= 0 && bind(l, (struct sockaddr*)&a, len) == 0 && listen(l, 1) == 0);
  assert(getsockname(l, (struct sockaddr*)&a, &len) == 0);

  rdpContext* c = make_context(CONNECTION_TYPE_LAN);
  assert(c);
  const rdpTransportIo* io = freerdp_get_io_callbacks(c);
  assert(io && io->TCPConnect == ork_tcp_connect);
  int fd = io->TCPConnect(c, c->settings, "127.0.0.1", ntohs(a.sin_port), 5000);
  assert(fd >= 0);
  int on = 0;
  len = sizeof(on);
  assert(getsockopt(fd, SOL_SOCKET, SO_KEEPALIVE, &on, &len) == 0 && on);
  assert(tcp_option(fd, TCP_KEEPINTVL) == LINE_EVERY && tcp_option(fd, TCP_KEEPCNT) == LINE_PROBES);
#ifdef __APPLE__
  assert(tcp_option(fd, TCP_KEEPALIVE) == LINE_IDLE && tcp_option(fd, TCP_RXT_CONNDROPTIME) == LINE_DROP);
#else
  assert(tcp_option(fd, TCP_KEEPIDLE) == LINE_IDLE && tcp_option(fd, TCP_USER_TIMEOUT) == LINE_DROP * 1000);
#endif
  close(fd);
  close(l);
  freerdp_client_context_free(c);
  printf("ok: a silent line is noticed\n");
}

int main(void) {
  g_out = tmpfile();
  assert(g_out);
  g_proto_fd = fileno(g_out);

  CliprdrClientContext clip;
  memset(&clip, 0, sizeof(clip));
  clip.ClientFormatListResponse = fake_list_response;
  clip.ClientFormatDataRequest = fake_request;
  clip.ClientFormatDataResponse = fake_data_response;
  clip.ClientFormatList = fake_list;
  clip_init(&clip);
  g_clip_ready = 1;

  test_server_copy_choice(&clip);
  test_responses_in_order(&clip);
  test_mac_image(&clip);
  test_certificate();
  test_no_answer_retry();
  test_cursor_gone();
  test_line_watch();
  printf("all clip tests passed\n");
  return 0;
}
