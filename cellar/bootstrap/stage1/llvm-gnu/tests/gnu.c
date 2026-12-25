/* SPDX-FileCopyrightText: © 2026 Austin Seipp
 * SPDX-License-Identifier: Apache-2.0
 *
 * What a program asks of glibc beyond compiling: threads and their
 * cancellation, which unwinds through libgcc_s, thread-local storage, IFUNCs,
 * symbol versions, locales, character conversion and name service. Also
 * libunwind's own interface.
 */
#define _GNU_SOURCE
#define UNW_LOCAL_ONLY
#include <assert.h>
#include <execinfo.h>
#include <gnu/libc-version.h>
#include <iconv.h>
#include <libunwind.h>
#include <locale.h>
#include <math.h>
#include <netdb.h>
#include <pthread.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <wchar.h>

static __thread int local = 5;
static int cleaned;

static void clean(void *arg)
{
    cleaned += *(int *)arg;
}

static void *wait_forever(void *arg)
{
    local = 7;
    pthread_cleanup_push(clean, arg);
    for (;;)
        pause();
    pthread_cleanup_pop(0);
    return NULL;
}

static void *leave(void *arg)
{
    pthread_cleanup_push(clean, arg);
    pthread_exit(arg);
    pthread_cleanup_pop(0);
}

static __attribute__((noinline)) int callers(void)
{
    unw_context_t context;
    unw_cursor_t cursor;
    int count = 0;
    assert(unw_getcontext(&context) == 0 && unw_init_local(&cursor, &context) == 0);
    while (unw_step(&cursor) > 0)
        count++;
    return count;
}

int main(void)
{
    /* Not under NDEBUG: every check is the test. */
    pthread_t thread;
    void *result;
    int one = 1;
    assert(pthread_create(&thread, NULL, wait_forever, &one) == 0);
    assert(pthread_cancel(thread) == 0);
    assert(pthread_join(thread, &result) == 0 && result == PTHREAD_CANCELED);
    assert(pthread_create(&thread, NULL, leave, &one) == 0);
    assert(pthread_join(thread, &result) == 0 && result == &one);
    assert(cleaned == 2 && local == 5);

    void *frames[16];
    assert(backtrace(frames, 16) >= 2);
    assert(callers() >= 1);

    volatile double two = 2;
    assert(fabs(sqrt(two) * sqrt(two) - 2) < 1e-15 && fabs(exp(log(two)) - 2) < 1e-15);
    char *copy = malloc(1 << 20);
    memset(copy, 'x', 1 << 20);
    assert(memchr(copy, 'y', 1 << 20) == NULL);
    free(copy);

    /* Only the C locale and a few conversions are inside libc.so.6. */
    assert(setlocale(LC_ALL, "C") != NULL);
    wchar_t wide[4];
    assert(mbstowcs(wide, "ab", 4) == 2 && wide[1] == L'b');
    iconv_t conversion = iconv_open("UCS-2LE", "UTF-8");
    assert(conversion != (iconv_t)-1);
    char in[] = "\xc3\xa9", out[4], *from = in, *to = out;
    size_t left = 2, room = 4;
    assert(iconv(conversion, &from, &left, &to, &room) == 0 && out[0] == (char)0xe9 && out[1] == 0);

    struct addrinfo hints = {.ai_flags = AI_NUMERICHOST, .ai_family = AF_INET}, *address;
    assert(getaddrinfo("127.0.0.1", "80", &hints, &address) == 0);
    freeaddrinfo(address);
    printf("glibc %s\n", gnu_get_libc_version());
}
