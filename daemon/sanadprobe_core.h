/* One probe block, produced without printing, so the daemon can run the same
 * checks the standalone binary runs and hand the text to a file. */
#ifndef SANADPROBE_CORE_H
#define SANADPROBE_CORE_H
#include <stddef.h>

/* Fills out with the whole numbered block, lines 0 to 8 and the verdict.
 * Returns nothing; a buffer too small is left empty rather than truncated. */
void sanadprobe_block(char *out, size_t cap);

#endif
