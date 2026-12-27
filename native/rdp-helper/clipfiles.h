// Clipboard file transfer (MS-RDPECLIP file streams) in both directions.
#pragma once

#include <freerdp/client/cliprdr.h>
#include <winpr/wtypes.h>

/** Format id Orkestro uses when it offers files to the server ("FileGroupDescriptorW"). */
#define CF_LOCAL_FGD_ID 0xC0F1

// ---- server → Mac ----

/** A new clipboard channel: nothing is known of the server, nothing is being downloaded. */
void cf_reset(void);
/** The server said whether it can lock its clipboard (CB_CAN_LOCK_CLIPDATA). */
void cf_server_can_lock(BOOL can);
/** The server copied something (called before the format list is answered): the files announced
    earlier are forgotten, new ones are locked. A download goes on if its files are locked. */
void cf_new_server_copy(CliprdrClientContext* clip, const CLIPRDR_FORMAT_LIST* list);
/** Something was copied on the Mac. TRUE: the server must not be told now, a download would lose its
    files; cf_send_held_copy() is called after it. */
BOOL cf_hold_local_copy(void);
/** Defined in helper.c: tell the server what the Mac clipboard holds. */
void cf_send_held_copy(CliprdrClientContext* clip);
/** Server format list: if it contains files, request the file list. Returns TRUE if handled. */
BOOL cf_on_server_format_list(CliprdrClientContext* clip, const CLIPRDR_FORMAT_LIST* list);
/** Data response: if it answers our file list request, announce the files. Returns TRUE if handled. */
BOOL cf_on_data_response(const CLIPRDR_FORMAT_DATA_RESPONSE* resp);
/** Download the announced files into dir (the parent decides when). */
void cf_download(CliprdrClientContext* clip, const char* dir);
/** Stop the download; without one, forget the announced files. */
void cf_dismiss(CliprdrClientContext* clip);
UINT cf_on_file_contents_response(CliprdrClientContext* clip, const CLIPRDR_FILE_CONTENTS_RESPONSE* resp);

// ---- Mac → server ----

/** Files copied on the Mac: newline-separated absolute paths. Returns TRUE if there are files. */
BOOL cf_set_local_files(const char* lines, size_t len);
BOOL cf_has_local_files(void);
void cf_clear_local_files(void);
/** Server asks for our file list. Returns TRUE if handled. */
BOOL cf_on_data_request(CliprdrClientContext* clip, const CLIPRDR_FORMAT_DATA_REQUEST* req);
UINT cf_on_file_contents_request(CliprdrClientContext* clip, const CLIPRDR_FILE_CONTENTS_REQUEST* req);
/** The server locks our file list, or lets it go. */
UINT cf_on_server_lock(CliprdrClientContext* clip, const CLIPRDR_LOCK_CLIPBOARD_DATA* lock);
UINT cf_on_server_unlock(CliprdrClientContext* clip, const CLIPRDR_UNLOCK_CLIPBOARD_DATA* unlock);
