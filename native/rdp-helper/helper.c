// Orkestro RDP helper (one process per RDP session).
//
// Connects to an RDP server with FreeRDP 3.x using software GDI (BGRA32 framebuffer),
// streams changed tiles to the parent process and receives input from it. The parent
// (Orkestro main process) draws the frames on a canvas inside a tab. Owning the pixels
// lets Orkestro control scaling, the mouse wheel, the cursor and the clipboard itself.
//
// Protocol (binary, lengths and coordinates big-endian):
//   helper → parent:  [u8 type][u32 len][payload]   (written to a dedicated fd, see g_proto_fd)
//     1 SIZE   : u16 width, u16 height (no picture follows until the server draws one; the parent
//                starts the new frame black)
//     2 TILE   : u16 x, u16 y, u16 w, u16 h, then w*h*4 bytes RGBA (alpha always 255)
//     3 INFO   : utf8 "key=value" lines (for Connection info)
//     4 CLIP   : utf8 text copied on the server
//     5 CURNEW : u32 id, u16 w, u16 h, u16 hotX, u16 hotY, then w*h*4 bytes RGBA
//     6 CURSET : u32 id
//     7 CURHIDE: (empty)
//     8 CURDEF : (empty)
//     9 LOG    : utf8 text ("connected", "retrying", "error: ...", "copy: ..." (for the log), ...)
//    10 FILES  : files copied on the server, lines "isDir\tsize\trelative/path"
//    11 FPROGRESS: u8 direction (0 down, 1 up), u32 index, u32 count, u64 done, u64 total
//    12 FDONE  : utf8 folder the files were downloaded to
//    13 FERROR : error code ("server-changed", "write-failed", "image-too-large", …)
//    14 FRAME  : (empty) end of a frame — the tiles since the last FRAME are drawn together
//    15 IMAGE  : u8 format (0 PNG, 1 DIB), then the image copied on the server (up to 30 MB)
//    16 IMGREQ : u8 format (0 PNG, 1 DIB) — the server pastes the Mac image; answered by IMGDATA
//    17 CERT   : "host\nport\nflags\n" + the server's certificate chain (PEM) — answered by CERTOK
//    18 CURGONE: u32 id — this cursor won't be set any more (another one took its place)
//   parent → helper (stdin): [u8 type][u32 len][payload]
//     1 MOUSE  : u16 flags (PTR_FLAGS_*), u16 x, u16 y
//     2 KEY    : u16 flags (KBD_FLAGS_*), u16 scancode
//     3 RESIZE : u16 width, u16 height [, u16 desktopScale, u16 deviceScale]  (Display Control)
//     4 UNICODE: u16 flags, u16 code
//     5 WHEEL  : s16 delta (120 = one notch; positive = up/right), u8 horizontal
//     6 CLIP   : utf8 text copied on the Mac (empty = the Mac clipboard was cleared)
//     7 FDOWNLOAD: utf8 folder to download the announced server files into
//     8 FLOCAL : newline-separated absolute paths copied in Finder
//     9 FDISMISS: stop the download of the server files; without one, forget the announced files
//    10 SYNC   : u32 lock-key flags (KBD_SYNC_*: Caps Lock, Num Lock …)
//    11 XMOUSE : u16 flags (PTR_XFLAGS_*: back / forward buttons), u16 x, u16 y
//    12 IMAGE  : (empty) the Mac clipboard holds an image — offered to the server as PNG and DIB
//    13 IMGDATA: the image for the oldest unanswered IMGREQ, in the requested format (empty = none)
//    14 CERTOK : u8 1 = connect, 0 = stop (answer to CERT; read while connecting)
//    15 PASSWORD: utf8 password (may be empty) — always the first message, read before anything else
//   Messages up to INBUF_MAX_MSG (32 MB) are accepted; larger ones are skipped whole (see inbuf.c).
//
// Arguments: host port user domain width height
// Environment:
//   ORK_RDP_BOX  — the sandbox: the one folder the helper may write to and read the user's files from
//   ORK_RDP_HIDE — folders it may not read, one per line
//   (the password is neither an argument nor in the environment: ps shows both; see PASSWORD)
//   ORK_RDP_OPTS — "gfx=auto|noh264|classic;font=1;comp=1;themes=1;wallpaper=1;menuanim=1;fulldrag=1
//                   [;dsf=200;devsf=180][;bpp=32;clip=1;snd=local|remote|off;nla=1][;console=1][;cert=1]
//                   [;retry=1]"

#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <libgen.h>
#include <limits.h>
#include <netinet/in.h>
#include <netinet/tcp.h>
#include <pthread.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/socket.h>
#include <unistd.h>

#include <freerdp/freerdp.h>
#include <freerdp/client.h>
#include <freerdp/client/channels.h>
#include <freerdp/client/cliprdr.h>
#include <freerdp/client/disp.h>
#include <freerdp/client/rdpgfx.h>
#include <freerdp/channels/cliprdr.h>
#include <freerdp/channels/disp.h>
#include <freerdp/channels/rdpgfx.h>
#include <freerdp/codec/color.h>
#include <freerdp/event.h>
#include <freerdp/gdi/gdi.h>
#include <freerdp/gdi/gfx.h>
#include <freerdp/graphics.h>
#include <freerdp/input.h>
#include <freerdp/transport_io.h>
#include <winpr/string.h>
#include <winpr/synch.h>
#include <winpr/user.h>

#include "box.h"
#include "clipfiles.h"
#include "inbuf.h"
#include "proto.h"

// The FreeRDP 3 client API requires the context to start with rdpClientContext
// (which itself starts with rdpContext); otherwise FreeRDP writes past the struct.
typedef struct {
  rdpClientContext common;
} orkContext;

// ---- options ----

typedef struct {
  char gfx[16]; // auto | noh264 | classic
  int font, comp, themes, wallpaper, menuanim, fulldrag; // 1 = on, 0 = off
  int dsf, devsf;                                         // Windows scale factors (100 = none)
  int bpp;                                                // color depth: 32, 24, 16, 15
  int clip;                                               // shared clipboard
  char snd[8];                                            // local | remote | off
  int nla;                                                // Network Level Authentication
  int console;                                            // console (admin) session, like mstsc /admin
  int cert;                                               // the app checks the server certificate
  int retry;                                              // the VPN just came up: retry once if no answer
} Options;

static Options g_opt = {"auto", 1, 1, 1, 1, 1, 1, 100, 100, 32, 1, "local", 1, 0, 0, 0};

// Returns 0 for a string that doesn't fit: cut short, it would lose the options at its end
// (the certificate check is the last one), so the helper refuses to start with it.
static int parse_options(const char* s) {
  if (!s) return 1;
  char buf[512];
  if (strlen(s) >= sizeof(buf)) return 0;
  snprintf(buf, sizeof(buf), "%s", s);
  for (char* tok = strtok(buf, ";"); tok; tok = strtok(NULL, ";")) {
    char* eq = strchr(tok, '=');
    if (!eq) continue;
    *eq = 0;
    const char* k = tok;
    const char* v = eq + 1;
    int on = (v[0] == '1');
    if (!strcmp(k, "gfx")) snprintf(g_opt.gfx, sizeof(g_opt.gfx), "%s", v);
    else if (!strcmp(k, "font")) g_opt.font = on;
    else if (!strcmp(k, "comp")) g_opt.comp = on;
    else if (!strcmp(k, "themes")) g_opt.themes = on;
    else if (!strcmp(k, "wallpaper")) g_opt.wallpaper = on;
    else if (!strcmp(k, "menuanim")) g_opt.menuanim = on;
    else if (!strcmp(k, "fulldrag")) g_opt.fulldrag = on;
    else if (!strcmp(k, "dsf")) g_opt.dsf = atoi(v);
    else if (!strcmp(k, "devsf")) g_opt.devsf = atoi(v);
    else if (!strcmp(k, "bpp")) {
      int b = atoi(v);
      if (b == 32 || b == 24 || b == 16 || b == 15) g_opt.bpp = b;
    } else if (!strcmp(k, "clip")) g_opt.clip = on;
    else if (!strcmp(k, "snd")) snprintf(g_opt.snd, sizeof(g_opt.snd), "%s", v);
    else if (!strcmp(k, "nla")) g_opt.nla = on;
    else if (!strcmp(k, "console")) g_opt.console = on;
    else if (!strcmp(k, "cert")) g_opt.cert = on;
    else if (!strcmp(k, "retry")) g_opt.retry = on;
  }
  return 1;
}

// ---- output to the parent (binary, length-prefixed) ----

