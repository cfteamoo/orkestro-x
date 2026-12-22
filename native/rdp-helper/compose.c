// A file of its own: CoreFoundation's and WinPR's headers don't go together.
#include "compose.h"

#include <stdlib.h>
#include <string.h>

#ifdef __APPLE__
#include <CoreFoundation/CoreFoundation.h>

char* ork_compose(const char* utf8) {
  CFStringRef s = CFStringCreateWithCString(kCFAllocatorDefault, utf8, kCFStringEncodingUTF8);
  if (!s) return NULL;
  CFMutableStringRef m = CFStringCreateMutableCopy(kCFAllocatorDefault, 0, s);
  CFRelease(s);
  if (!m) return NULL;
  CFStringNormalize(m, kCFStringNormalizationFormC);
  CFIndex cap = CFStringGetMaximumSizeForEncoding(CFStringGetLength(m), kCFStringEncodingUTF8) + 1;
  char* out = cap > 0 ? (char*)malloc((size_t)cap) : NULL;
  if (out && (!CFStringGetCString(m, out, cap, kCFStringEncodingUTF8) || !strcmp(out, utf8))) {
    free(out);
    out = NULL;
  }
  CFRelease(m);
  return out;
}
#else
// The tests on Linux: names are left as they are.
char* ork_compose(const char* utf8) {
  (void)utf8;
  return NULL;
}
#endif
