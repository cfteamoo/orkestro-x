// Tests for the input framing (inbuf.c): split messages, growth, oversized messages skipped.
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#include "inbuf.h"

typedef struct {
  int count;
  uint8_t types[64];
  uint32_t lens[64];
  uint8_t last_byte[64];
} Seen;

static void on_msg(uint8_t type, const uint8_t* p, uint32_t len, void* ctx) {
  Seen* s = (Seen*)ctx;
  s->types[s->count] = type;
  s->lens[s->count] = len;
  s->last_byte[s->count] = len ? p[len - 1] : 0;
  s->count++;
}

static size_t put_msg(uint8_t* out, uint8_t type, uint32_t len, uint8_t fill) {
  out[0] = type;
  out[1] = (uint8_t)(len >> 24);
  out[2] = (uint8_t)(len >> 16);
  out[3] = (uint8_t)(len >> 8);
  out[4] = (uint8_t)len;
  memset(out + 5, fill, len);
  return 5 + len;
}

// Feed `data` in chunks of `chunk` bytes, as reads from a pipe would.
static void feed(InBuf* in, const uint8_t* data, size_t n, size_t chunk, Seen* seen) {
  for (size_t off = 0; off < n;) {
    size_t k = n - off < chunk ? n - off : chunk;
    if (in->have + k > in->cap) assert(inbuf_reserve(in, in->have + k));
    memcpy(in->buf + in->have, data + off, k);
    in->have += k;
    off += k;
    inbuf_process(in, on_msg, seen);
  }
}

int main(void) {
  // 1. Small messages split at every byte boundary.
  {
    uint8_t data[64];
    size_t n = 0;
    n += put_msg(data + n, 1, 6, 0x11);
    n += put_msg(data + n, 2, 4, 0x22);
    n += put_msg(data + n, 9, 0, 0);
    for (size_t chunk = 1; chunk <= n; chunk++) {
      InBuf in = {0};
      Seen s = {0};
      feed(&in, data, n, chunk, &s);
      assert(s.count == 3 && s.types[0] == 1 && s.types[1] == 2 && s.types[2] == 9);
      assert(s.lens[0] == 6 && s.last_byte[1] == 0x22 && in.have == 0);
      inbuf_free(&in);
    }
    printf("split: ok\n");
  }
  // 2. A message larger than the first buffer: the buffer grows and it arrives whole.
  {
    size_t big = 3 * 1024 * 1024;
    uint8_t* data = malloc(big + 64);
    size_t n = put_msg(data, 6, (uint32_t)big, 0x5a);
    n += put_msg(data + n, 1, 6, 0x33);
    InBuf in = {0};
    Seen s = {0};
    feed(&in, data, n, 65536, &s);
    assert(s.count == 2 && s.types[0] == 6 && s.lens[0] == big && s.last_byte[0] == 0x5a);
    assert(s.types[1] == 1 && s.last_byte[1] == 0x33);
    inbuf_free(&in);
    free(data);
    printf("grow: ok\n");
  }
  // 3. Oversized message: skipped whole, the next messages are still read correctly.
  {
    uint8_t* data = malloc(4096);
    size_t n = put_msg(data, 1, 6, 0x10);
    n += put_msg(data + n, 6, 2000, 0x77); // over max_msg below
    n += put_msg(data + n, 2, 4, 0x44);
    n += put_msg(data + n, 1, 6, 0x55);
    for (size_t chunk = 1; chunk <= 700; chunk += 37) {
      InBuf in = {.max_msg = 1024};
      Seen s = {0};
      feed(&in, data, n, chunk, &s);
      assert(s.count == 3);
      assert(s.types[0] == 1 && s.types[1] == 2 && s.last_byte[1] == 0x44 && s.last_byte[2] == 0x55);
      assert(in.skip == 0 && in.have == 0);
      inbuf_free(&in);
    }
    free(data);
    printf("oversized: ok\n");
  }
  printf("all inbuf tests passed\n");
  return 0;
}