// The protocol goes to a dedicated fd (a copy of the original stdout). stdout itself is
// redirected to stderr so that library output (printf, FreeRDP logging) cannot corrupt it.
static int g_proto_fd = STDOUT_FILENO;
// FreeRDP calls back from several threads (channels, graphics pipeline): serialize writes.
static pthread_mutex_t g_out_lock = PTHREAD_MUTEX_INITIALIZER;

static int write_all(const void* buf, size_t len) {
  const uint8_t* p = (const uint8_t*)buf;
  while (len > 0) {
    ssize_t n = write(g_proto_fd, p, len);
    if (n <= 0) {
      if (errno == EINTR) continue;
      return -1;
    }
    p += n;
    len -= (size_t)n;
  }
  return 0;
}

void send_msg(uint8_t type, const void* payload, uint32_t len) {
  uint8_t hdr[5];
  hdr[0] = type;
  put_be32(hdr + 1, len);
  pthread_mutex_lock(&g_out_lock);
  if (write_all(hdr, 5) == 0 && len) write_all(payload, len);
  pthread_mutex_unlock(&g_out_lock);
}

void send_log(const char* s) { send_msg(9, s, (uint32_t)strlen(s)); }

static void send_size(uint16_t w, uint16_t h) {
  uint8_t p[4];
  put_be16(p, w);
  put_be16(p + 2, h);
  send_msg(1, p, 4);
}

/** End of a frame: the app draws all tiles up to here at once (no half-updated picture). */
static void send_frame_end(void) { send_msg(14, NULL, 0); }

// One tile: header + RGBA pixels copied row by row from the framebuffer. Alpha is set to 255 here
// (cheap in C), so the app can put the pixels on the canvas as they are.
static void send_tile(rdpGdi* gdi, int x, int y, int w, int h) {
  if (w <= 0 || h <= 0) return;
  if (x < 0) { w += x; x = 0; }
  if (y < 0) { h += y; y = 0; }
  if (x + w > (int)gdi->width) w = (int)gdi->width - x;
  if (y + h > (int)gdi->height) h = (int)gdi->height - y;
  if (w <= 0 || h <= 0) return;

  uint32_t bytes = (uint32_t)w * (uint32_t)h * 4u;
  uint32_t len = 8 + bytes;
  uint8_t* buf = (uint8_t*)malloc(len);
  if (!buf) return;
  put_be16(buf, (uint16_t)x);
  put_be16(buf + 2, (uint16_t)y);
  put_be16(buf + 4, (uint16_t)w);
  put_be16(buf + 6, (uint16_t)h);
  uint8_t* dst = buf + 8;
  const UINT32 stride = gdi->stride;
  const size_t row_bytes = (size_t)w * 4;
  for (int row = 0; row < h; row++) {
    const uint8_t* src = gdi->primary_buffer + (size_t)(y + row) * stride + (size_t)x * 4;
    memcpy(dst, src, row_bytes);
    for (size_t i = 3; i < row_bytes; i += 4) dst[i] = 0xFF;
    dst += row_bytes;
  }
  send_msg(2, buf, len);
  free(buf);
}

// ---- Connection info ----

static int g_gfx_active = 0;
static int g_retried_autodetect = 0;
// The first connection attempt when a second may follow (retry=1): a server silent for 8 s is not
// coming, so the second attempt starts sooner (the TCP handshake takes well under a second).
#define FIRST_TRY_TIMEOUT_MS 8000
static int g_first_try = 1;

static void send_info(rdpContext* context) {
  rdpSettings* s = context->settings;
  char buf[1024];
  snprintf(buf, sizeof(buf),
           "desktop=%ux%u\n"
           "colorDepth=%u\n"
           "connectionType=%u\n"
           "retriedWithAutodetect=%d\n"
           "networkAutoDetect=%d\n"
           "graphicsMode=%s\n"
           "graphicsPipeline=%s\n"
           "h264Offered=%d\n"
           "remoteFx=%d\n"
           "performanceFlags=0x%08x\n"
           "fontSmoothing=%d\n"
           "desktopComposition=%d\n"
           "visualStyles=%d\n"
           "wallpaper=%d\n"
           "menuAnimations=%d\n"
           "fullWindowDrag=%d\n"
           "desktopScale=%u\n"
           "deviceScale=%u\n"
           "clipboard=%d\n"
           "audio=%s\n"
           "nla=%d\n"
           "console=%d\n"
           "certificateCheck=%d\n",
           freerdp_settings_get_uint32(s, FreeRDP_DesktopWidth),
           freerdp_settings_get_uint32(s, FreeRDP_DesktopHeight),
           freerdp_settings_get_uint32(s, FreeRDP_ColorDepth),
           freerdp_settings_get_uint32(s, FreeRDP_ConnectionType), g_retried_autodetect,
           freerdp_settings_get_bool(s, FreeRDP_NetworkAutoDetect), g_opt.gfx,
           g_gfx_active ? "active" : (freerdp_settings_get_bool(s, FreeRDP_SupportGraphicsPipeline) ? "offered" : "off"),
           freerdp_settings_get_bool(s, FreeRDP_GfxH264), freerdp_settings_get_bool(s, FreeRDP_RemoteFxCodec),
           freerdp_settings_get_uint32(s, FreeRDP_PerformanceFlags),
           freerdp_settings_get_bool(s, FreeRDP_AllowFontSmoothing),
           freerdp_settings_get_bool(s, FreeRDP_AllowDesktopComposition),
           !freerdp_settings_get_bool(s, FreeRDP_DisableThemes),
           !freerdp_settings_get_bool(s, FreeRDP_DisableWallpaper),
           !freerdp_settings_get_bool(s, FreeRDP_DisableMenuAnims),
           !freerdp_settings_get_bool(s, FreeRDP_DisableFullWindowDrag),
           freerdp_settings_get_uint32(s, FreeRDP_DesktopScaleFactor),
           freerdp_settings_get_uint32(s, FreeRDP_DeviceScaleFactor),
           freerdp_settings_get_bool(s, FreeRDP_RedirectClipboard),
           g_opt.snd,
           freerdp_settings_get_bool(s, FreeRDP_NlaSecurity),
           freerdp_settings_get_bool(s, FreeRDP_ConsoleSession), g_opt.cert);
  send_msg(3, buf, (uint32_t)strlen(buf));
}

// ---- paint callbacks ----

static BOOL ork_begin_paint(rdpContext* context) {
  rdpGdi* gdi = context->gdi;
  gdi->primary->hdc->hwnd->invalid->null = TRUE;
  gdi->primary->hdc->hwnd->ninvalid = 0;
  return TRUE;
}

static BOOL ork_end_paint(rdpContext* context) {
  rdpGdi* gdi = context->gdi;
  HGDI_WND hwnd = gdi->primary->hdc->hwnd;
  int n = hwnd->ninvalid;
  for (int i = 0; i < n; i++) {
    HGDI_RGN r = &hwnd->cinvalid[i];
    send_tile(gdi, r->x, r->y, r->w, r->h);
  }
  if (n > 0) send_frame_end();
  hwnd->invalid->null = TRUE;
  hwnd->ninvalid = 0;
  return TRUE;
}

// FreeRDP calls this for a new desktop size and also when the graphics pipeline starts (even with
// the same size). A new screen buffer is filled with white by FreeRDP, so it is never sent as a
// picture: the parent only learns a new size and starts a black frame; the server's own drawing
// follows through ork_end_paint. The same size: nothing changes for the parent.
static BOOL ork_desktop_resize(rdpContext* context) {
  rdpGdi* gdi = context->gdi;
  UINT32 w = freerdp_settings_get_uint32(context->settings, FreeRDP_DesktopWidth);
  UINT32 h = freerdp_settings_get_uint32(context->settings, FreeRDP_DesktopHeight);
  BOOL same = gdi->width == (INT32)w && gdi->height == (INT32)h;
  if (!gdi_resize(gdi, w, h)) return FALSE;
  if (!same) send_size((uint16_t)w, (uint16_t)h);
  send_info(context);
  return TRUE;
}

// ---- remote cursor ----

typedef struct {
  rdpPointer pointer;
  UINT32 id;
} orkPointer;

static UINT32 g_next_pointer_id = 1;

