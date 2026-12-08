#ifndef ORX_CSANDBOX_H
#define ORX_CSANDBOX_H

/// Shut this process into a macOS sandbox with the given rules (the text of a profile).
/// 0: done, for the rest of the process's life. Otherwise the reason is written to `err`.
/// Where there is no such sandbox (Linux) nothing happens and the answer is -1.
int orx_sandbox_apply(const char *profile, char *err, unsigned long errlen);

/// 1 where orx_sandbox_apply can work (macOS).
int orx_sandbox_available(void);

#endif
