/* SPDX-FileCopyrightText: © 2026 Austin Seipp
 * SPDX-License-Identifier: Apache-2.0
 *
 * tmpfile in TMPDIR and not always in /tmp, which no action has. */
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

FILE *bootstrap_tmpfile(void)
{
    const char *directory = getenv("TMPDIR");
    char path[4096];
    int length = snprintf(path, sizeof path, "%s/makeXXXXXX", directory && *directory ? directory : "/tmp");
    if (length < 0 || (size_t)length >= sizeof path)
        return NULL;
    int fd = mkstemp(path);
    if (fd < 0)
        return NULL;
    unlink(path);
    FILE *file = fdopen(fd, "w+");
    if (!file)
        close(fd);
    return file;
}