static BOOL ork_pointer_new(rdpContext* context, rdpPointer* pointer) {
  orkPointer* p = (orkPointer*)pointer;
  p->id = g_next_pointer_id++;
  UINT32 w = pointer->width, h = pointer->height;
  if (w == 0 || h == 0 || w > 512 || h > 512) return TRUE;

  uint32_t bytes = w * h * 4;
  uint8_t* buf = (uint8_t*)calloc(1, 16 + bytes);
  if (!buf) return FALSE;
  put_be32(buf, p->id);
  put_be16(buf + 4, (uint16_t)w);
  put_be16(buf + 6, (uint16_t)h);
  put_be16(buf + 8, (uint16_t)pointer->xPos);
  put_be16(buf + 10, (uint16_t)pointer->yPos);
  if (!freerdp_image_copy_from_pointer_data(buf + 12, PIXEL_FORMAT_RGBA32, w * 4, 0, 0, w, h, pointer->xorMaskData,
                                            pointer->lengthXorMask, pointer->andMaskData, pointer->lengthAndMask,
                                            pointer->xorBpp, &context->gdi->palette)) {
    free(buf);
    return TRUE; // keep the session alive; the local cursor stays
  }
  send_msg(5, buf, 12 + bytes);
  free(buf);
  return TRUE;
}

// The session is over: FreeRDP throws its cursors away one by one, which nobody needs to hear.
static int g_ending = 0;

// FreeRDP keeps as many cursors as the server may name again and frees the one whose place a new
// one takes; the app drops its copy too (a server that makes cursors all the time, an animated
// one, say, would fill its memory over the days).
static void ork_pointer_free(rdpContext* context, rdpPointer* pointer) {
  (void)context;
  if (g_ending) return;
  uint8_t b[4];
  put_be32(b, ((orkPointer*)pointer)->id);
  send_msg(18, b, 4);
}

static BOOL ork_pointer_set(rdpContext* context, rdpPointer* pointer) {
  (void)context;
  uint8_t b[4];
  put_be32(b, ((orkPointer*)pointer)->id);
  send_msg(6, b, 4);
  return TRUE;
}

static BOOL ork_pointer_set_null(rdpContext* context) {
  (void)context;
  send_msg(7, NULL, 0);
  return TRUE;
}

static BOOL ork_pointer_set_default(rdpContext* context) {
  (void)context;
  send_msg(8, NULL, 0);
  return TRUE;
}

static BOOL ork_pointer_set_position(rdpContext* context, UINT32 x, UINT32 y) {
  (void)context;
  (void)x;
  (void)y;
  return TRUE;
}

static void register_pointer(rdpContext* context) {
  rdpPointer pointer;
  memset(&pointer, 0, sizeof(pointer));
  pointer.size = sizeof(orkPointer);
  pointer.New = ork_pointer_new;
  pointer.Free = ork_pointer_free;
  pointer.Set = ork_pointer_set;
  pointer.SetNull = ork_pointer_set_null;
  pointer.SetDefault = ork_pointer_set_default;
  pointer.SetPosition = ork_pointer_set_position;
  graphics_register_pointer(context->graphics, &pointer);
}

// ---- clipboard (text and images, both directions; files in clipfiles.c) ----

static CliprdrClientContext* g_clip = NULL;
static pthread_mutex_t g_clip_lock = PTHREAD_MUTEX_INITIALIZER;
static char* g_local_text = NULL; // last text copied on the Mac (owned by g_clip_lock)
static int g_local_image = 0;     // the Mac clipboard holds an image (data comes from the parent)
static int g_image_waiting = 0;   // image requests passed to the parent and not answered yet
static int g_clip_ready = 0;

/** Format id Orkestro uses when it offers the Mac image as PNG (CF_DIB is offered as well). */
#define CF_LOCAL_PNG_ID 0xC0F2
/** Images larger than this are not copied (the parent's limit, MAX_IMAGE_BYTES). */
#define MAX_IMAGE_BYTES (30u * 1024 * 1024)

// Data requests we sent to the server, in order. The responses come in the same order but do
// not say which format they carry; a server that copies twice quickly would otherwise get its
// image read as text.
enum { REQ_NONE, REQ_FILES, REQ_TEXT, REQ_PNG, REQ_DIB };
#define REQ_MAX 8
static int g_req[REQ_MAX];
static int g_req_head = 0, g_req_n = 0; // under g_clip_lock

static void req_push(int kind) {
  pthread_mutex_lock(&g_clip_lock);
  if (g_req_n < REQ_MAX) g_req[(g_req_head + g_req_n++) % REQ_MAX] = kind;
  pthread_mutex_unlock(&g_clip_lock);
}

static int req_pop(void) {
  pthread_mutex_lock(&g_clip_lock);
  int kind = REQ_NONE;
  if (g_req_n) {
    kind = g_req[g_req_head];
    g_req_head = (g_req_head + 1) % REQ_MAX;
    g_req_n--;
  }
  pthread_mutex_unlock(&g_clip_lock);
  return kind;
}

static UINT clip_request(CliprdrClientContext* clip, UINT32 formatId, int kind) {
  CLIPRDR_FORMAT_DATA_REQUEST req;
  memset(&req, 0, sizeof(req));
  req.common.msgType = CB_FORMAT_DATA_REQUEST;
  req.requestedFormatId = formatId;
  req_push(kind);
  UINT rc = clip->ClientFormatDataRequest(clip, &req);
  if (rc != CHANNEL_RC_OK) { // not sent: no response will come
    pthread_mutex_lock(&g_clip_lock);
    if (g_req_n) g_req_n--;
    pthread_mutex_unlock(&g_clip_lock);
  }
  return rc;
}

// Offer what the Mac clipboard holds: files (copied in Finder), an image (PNG and DIB) or text.
static UINT clip_send_format_list(CliprdrClientContext* clip) {
  char fgdName[] = "FileGroupDescriptorW";
  char pngName[] = "PNG";
  CLIPRDR_FORMAT text = {.formatId = CF_UNICODETEXT, .formatName = NULL};
  CLIPRDR_FORMAT files = {.formatId = CF_LOCAL_FGD_ID, .formatName = fgdName};
  CLIPRDR_FORMAT image[2] = {{.formatId = CF_LOCAL_PNG_ID, .formatName = pngName}, {.formatId = CF_DIB, .formatName = NULL}};
  CLIPRDR_FORMAT_LIST list;
  memset(&list, 0, sizeof(list));
  list.common.msgType = CB_FORMAT_LIST;
  pthread_mutex_lock(&g_clip_lock);
  int have_text = g_local_text != NULL;
  int have_image = g_local_image;
  pthread_mutex_unlock(&g_clip_lock);
  if (cf_has_local_files()) {
    list.numFormats = 1;
    list.formats = &files;
  } else if (have_image) {
    list.numFormats = 2;
    list.formats = image;
  } else {
    list.numFormats = have_text ? 1 : 0;
    list.formats = have_text ? &text : NULL;
  }
  return clip->ClientFormatList(clip, &list);
}

static UINT clip_monitor_ready(CliprdrClientContext* clip, const CLIPRDR_MONITOR_READY* mr) {
  (void)mr;
  CLIPRDR_GENERAL_CAPABILITY_SET general;
  memset(&general, 0, sizeof(general));
  general.capabilitySetType = CB_CAPSTYPE_GENERAL;
  general.capabilitySetLength = CB_CAPSTYPE_GENERAL_LEN;
  general.version = CB_CAPS_VERSION_2;
  // File streams on; no local file paths are sent to the server.
  general.generalFlags = CB_USE_LONG_FORMAT_NAMES | CB_STREAM_FILECLIP_ENABLED | CB_FILECLIP_NO_FILE_PATHS |
                         CB_HUGE_FILE_SUPPORT_ENABLED | CB_CAN_LOCK_CLIPDATA;
  CLIPRDR_CAPABILITIES caps;
  memset(&caps, 0, sizeof(caps));
  caps.common.msgType = CB_CLIP_CAPS;
  caps.cCapabilitiesSets = 1;
  caps.capabilitySets = (CLIPRDR_CAPABILITY_SET*)&general;
  UINT rc = clip->ClientCapabilities(clip, &caps);
  if (rc != CHANNEL_RC_OK) return rc;
  g_clip_ready = 1;
  return clip_send_format_list(clip);
}

static UINT clip_server_caps(CliprdrClientContext* clip, const CLIPRDR_CAPABILITIES* caps) {
  (void)clip;
  const CLIPRDR_GENERAL_CAPABILITY_SET* g = (const CLIPRDR_GENERAL_CAPABILITY_SET*)caps->capabilitySets;
  cf_server_can_lock(caps->cCapabilitiesSets && g && g->capabilitySetType == CB_CAPSTYPE_GENERAL &&
                     (g->generalFlags & CB_CAN_LOCK_CLIPDATA));
  return CHANNEL_RC_OK;
}

