#include "inbuf.h"

#include <stdlib.h>
#include <string.h>

int inbuf_reserve(InBuf* in, size_t need) {
  if (need <= in->cap) return 1;
  size_t cap = in->cap ? in->cap : 65536;
  while (cap < need) cap *= 2;
  uint8_t* nb = (uint8_t*)realloc(in->buf, cap);
  if (!nb) return 0;
  in->buf = nb;
  in->cap = cap;
  return 1;
}

void inbuf_process(InBuf* in, inbuf_handler handler, void* ctx) {
  const size_t max_msg = in->max_msg ? in->max_msg : INBUF_MAX_MSG;
  size_t off = 0;
  for (;;) {
    if (in->skip) { // rest of an oversized message
      size_t n = in->have - off < in->skip ? in->have - off : in->skip;
      off += n;
      in->skip -= n;
      if (in->skip) break;
      continue;
    }
    if (in->have - off < 5) break;
    const uint8_t* m = in->buf + off;
    uint8_t type = m[0];
    uint32_t len = ((uint32_t)m[1] << 24) | ((uint32_t)m[2] << 16) | ((uint32_t)m[3] << 8) | m[4];
    if ((size_t)len + 5 > max_msg) { // too large: skip it whole
      off += 5;
      in->skip = len;
      continue;
    }
    if (in->have - off - 5 < len) { // incomplete: make room for the whole message and wait
      if (!inbuf_reserve(in, off + 5 + (size_t)len)) {
        off += 5;
        in->skip = len;
        continue;
      }
      break;
    }
    handler(type, m + 5, len, ctx);
    off += 5 + len;
  }
  if (off > 0) {
    memmove(in->buf, in->buf + off, in->have - off);
    in->have -= off;
  }
}

void inbuf_free(InBuf* in) {
  free(in->buf);
  in->buf = NULL;
  in->have = in->cap = in->skip = 0;
}
