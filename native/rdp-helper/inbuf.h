// Length-prefixed messages from the parent: [u8 type][u32 len, big-endian][payload].
// The buffer grows for large messages up to max_msg; a larger message is skipped whole,
// so the next header is still read in the right place (the stream never gets out of step).

#pragma once

#include <stddef.h>
#include <stdint.h>

#define INBUF_MAX_MSG ((size_t)32 * 1024 * 1024 + 16)

typedef struct {
  uint8_t* buf;
  size_t have, cap;
  size_t skip;    // bytes of an oversized message still to drop
  size_t max_msg; // 0 = INBUF_MAX_MSG
} InBuf;

typedef void (*inbuf_handler)(uint8_t type, const uint8_t* payload, uint32_t len, void* ctx);

/** Make room for at least `need` bytes. Returns 0 when out of memory. */
int inbuf_reserve(InBuf* in, size_t need);

/** Handle every complete message in the buffer; keep an incomplete one for later. */
void inbuf_process(InBuf* in, inbuf_handler handler, void* ctx);

void inbuf_free(InBuf* in);