// The server copied: fetch files, else text, else an image (PNG when the app put one there, as
// Office and browsers do, else the DIB Windows always has). Text wins over an image: a table
// copied in Excel comes with a picture of the cells, but the text is what is wanted.
static UINT clip_server_format_list(CliprdrClientContext* clip, const CLIPRDR_FORMAT_LIST* list) {
  cf_new_server_copy(clip, list);
  CLIPRDR_FORMAT_LIST_RESPONSE resp;
  memset(&resp, 0, sizeof(resp));
  resp.common.msgType = CB_FORMAT_LIST_RESPONSE;
  resp.common.msgFlags = CB_RESPONSE_OK;
  UINT rc = clip->ClientFormatListResponse(clip, &resp);
  if (rc != CHANNEL_RC_OK) return rc;
  if (cf_on_server_format_list(clip, list)) {
    req_push(REQ_FILES); // its response can only arrive after this callback returns
    return CHANNEL_RC_OK;
  }
  BOOL text = FALSE, dib = FALSE;
  UINT32 png = 0;
  for (UINT32 i = 0; i < list->numFormats; i++) {
    const CLIPRDR_FORMAT* f = &list->formats[i];
    if (f->formatId == CF_UNICODETEXT) text = TRUE;
    else if (f->formatId == CF_DIB) dib = TRUE;
    else if (f->formatName && (!strcmp(f->formatName, "PNG") || !strcasecmp(f->formatName, "image/png"))) png = f->formatId;
  }
  if (text) return clip_request(clip, CF_UNICODETEXT, REQ_TEXT);
  if (png) return clip_request(clip, png, REQ_PNG);
  if (dib) return clip_request(clip, CF_DIB, REQ_DIB);
  return CHANNEL_RC_OK;
}

static UINT clip_server_format_list_response(CliprdrClientContext* clip, const CLIPRDR_FORMAT_LIST_RESPONSE* r) {
  (void)clip;
  (void)r;
  return CHANNEL_RC_OK;
}

static void clip_respond(CliprdrClientContext* clip, const BYTE* data, UINT32 len) {
  CLIPRDR_FORMAT_DATA_RESPONSE resp;
  memset(&resp, 0, sizeof(resp));
  resp.common.msgType = CB_FORMAT_DATA_RESPONSE;
  if (data && len) {
    resp.common.msgFlags = CB_RESPONSE_OK;
    resp.common.dataLen = len;
    resp.requestedFormatData = data;
  } else {
    resp.common.msgFlags = CB_RESPONSE_FAIL;
  }
  (void)clip->ClientFormatDataResponse(clip, &resp);
}

// The server pastes: answer with the Mac text in UTF-16LE, or ask the parent for the image
// (answered later, in order, by an IMGDATA message).
static UINT clip_server_data_request(CliprdrClientContext* clip, const CLIPRDR_FORMAT_DATA_REQUEST* req) {
  if (cf_on_data_request(clip, req)) return CHANNEL_RC_OK;
  if (req->requestedFormatId == CF_LOCAL_PNG_ID || req->requestedFormatId == CF_DIB) {
    pthread_mutex_lock(&g_clip_lock);
    int have = g_local_image;
    if (have) g_image_waiting++;
    pthread_mutex_unlock(&g_clip_lock);
    if (!have) {
      clip_respond(clip, NULL, 0);
      return CHANNEL_RC_OK;
    }
    uint8_t format = req->requestedFormatId == CF_DIB ? 1 : 0;
    send_msg(16, &format, 1);
    return CHANNEL_RC_OK;
  }
  WCHAR* wide = NULL;
  size_t wlen = 0;
  if (req->requestedFormatId == CF_UNICODETEXT) {
    pthread_mutex_lock(&g_clip_lock);
    if (g_local_text) wide = ConvertUtf8ToWCharAlloc(g_local_text, &wlen);
    pthread_mutex_unlock(&g_clip_lock);
  }
  clip_respond(clip, (const BYTE*)wide, wide ? (UINT32)((wlen + 1) * sizeof(WCHAR)) : 0);
  free(wide);
  return CHANNEL_RC_OK;
}

/** The parent's answer to an image request (empty: no image). */
static void clip_image_data(const uint8_t* p, uint32_t len) {
  pthread_mutex_lock(&g_clip_lock);
  int waiting = g_image_waiting;
  if (waiting) g_image_waiting--;
  CliprdrClientContext* clip = g_clip_ready ? g_clip : NULL;
  pthread_mutex_unlock(&g_clip_lock);
  if (waiting && clip) clip_respond(clip, p, len);
}

/** Header + data as one message, without copying the data. */
static void send_msg2(uint8_t type, const void* head, uint32_t hlen, const void* data, uint32_t dlen) {
  uint8_t hdr[5];
  hdr[0] = type;
  put_be32(hdr + 1, hlen + dlen);
  pthread_mutex_lock(&g_out_lock);
  if (write_all(hdr, 5) == 0 && write_all(head, hlen) == 0 && dlen) write_all(data, dlen);
  pthread_mutex_unlock(&g_out_lock);
}

// The server copied: forward the text or the image to the Mac.
static UINT clip_server_data_response(CliprdrClientContext* clip, const CLIPRDR_FORMAT_DATA_RESPONSE* resp) {
  (void)clip;
  int kind = req_pop();
  if (kind == REQ_FILES || kind == REQ_NONE) {
    if (cf_on_data_response(resp) || kind == REQ_FILES) return CHANNEL_RC_OK; // a stale file list is dropped
    kind = REQ_TEXT;
  }
  BOOL ok = resp->common.msgFlags == CB_RESPONSE_OK && resp->requestedFormatData;
  if (kind == REQ_PNG || kind == REQ_DIB) {
    if (!ok || !resp->common.dataLen) return CHANNEL_RC_OK;
    if (resp->common.dataLen > MAX_IMAGE_BYTES) {
      const char* e = "image-too-large";
      send_msg(13, e, (uint32_t)strlen(e));
      return CHANNEL_RC_OK;
    }
    uint8_t format = kind == REQ_DIB ? 1 : 0;
    send_msg2(15, &format, 1, resp->requestedFormatData, resp->common.dataLen);
    return CHANNEL_RC_OK;
  }
  if (!ok || resp->common.dataLen < 2) return CHANNEL_RC_OK;
  size_t outlen = 0;
  char* utf8 = ConvertWCharNToUtf8Alloc((const WCHAR*)resp->requestedFormatData, resp->common.dataLen / sizeof(WCHAR),
                                        &outlen);
  if (utf8) {
    send_msg(4, utf8, (uint32_t)strlen(utf8));
    free(utf8);
  }
  return CHANNEL_RC_OK;
}

static void clip_init(CliprdrClientContext* clip) {
  pthread_mutex_lock(&g_clip_lock);
  g_req_head = g_req_n = 0;
  g_image_waiting = 0;
  pthread_mutex_unlock(&g_clip_lock);
  cf_reset();
  g_clip = clip;
  clip->MonitorReady = clip_monitor_ready;
  clip->ServerCapabilities = clip_server_caps;
  clip->ServerFormatList = clip_server_format_list;
  clip->ServerFormatListResponse = clip_server_format_list_response;
  clip->ServerFormatDataRequest = clip_server_data_request;
  clip->ServerFormatDataResponse = clip_server_data_response;
  clip->ServerFileContentsRequest = cf_on_file_contents_request;
  clip->ServerFileContentsResponse = cf_on_file_contents_response;
  clip->ServerLockClipboardData = cf_on_server_lock;
  clip->ServerUnlockClipboardData = cf_on_server_unlock;
}

/** Something was copied on the Mac: tell the server, now or after the download it would break. */
static void offer_mac_copy(void) {
  if (g_clip && g_clip_ready && !cf_hold_local_copy()) clip_send_format_list(g_clip);
}

void cf_send_held_copy(CliprdrClientContext* clip) { (void)clip_send_format_list(clip); }

// Empty text = the Mac clipboard was cleared (e.g. a copied password expired): offer nothing.
static void clip_set_local_text(const char* text, size_t len) {
  cf_clear_local_files(); // text replaces files and images on the Mac clipboard
  pthread_mutex_lock(&g_clip_lock);
  free(g_local_text);
  g_local_text = len ? (char*)malloc(len + 1) : NULL;
  if (g_local_text) {
    memcpy(g_local_text, text, len);
    g_local_text[len] = 0;
  }
  g_local_image = 0;
  pthread_mutex_unlock(&g_clip_lock);
  offer_mac_copy();
}

