#ifndef ORKESTRO_CLIBCURL_SHIM_H
#define ORKESTRO_CLIBCURL_SHIM_H
// curl_easy_setopt / curl_easy_getinfo are variadic, which Swift cannot call: typed wrappers.
#define CURL_DISABLE_TYPECHECK 1
#include <curl/curl.h>

typedef size_t (*orx_io_cb)(char *data, size_t size, size_t count, void *user);
typedef int (*orx_xfer_cb)(void *user, curl_off_t dltotal, curl_off_t dlnow, curl_off_t ultotal, curl_off_t ulnow);

static inline CURLcode orx_set_long(CURL *h, CURLoption o, long v) { return curl_easy_setopt(h, o, v); }
static inline CURLcode orx_set_off(CURL *h, CURLoption o, curl_off_t v) { return curl_easy_setopt(h, o, v); }
static inline CURLcode orx_set_str(CURL *h, CURLoption o, const char *v) { return curl_easy_setopt(h, o, v); }
static inline CURLcode orx_set_ptr(CURL *h, CURLoption o, void *v) { return curl_easy_setopt(h, o, v); }
static inline CURLcode orx_set_slist(CURL *h, CURLoption o, struct curl_slist *v) { return curl_easy_setopt(h, o, v); }
static inline CURLcode orx_set_io(CURL *h, CURLoption o, orx_io_cb v) { return curl_easy_setopt(h, o, v); }
static inline CURLcode orx_set_xfer(CURL *h, orx_xfer_cb v) { return curl_easy_setopt(h, CURLOPT_XFERINFOFUNCTION, v); }

static inline CURLcode orx_get_long(CURL *h, CURLINFO i, long *v) { return curl_easy_getinfo(h, i, v); }
static inline CURLcode orx_get_str(CURL *h, CURLINFO i, char **v) { return curl_easy_getinfo(h, i, v); }
static inline CURLcode orx_get_certinfo(CURL *h, struct curl_certinfo **v) { return curl_easy_getinfo(h, CURLINFO_CERTINFO, v); }

/* Plain ints for Swift (some of these are enums or macros whose import type differs between curl versions). */
static inline long orx_usessl_all(void) { return (long)CURLUSESSL_ALL; }
static inline long orx_ftp_singlecwd(void) { return (long)CURLFTPMETHOD_SINGLECWD; }
#endif
