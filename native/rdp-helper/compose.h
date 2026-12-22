// File names as Windows writes them.
#pragma once

/** `utf8` with «й», «ё» or "é" as one character each: macOS may hold them in two parts, the letter
    and its mark, and the server would get a name that looks the same and is another one. A new
    string (free it), or NULL when there is nothing to change or it can't be read. */
char* ork_compose(const char* utf8);