/** The Mac clipboard holds an image now (it replaces text and files). */
static void clip_set_local_image(void) {
  cf_clear_local_files();
  pthread_mutex_lock(&g_clip_lock);
  free(g_local_text);
  g_local_text = NULL;
  g_local_image = 1;
  pthread_mutex_unlock(&g_clip_lock);
  offer_mac_copy();
}

// ---- dynamic resize (Display Control channel) ----

static DispClientContext* g_disp = NULL;
static int g_disp_ready = 0;
static pthread_mutex_t g_disp_lock = PTHREAD_MUTEX_INITIALIZER;
static UINT32 g_want_w = 0, g_want_h = 0;
static UINT32 g_want_dsf = 100, g_want_devsf = 100;
static UINT32 g_sent_dsf = 100;
static rdpContext* g_context = NULL;

static void disp_apply_locked(void) {
  if (!g_disp || !g_disp_ready || !g_want_w || !g_want_h || !g_context) return;
  UINT32 cw = freerdp_settings_get_uint32(g_context->settings, FreeRDP_DesktopWidth);
  UINT32 ch = freerdp_settings_get_uint32(g_context->settings, FreeRDP_DesktopHeight);
  UINT32 w = g_want_w & ~1u; // width must be even
  UINT32 h = g_want_h;
  if (w < 200) w = 200;
  if (h < 200) h = 200;
  if (w > 8192) w = 8192;
  if (h > 8192) h = 8192;
  if ((cw > w ? cw - w : w - cw) <= 2 && (ch > h ? ch - h : h - ch) <= 2 && g_want_dsf == g_sent_dsf) return;

  DISPLAY_CONTROL_MONITOR_LAYOUT layout;
  memset(&layout, 0, sizeof(layout));
  layout.Flags = DISPLAY_CONTROL_MONITOR_PRIMARY;
  layout.Width = w;
  layout.Height = h;
  layout.Orientation = ORIENTATION_LANDSCAPE;
  layout.DesktopScaleFactor = g_want_dsf;
  layout.DeviceScaleFactor = g_want_devsf;
  if (g_disp->SendMonitorLayout(g_disp, 1, &layout) != CHANNEL_RC_OK) send_log("info: resize request rejected");
  else {
    g_sent_dsf = g_want_dsf;
    freerdp_settings_set_uint32(g_context->settings, FreeRDP_DesktopScaleFactor, g_want_dsf);
    freerdp_settings_set_uint32(g_context->settings, FreeRDP_DeviceScaleFactor, g_want_devsf);
  }
}

static UINT disp_caps(DispClientContext* disp, UINT32 maxMonitors, UINT32 a, UINT32 b) {
  (void)disp;
  (void)maxMonitors;
  (void)a;
  (void)b;
  pthread_mutex_lock(&g_disp_lock);
  g_disp_ready = 1;
  disp_apply_locked();
  pthread_mutex_unlock(&g_disp_lock);
  return CHANNEL_RC_OK;
}

static void request_resize(UINT32 w, UINT32 h, UINT32 dsf, UINT32 devsf) {
  pthread_mutex_lock(&g_disp_lock);
  g_want_w = w;
  g_want_h = h;
  if (dsf >= 100 && dsf <= 500) g_want_dsf = dsf;
  if (devsf == 100 || devsf == 140 || devsf == 180) g_want_devsf = devsf;
  disp_apply_locked();
  pthread_mutex_unlock(&g_disp_lock);
}

// ---- channel events ----

static void on_channel_connected(void* ctx, const ChannelConnectedEventArgs* e) {
  rdpContext* context = (rdpContext*)ctx;
  if (strcmp(e->name, RDPGFX_DVC_CHANNEL_NAME) == 0) {
    gdi_graphics_pipeline_init(context->gdi, (RdpgfxClientContext*)e->pInterface);
    g_gfx_active = 1;
    send_info(context);
  } else if (strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) == 0) {
    clip_init((CliprdrClientContext*)e->pInterface);
  } else if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0) {
    DispClientContext* disp = (DispClientContext*)e->pInterface;
    pthread_mutex_lock(&g_disp_lock);
    g_disp = disp;
    disp->DisplayControlCaps = disp_caps;
    pthread_mutex_unlock(&g_disp_lock);
  } else {
    freerdp_client_OnChannelConnectedEventHandler(ctx, e);
  }
}

static void on_channel_disconnected(void* ctx, const ChannelDisconnectedEventArgs* e) {
  rdpContext* context = (rdpContext*)ctx;
  if (strcmp(e->name, RDPGFX_DVC_CHANNEL_NAME) == 0) {
    gdi_graphics_pipeline_uninit(context->gdi, (RdpgfxClientContext*)e->pInterface);
    g_gfx_active = 0;
  } else if (strcmp(e->name, CLIPRDR_SVC_CHANNEL_NAME) == 0) {
    pthread_mutex_lock(&g_clip_lock);
    g_clip = NULL;
    g_clip_ready = 0;
    g_image_waiting = 0;
    pthread_mutex_unlock(&g_clip_lock);
  } else if (strcmp(e->name, DISP_DVC_CHANNEL_NAME) == 0) {
    pthread_mutex_lock(&g_disp_lock);
    g_disp = NULL;
    g_disp_ready = 0;
    pthread_mutex_unlock(&g_disp_lock);
  } else {
    freerdp_client_OnChannelDisconnectedEventHandler(ctx, e);
  }
}

// ---- connection callbacks ----

static BOOL ork_post_connect(freerdp* instance) {
  if (!gdi_init(instance, PIXEL_FORMAT_RGBA32)) return FALSE;
  rdpContext* context = instance->context;
  rdpGdi* gdi = context->gdi;

  rdpUpdate* update = context->update;
  update->BeginPaint = ork_begin_paint;
  update->EndPaint = ork_end_paint;
  update->DesktopResize = ork_desktop_resize;
  register_pointer(context);

  // Only the size: the screen buffer is FreeRDP's blank white one until the server draws, so the
  // first FRAME the parent gets is the server's own picture.
  send_size((uint16_t)gdi->width, (uint16_t)gdi->height);
  send_info(context);
  send_log("connected");
  return TRUE;
}

static BOOL ork_pre_connect(freerdp* instance) {
  rdpContext* context = instance->context;
  rdpSettings* s = context->settings;
  freerdp_settings_set_bool(s, FreeRDP_SoftwareGdi, TRUE);
  freerdp_settings_set_uint32(s, FreeRDP_ColorDepth, (UINT32)g_opt.bpp);

  // Channels: clipboard (optional), resize on the fly, sound; no device redirection.
  freerdp_settings_set_bool(s, FreeRDP_RedirectClipboard, g_opt.clip ? TRUE : FALSE);
  freerdp_settings_set_bool(s, FreeRDP_SupportDisplayControl, TRUE);
  freerdp_settings_set_bool(s, FreeRDP_DynamicResolutionUpdate, TRUE);
  // Sound: "local" loads the rdpsnd channel (played through the Mac's audio output, FreeRDP picks
  // the platform backend); "remote" asks the server to keep playing it; "off" neither.
  BOOL local = !strcmp(g_opt.snd, "local");
  freerdp_settings_set_bool(s, FreeRDP_AudioPlayback, local);
  freerdp_settings_set_bool(s, FreeRDP_RemoteConsoleAudio, !strcmp(g_opt.snd, "remote"));
  freerdp_settings_set_bool(s, FreeRDP_AudioCapture, FALSE);
  freerdp_settings_set_bool(s, FreeRDP_DeviceRedirection, local); // rdpsnd rides on device redirection
  // NLA on: NLA and nothing else, like FreeRDP's own /sec:nla. With TLS and RDP security left
  // on (FreeRDP's defaults), whoever sits between the Mac and the server could answer "TLS
  // only": the client would agree and send the password in the open part of the logon.
  // NLA off: plain TLS / RDP security for old servers.
  freerdp_settings_set_bool(s, FreeRDP_NlaSecurity, g_opt.nla ? TRUE : FALSE);
  if (g_opt.nla) {
    freerdp_settings_set_bool(s, FreeRDP_TlsSecurity, FALSE);
    freerdp_settings_set_bool(s, FreeRDP_RdpSecurity, FALSE);
  }
  // Console (admin) session, like mstsc /admin.
  freerdp_settings_set_bool(s, FreeRDP_ConsoleSession, g_opt.console ? TRUE : FALSE);

  // Graphics mode.
  if (!strcmp(g_opt.gfx, "classic")) {
    freerdp_settings_set_bool(s, FreeRDP_SupportGraphicsPipeline, FALSE);
    freerdp_settings_set_bool(s, FreeRDP_RemoteFxCodec, FALSE);
  } else {
    BOOL h264 = strcmp(g_opt.gfx, "noh264") != 0;
    freerdp_settings_set_bool(s, FreeRDP_SupportGraphicsPipeline, TRUE);
    freerdp_settings_set_bool(s, FreeRDP_GfxH264, h264);
    freerdp_settings_set_bool(s, FreeRDP_GfxAVC444, h264);
    freerdp_settings_set_bool(s, FreeRDP_GfxAVC444v2, h264);
    freerdp_settings_set_bool(s, FreeRDP_GfxProgressive, TRUE);
    freerdp_settings_set_bool(s, FreeRDP_RemoteFxCodec, TRUE);
  }

  // Performance flags (explicit values; Windows ignores them unless the connection type is LAN).
  freerdp_settings_set_bool(s, FreeRDP_AllowFontSmoothing, g_opt.font);
  freerdp_settings_set_bool(s, FreeRDP_AllowDesktopComposition, g_opt.comp);
  freerdp_settings_set_bool(s, FreeRDP_DisableThemes, !g_opt.themes);
  freerdp_settings_set_bool(s, FreeRDP_DisableWallpaper, !g_opt.wallpaper);
  freerdp_settings_set_bool(s, FreeRDP_DisableMenuAnims, !g_opt.menuanim);
  freerdp_settings_set_bool(s, FreeRDP_DisableFullWindowDrag, !g_opt.fulldrag);
  freerdp_performance_flags_make(s);

  if (PubSub_SubscribeChannelConnected(context->pubSub, on_channel_connected) < 0) return FALSE;
  if (PubSub_SubscribeChannelDisconnected(context->pubSub, on_channel_disconnected) < 0) return FALSE;
  return TRUE;
}

