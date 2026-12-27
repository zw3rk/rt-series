/* Copyright 2026 Moritz Angermann <moritz@zw3rk.com>, zw3rk pte. ltd.
 * SPDX-License-Identifier: Apache-2.0
 */
#define _GNU_SOURCE 1
#define _DARWIN_C_SOURCE 1
#include <errno.h>
#include <inttypes.h>
#include <pthread.h>
#include <signal.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/mman.h>
#include <sys/wait.h>
#include <unistd.h>

enum { PAYLOAD = 4096, CHILD_OK = 37 };
static volatile sig_atomic_t delivered;

static void receive(int signo)
{
    delivered = signo;
}

struct work {
    const unsigned char *bytes;
    uint32_t checksum;
};

static void *sum_bytes(void *arg)
{
    struct work *job = arg;
    uint32_t sum = 0;
    for (size_t i = 0; i < PAYLOAD; ++i)
        sum = (sum * 33u) ^ job->bytes[i];
    job->checksum = sum;
    return arg;
}

/* Only the new image produces the bytes. The parent also checks EOF and
 * the nonzero exit code, so a successful fork alone cannot pass. */
static int produce(void)
{
    const char *marker = getenv("E2E_CHILD");
    if (marker == NULL || strcmp(marker, "ready") != 0)
        return 10;
    unsigned char bytes[PAYLOAD];
    for (size_t i = 0; i < PAYLOAD; ++i)
        bytes[i] = (unsigned char)(i * 17u + i / 13u);
    size_t pos = 0;
    while (pos < PAYLOAD) {
        ssize_t n = write(STDOUT_FILENO, bytes + pos, PAYLOAD - pos);
        if (n < 0 && errno == EINTR)
            continue;
        if (n <= 0)
            return 11;
        pos += (size_t)n;
    }
    return CHILD_OK;
}

static int collect(const char *path, unsigned char *bytes)
{
    int fd[2];
    if (pipe(fd) < 0)
        return 1;
    pid_t child = fork();
    if (child < 0)
        return 2;
    if (child == 0) {
        char *args[] = { "lifecycle", "emit", NULL };
        char *env[] = { "E2E_CHILD=ready", NULL };
        if (close(fd[0]) < 0 || dup2(fd[1], STDOUT_FILENO) < 0 ||
            close(fd[1]) < 0)
            _exit(12);
        execve(path, args, env);
        _exit(13);
    }
    if (close(fd[1]) < 0)
        return 3;
    size_t pos = 0;
    unsigned char extra;
    ssize_t n;
    do {
        n = pos < PAYLOAD ? read(fd[0], bytes + pos, PAYLOAD - pos)
                          : read(fd[0], &extra, 1);
        if (n > 0)
            pos += (size_t)n;
    } while (pos <= PAYLOAD && (n > 0 || (n < 0 && errno == EINTR)));
    int status;
    if (close(fd[0]) < 0 || wait4(child, &status, 0, NULL) != child ||
        !WIFEXITED(status) || WEXITSTATUS(status) != CHILD_OK ||
        n != 0 || pos != PAYLOAD)
        return 4;
    return 0;
}

int main(int argc, char **argv)
{
    if (argc == 2 && strcmp(argv[1], "emit") == 0)
        return produce();
    if (argc != 1)
        return 20;
    unsigned char *page = mmap(NULL, PAYLOAD, PROT_READ | PROT_WRITE,
                               MAP_PRIVATE | MAP_ANONYMOUS, -1, 0);
    if (page == MAP_FAILED)
        return 21;
    int rc = collect(argv[0], page);
    if (rc != 0)
        return rc;
    if (mprotect(page, PAYLOAD, PROT_READ) < 0)
        return 22;
    struct sigaction sa = {0};
    sa.sa_handler = receive;
    if (sigemptyset(&sa.sa_mask) < 0 || sigaction(SIGUSR1, &sa, NULL) < 0 ||
        raise(SIGUSR1) != 0 || delivered != SIGUSR1)
        return 23;
    struct work job = {page, 0};
    pthread_t thread;
    void *result = NULL;
    if (pthread_create(&thread, NULL, sum_bytes, &job) != 0 ||
        pthread_join(thread, &result) != 0 || result != &job)
        return 24;
    if (munmap(page, PAYLOAD) < 0)
        return 25;
    return printf("lifecycle checksum=%08" PRIx32 "\n", job.checksum) < 0 ? 26 : 0;
}
