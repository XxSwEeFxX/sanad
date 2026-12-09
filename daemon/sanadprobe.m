/* sanadprobe -- one run, one copyable answer.
 *
 * The checks themselves live in sanadprobe_core.m, because the daemon runs the
 * same block in-process: a shell-launched binary is subject to the code
 * signing rules of the shell it was launched from, and the daemon is not.
 */
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <string.h>
#include "sanadprobe_core.h"

int main(int argc, char *argv[]) {
    static char block[8192];
    @autoreleasepool {
        sanadprobe_block(block, sizeof block);
        fputs(block, stdout);
        fflush(stdout);
    }
    return 0;
}