// Step 1: accept the server certificate. Proper certificate checks come later.
// ---- server certificate ----
// Check off: FreeRDP ignores the certificate (FreeRDP_IgnoreCertificate). Check on: FreeRDP leaves
// it to the app (FreeRDP_ExternalCertificateManagement) — the chain goes to the parent (CERT), which
// compares it with the remembered one or asks the user, and the connection waits for the answer
// (CERTOK on stdin). FreeRDP's own certificate store in ~/.config is never used.

static char* g_accepted_cert = NULL; // accepted in this run: a retry doesn't ask again
static size_t g_accepted_len = 0;
static int g_cert_asked = 0;         // the user was asked during this connection attempt

static int read_exact(int fd, void* buf, size_t n) {
  uint8_t* p = (uint8_t*)buf;
  while (n) {
    ssize_t r = read(fd, p, n);
    if (r < 0 && errno == EINTR) continue;
    if (r <= 0) return -1;
    p += r;
    n -= (size_t)r;
  }
  return 0;
}

/** Wait for CERTOK; nothing else sent before the connection is up matters, so it is dropped. */
static int wait_cert_answer(void) {
  for (;;) {
    uint8_t h[5];
    if (read_exact(STDIN_FILENO, h, 5) != 0) return 0; // the app is gone: no
    uint32_t len = ((uint32_t)h[1] << 24) | ((uint32_t)h[2] << 16) | ((uint32_t)h[3] << 8) | h[4];
    uint8_t first = 0;
    while (len) {
      uint8_t chunk[4096];
      size_t n = len < sizeof(chunk) ? len : sizeof(chunk);
      if (read_exact(STDIN_FILENO, chunk, n) != 0) return 0;
      if (!first) first = chunk[0] ? chunk[0] : 2;
      len -= (uint32_t)n;
    }
    if (h[0] == 14) return first == 1;
  }
}

static int ork_verify_x509(freerdp* instance, const BYTE* data, size_t length, const char* hostname, UINT16 port,
                           DWORD flags) {
  (void)instance;
  if (!data || !length) return 0;
  if (g_accepted_cert && g_accepted_len == length && memcmp(g_accepted_cert, data, length) == 0) return 1;
  char head[512];
  int hl = snprintf(head, sizeof(head), "%s\n%u\n%u\n", hostname ? hostname : "", (unsigned)port, (unsigned)flags);
  if (hl < 0 || hl >= (int)sizeof(head)) return 0;
  g_cert_asked = 1;
  send_msg2(17, head, (uint32_t)hl, data, (uint32_t)length);
  if (!wait_cert_answer()) return 0;
  free(g_accepted_cert);
  g_accepted_cert = (char*)malloc(length);
  if (g_accepted_cert) {
    memcpy(g_accepted_cert, data, length);
    g_accepted_len = length;
  }
  return 1;
}

// Not used with either setting above; if FreeRDP ever asks, accept for this session only (it
// would otherwise store the certificate in ~/.config/freerdp).
static DWORD ork_verify_cert(freerdp* instance, const char* host, UINT16 port, const char* common_name,
                             const char* subject, const char* issuer, const char* fingerprint, DWORD flags) {
  (void)instance; (void)host; (void)port; (void)common_name;
  (void)subject; (void)issuer; (void)fingerprint; (void)flags;
  return g_opt.cert ? 0 : 2;
}

static DWORD ork_verify_changed_cert(freerdp* instance, const char* host, UINT16 port, const char* common_name,
                                     const char* subject, const char* issuer, const char* new_fp,
                                     const char* old_subject, const char* old_issuer, const char* old_fp, DWORD flags) {
  (void)instance; (void)host; (void)port; (void)common_name; (void)subject; (void)issuer;
  (void)new_fp; (void)old_subject; (void)old_issuer; (void)old_fp; (void)flags;
  return g_opt.cert ? 0 : 2;
}

static BOOL client_new(freerdp* instance, rdpContext* context) {
  (void)context;
  instance->PreConnect = ork_pre_connect;
  instance->PostConnect = ork_post_connect;
  instance->LoadChannels = freerdp_client_load_channels;
  instance->VerifyCertificateEx = ork_verify_cert;
  instance->VerifyChangedCertificateEx = ork_verify_changed_cert;
  instance->VerifyX509Certificate = ork_verify_x509;
  return TRUE;
}

static void client_free(freerdp* instance, rdpContext* context) {
  (void)instance;
  (void)context;
}

// ---- input from the parent ----

static uint16_t rd_be16(const uint8_t* p) { return (uint16_t)((p[0] << 8) | p[1]); }

// Mouse wheel: rotation is a 9-bit two's complement value in the low bits of the flags
// (bit 8 = PTR_FLAGS_WHEEL_NEGATIVE). Encoding the magnitude instead (as some clients do)
// makes downward steps ~13% larger than upward ones.
static void send_wheel(rdpInput* input, int delta, int horizontal) {
  UINT16 base = horizontal ? PTR_FLAGS_HWHEEL : PTR_FLAGS_WHEEL;
  while (delta != 0) {
    int step = delta > 120 ? 120 : (delta < -120 ? -120 : delta);
    freerdp_input_send_mouse_event(input, (UINT16)(base | ((UINT16)step & 0x1FF)), 0, 0);
    delta -= step;
  }
}

// One message from the parent (see the protocol at the top).
static void handle_msg(uint8_t type, const uint8_t* p, uint32_t len, void* ctx) {
  rdpContext* context = (rdpContext*)ctx;
  rdpInput* input = context->input;
  switch (type) {
      case 1:
        if (len >= 6) freerdp_input_send_mouse_event(input, rd_be16(p), rd_be16(p + 2), rd_be16(p + 4));
        break;
      case 2:
        if (len >= 4) freerdp_input_send_keyboard_event(input, rd_be16(p), rd_be16(p + 2));
        break;
      case 3:
        if (len >= 8) request_resize(rd_be16(p), rd_be16(p + 2), rd_be16(p + 4), rd_be16(p + 6));
        else if (len >= 4) request_resize(rd_be16(p), rd_be16(p + 2), 0, 0);
        break;
      case 4:
        if (len >= 4) freerdp_input_send_unicode_keyboard_event(input, rd_be16(p), rd_be16(p + 2));
        break;
      case 5:
        if (len >= 3) send_wheel(input, (int16_t)rd_be16(p), p[2]);
        break;
      case 6:
        clip_set_local_text((const char*)p, len);
        break;
      case 7: { // FDOWNLOAD
        char dir[PATH_MAX];
        size_t n = len < sizeof(dir) - 1 ? len : sizeof(dir) - 1;
        memcpy(dir, p, n);
        dir[n] = 0;
        cf_download(g_clip, dir);
        break;
      }
      case 8: // FLOCAL
        if (cf_set_local_files((const char*)p, len)) {
          pthread_mutex_lock(&g_clip_lock);
          free(g_local_text);
          g_local_text = NULL;
          g_local_image = 0;
          pthread_mutex_unlock(&g_clip_lock);
          offer_mac_copy();
        }
        break;
      case 9: // FDISMISS
        cf_dismiss(g_clip);
        break;
      case 10: // SYNC: lock keys as on the Mac (Caps Lock; Num Lock on — a Mac keypad always types digits)
        if (len >= 4) {
          uint32_t f = ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) | ((uint32_t)p[2] << 8) | p[3];
          freerdp_input_send_synchronize_event(input, f);
        }
        break;
      case 11: // XMOUSE: back / forward buttons
        if (len >= 6) freerdp_input_send_extended_mouse_event(input, rd_be16(p), rd_be16(p + 2), rd_be16(p + 4));
        break;
      case 12: // IMAGE: the Mac clipboard holds an image
        clip_set_local_image();
        break;
      case 13: // IMGDATA: the image the server asked for (empty: none)
        clip_image_data(p, len);
        break;
      default:
        break;
  }
}

// ---- OpenSSL: legacy provider (MD4 for NTLM/NLA) ----
// In OpenSSL 3+ MD4 lives in the separate "legacy" module, shipped next to the helper in
// libs/ossl-modules. Point OpenSSL at it and load the provider (keeping the default one).
// The functions are resolved with dlsym from the already loaded libcrypto: no extra link flags.
static void setup_openssl(const char* argv0) {
  char exe[PATH_MAX];
  if (realpath(argv0, exe)) {
    char mod[PATH_MAX];
    snprintf(mod, sizeof(mod), "%s/libs/ossl-modules", dirname(exe));
    if (access(mod, R_OK) == 0) setenv("OPENSSL_MODULES", mod, 1);
  }
  typedef void* (*try_load_fn)(void*, const char*, int);
  try_load_fn try_load = (try_load_fn)dlsym(RTLD_DEFAULT, "OSSL_PROVIDER_try_load");
  if (try_load && !try_load(NULL, "legacy", 1))
    fprintf(stderr, "orkestro: OpenSSL legacy provider not loaded (MD4/NTLM may fail)\n");
}

// Build self-test: with the bundled libraries the helper must be able to use MD4.
static int selftest(const char* argv0) {
  setup_openssl(argv0);
  typedef void* (*fetch_fn)(void*, const char*, const char*);
  fetch_fn fetch = (fetch_fn)dlsym(RTLD_DEFAULT, "EVP_MD_fetch");
  if (!fetch) {
    send_log("selftest: EVP_MD_fetch not found");
    return 3;
  }
  if (!fetch(NULL, "MD4", NULL)) {
    send_log("selftest: MD4 unavailable");
    return 3;
  }
  send_log("selftest ok md4");
  return 0;
}

// ---- connect ----

static const char *g_host, *g_user, *g_domain, *g_pw;
static int g_port, g_width, g_height;

// ---- a line that goes silent ----
//
// A server that lost its power, a way that broke somewhere behind the router: nothing says so, the
// line is just silent. A silent line is asked (keep-alive) after LINE_IDLE seconds, LINE_PROBES
// times, one every LINE_EVERY seconds; what was sent is given LINE_DROP seconds to be confirmed.
// Either way the session ends about 30 seconds after the last sign of life, and the app brings it
// back. FreeRDP sets this itself on Linux, but on macOS it does not say when to ask first (macOS
// has another name for it), so a quiet session was asked after two hours, and unconfirmed keys and
// clicks were sent again for minutes.
enum { LINE_IDLE = 15, LINE_EVERY = 5, LINE_PROBES = 3, LINE_DROP = 30 };

static void watch_line(int fd) {
#ifdef __APPLE__
  int idle = LINE_IDLE, drop = LINE_DROP;
  if (setsockopt(fd, IPPROTO_TCP, TCP_KEEPALIVE, &idle, sizeof(idle)) != 0 ||
      setsockopt(fd, IPPROTO_TCP, TCP_RXT_CONNDROPTIME, &drop, sizeof(drop)) != 0)
    fprintf(stderr, "orkestro: a silent line will be noticed late: %s\n", strerror(errno));
#else
  (void)fd;
#endif
}

static pTCPConnect g_tcp_connect = NULL;

static int ork_tcp_connect(rdpContext* context, rdpSettings* settings, const char* hostname, int port, DWORD timeout) {
  int fd = g_tcp_connect(context, settings, hostname, port, timeout);
  if (fd >= 0) watch_line(fd);
  return fd;
}

static BOOL set_line_watch(rdpContext* context) {
  rdpSettings* s = context->settings;
  if (!freerdp_settings_set_bool(s, FreeRDP_TcpKeepAlive, TRUE) ||
      !freerdp_settings_set_uint32(s, FreeRDP_TcpKeepAliveDelay, LINE_IDLE) ||
      !freerdp_settings_set_uint32(s, FreeRDP_TcpKeepAliveInterval, LINE_EVERY) ||
      !freerdp_settings_set_uint32(s, FreeRDP_TcpKeepAliveRetries, LINE_PROBES) ||
      !freerdp_settings_set_uint32(s, FreeRDP_TcpAckTimeout, LINE_DROP * 1000))
    return FALSE;
  const rdpTransportIo* io = freerdp_get_io_callbacks(context);
  if (!io || !io->TCPConnect) return FALSE;
  rdpTransportIo mine = *io;
  if (mine.TCPConnect != ork_tcp_connect) g_tcp_connect = mine.TCPConnect;
  mine.TCPConnect = ork_tcp_connect;
  return freerdp_set_io_callbacks(context, &mine);
}

static rdpContext* make_context(UINT32 connectionType) {
  RDP_CLIENT_ENTRY_POINTS cep;
  memset(&cep, 0, sizeof(cep));
  cep.Version = RDP_CLIENT_INTERFACE_VERSION;
  cep.Size = sizeof(cep);
  cep.ContextSize = sizeof(orkContext);
  cep.ClientNew = client_new;
  cep.ClientFree = client_free;

  rdpContext* context = freerdp_client_context_new(&cep);
  if (!context) return NULL;
  rdpSettings* s = context->settings;
  freerdp_settings_set_string(s, FreeRDP_ServerHostname, g_host);
  freerdp_settings_set_uint32(s, FreeRDP_ServerPort, (UINT32)g_port);
  freerdp_settings_set_string(s, FreeRDP_Username, g_user);
  if (g_domain && g_domain[0]) freerdp_settings_set_string(s, FreeRDP_Domain, g_domain);
  if (g_pw && g_pw[0]) freerdp_settings_set_string(s, FreeRDP_Password, g_pw);
  freerdp_settings_set_uint32(s, FreeRDP_DesktopWidth, (UINT32)(g_width & ~1));
  freerdp_settings_set_uint32(s, FreeRDP_DesktopHeight, (UINT32)g_height);
  // LAN: otherwise Windows ignores the performance flags. Bandwidth auto-detect stays on
  // (Windows Server 2012 breaks without it).
  freerdp_settings_set_uint32(s, FreeRDP_ConnectionType, connectionType);
  if (g_opt.retry && g_first_try) freerdp_settings_set_uint32(s, FreeRDP_TcpConnectTimeout, FIRST_TRY_TIMEOUT_MS);
  // High DPI: tell the server the Windows scale for the full-resolution desktop.
  if (g_opt.dsf > 100) {
    freerdp_settings_set_uint32(s, FreeRDP_DesktopScaleFactor, (UINT32)g_opt.dsf);
    freerdp_settings_set_uint32(s, FreeRDP_DeviceScaleFactor, (UINT32)g_opt.devsf);
  }
  freerdp_settings_set_bool(s, FreeRDP_NetworkAutoDetect, TRUE);
  if (g_opt.cert) freerdp_settings_set_bool(s, FreeRDP_ExternalCertificateManagement, TRUE);
  else freerdp_settings_set_bool(s, FreeRDP_IgnoreCertificate, TRUE);
  if (!set_line_watch(context)) fprintf(stderr, "orkestro: a silent line will be noticed late\n");
  return context;
}

static void send_error(rdpContext* context) {
  UINT32 code = freerdp_get_last_error(context);
  char msg[512];
  snprintf(msg, sizeof(msg), "error: %s (%s, 0x%08x)", freerdp_get_last_error_string(code),
           freerdp_get_last_error_name(code), code);
  send_log(msg);
}

// Retry once with connection type auto-detect if the server rejected the connection during
// setup — but not for network, name resolution or credential errors.
static int retryable(UINT32 code) {
  if (code == FREERDP_ERROR_AUTHENTICATION_FAILED) return 0;
  if ((code & 0xFFFF0000u) == 0x00020000u) {
    switch (code & 0xFFFFu) {
      case ERRCONNECT_DNS_NAME_NOT_FOUND:
      case ERRCONNECT_CONNECT_FAILED:
      case ERRCONNECT_AUTHENTICATION_FAILED:
      case ERRCONNECT_CONNECT_CANCELLED:
      case ERRCONNECT_PASSWORD_EXPIRED:
      case ERRCONNECT_ACCOUNT_DISABLED:
      case ERRCONNECT_PASSWORD_MUST_CHANGE:
      case ERRCONNECT_LOGON_FAILURE:
      case ERRCONNECT_WRONG_PASSWORD:
      case ERRCONNECT_ACCOUNT_RESTRICTION:
      case ERRCONNECT_ACCOUNT_LOCKED_OUT:
      case ERRCONNECT_LOGON_TYPE_NOT_GRANTED:
      case ERRCONNECT_NO_OR_MISSING_CREDENTIALS:
        return 0;
      default:
        return 1;
    }
  }
  return 1;
}

// The server never answered: no TCP connection, or its name did not resolve. FreeRDP sets these
// only while connecting the socket, so nothing (no password) has reached the server.
static int no_answer(UINT32 code) {
  return code == FREERDP_ERROR_CONNECT_FAILED || code == FREERDP_ERROR_DNS_NAME_NOT_FOUND;
}

int main(int argc, char** argv) {
  g_proto_fd = dup(STDOUT_FILENO);
  if (g_proto_fd < 0) g_proto_fd = STDOUT_FILENO;
  else dup2(STDERR_FILENO, STDOUT_FILENO);

  if (argc == 2 && strcmp(argv[1], "--selftest") == 0) return selftest(argv[0]);
  // The helper's own folder (its libraries are next to it).
  static char own[PATH_MAX];
  char exe[PATH_MAX];
  if (realpath(argv[0], exe)) snprintf(own, sizeof(own), "%s", dirname(exe));
  // Build check of the sandbox: --boxtest <writable folder> <hidden file> <file outside> <file in home>.
  if (argc == 6 && strcmp(argv[1], "--boxtest") == 0) return box_selftest(argv[2], argv[3], argv[4], argv[5], own);
  setup_openssl(argv[0]);

  if (argc < 7) {
    send_log("usage: helper host port user domain width height");
    return 2;
  }
  g_host = argv[1];
  g_port = atoi(argv[2]);
  g_user = argv[3];
  g_domain = argv[4];
  g_width = atoi(argv[5]);
  g_height = atoi(argv[6]);
  // The password: the first message on stdin.
  static char pw[1024];
  uint8_t head[5];
  if (read_exact(STDIN_FILENO, head, 5) != 0 || head[0] != 15) {
    send_log("error: the password did not arrive");
    return 2;
  }
  uint32_t pwlen = ((uint32_t)head[1] << 24) | ((uint32_t)head[2] << 16) | ((uint32_t)head[3] << 8) | head[4];
  if (pwlen >= sizeof(pw) || (pwlen > 0 && read_exact(STDIN_FILENO, pw, pwlen) != 0)) {
    send_log("error: the password did not arrive");
    return 2;
  }
  pw[pwlen] = 0;
  g_pw = pw;
  if (!parse_options(getenv("ORK_RDP_OPTS"))) {
    send_log("error: the connection options are too long");
    return 2;
  }
  // Before anything is read from the server the helper shuts itself in (box.h): it cannot read
  // the app's connections and key, write outside the clipboard folder or start programs.
  // The app names the folders. Without the sandbox there is no connection.
  const char* box = getenv("ORK_RDP_BOX");
  if (box && box[0]) {
    char why[512] = "";
    if (!box_apply(box, getenv("ORK_RDP_HIDE"), own, g_port, why, sizeof(why))) {
      fprintf(stderr, "orkestro: sandbox not applied: %s\n", why);
      send_log("error: the RDP helper could not be isolated (sandbox)");
      return 1;
    }
    fprintf(stderr, "orkestro: sandbox on\n");
  }
  g_want_dsf = g_sent_dsf = (UINT32)g_opt.dsf;
  g_want_devsf = (UINT32)g_opt.devsf;

  rdpContext* context = make_context(CONNECTION_TYPE_LAN);
  if (!context) {
    send_log("error: could not create the FreeRDP context");
    return 1;
  }
  g_context = context;
  if (!freerdp_connect(context->instance)) {
    UINT32 code = freerdp_get_last_error(context);
    g_first_try = 0;
    // The user accepted the certificate after a while and the server had given up waiting: once
    // more with the same settings (the certificate is accepted now, no second question).
    int cert_retry = g_cert_asked && g_accepted_cert && code != FREERDP_ERROR_AUTHENTICATION_FAILED;
    // The VPN came up just now and the server did not answer (its route may not have been
    // ready): once more with the same settings. The app shows "trying again".
    int net_retry = !cert_retry && g_opt.retry && no_answer(code);
    if (!cert_retry && !net_retry && !retryable(code)) {
      send_error(context);
      freerdp_client_context_free(context);
      return 1;
    }
    if (cert_retry) fprintf(stderr, "orkestro: connect failed (0x%08x) after the certificate question, retrying\n", code);
    else if (net_retry) {
      fprintf(stderr, "orkestro: no answer from the server (0x%08x) right after the VPN came up, retrying\n", code);
      send_log("retrying");
    } else
      fprintf(stderr, "orkestro: connect failed (0x%08x), retrying with connection type auto-detect\n", code);
    g_context = NULL;
    freerdp_client_context_free(context);
    g_retried_autodetect = !cert_retry && !net_retry;
    context = make_context(cert_retry || net_retry ? CONNECTION_TYPE_LAN : CONNECTION_TYPE_AUTODETECT);
    if (!context) {
      send_log("error: could not create the FreeRDP context");
      return 1;
    }
    g_context = context;
    if (!freerdp_connect(context->instance)) {
      send_error(context);
      freerdp_client_context_free(context);
      return 1;
    }
  }

  // stdin is non-blocking and waited on together with the FreeRDP event handles: the helper
  // sleeps until the server or the app has something (no polling timer — saves battery).
  int flags = fcntl(STDIN_FILENO, F_GETFL, 0);
  fcntl(STDIN_FILENO, F_SETFL, flags | O_NONBLOCK);
  HANDLE stdin_ev = CreateFileDescriptorEvent(NULL, FALSE, FALSE, STDIN_FILENO, WINPR_FD_READ);
  static InBuf in;
  if (!inbuf_reserve(&in, 65536)) {
    send_log("error: out of memory");
    freerdp_client_context_free(context);
    return 1;
  }

  BOOL running = TRUE;
  while (running) {
    HANDLE handles[64];
    DWORD count = freerdp_get_event_handles(context, handles, 63);
    if (count == 0) break;
    if (stdin_ev) handles[count++] = stdin_ev;
    // Without the stdin event (should not happen) fall back to a short poll.
    WaitForMultipleObjects(count, handles, FALSE, stdin_ev ? 1000 : 8);

    if (!freerdp_check_event_handles(context)) {
      if (freerdp_get_last_error(context) != FREERDP_ERROR_SUCCESS) send_error(context);
      break;
    }
    if (freerdp_shall_disconnect_context(context)) break;

    for (;;) { // read everything available
      if (in.have == in.cap && !inbuf_reserve(&in, in.cap * 2)) break;
      ssize_t n = read(STDIN_FILENO, in.buf + in.have, in.cap - in.have);
      if (n > 0) {
        in.have += (size_t)n;
        inbuf_process(&in, handle_msg, context);
        continue;
      }
      if (n == 0) running = FALSE; // stdin closed: Orkestro closed the session
      break;                       // EAGAIN: nothing more for now
    }
  }
  if (stdin_ev) CloseHandle(stdin_ev);

  // Why the server closed the session, when it said so (another logon with this account, an
  // administrator's disconnect, the idle limit...): its "error info" by name, for the tab.
  {
    UINT32 info = freerdp_error_info(context->instance);
    if (info != ERRINFO_SUCCESS && info != ERRINFO_NONE) {
      char msg[160];
      snprintf(msg, sizeof(msg), "ended: %s 0x%08x", freerdp_get_error_info_name(info), (unsigned)info);
      send_log(msg);
    }
  }

  g_ending = 1;
  freerdp_disconnect(context->instance);
  gdi_free(context->instance);
  g_context = NULL;
  freerdp_client_context_free(context);
  send_log("closed");
  return 0;
}
