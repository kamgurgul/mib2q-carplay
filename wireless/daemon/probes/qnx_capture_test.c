/* Real-child regression for the production capture/reap engine. */
#include <assert.h>
#include <errno.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

extern int mhi2q_qnx_capture(const char *, char *const [], char *, unsigned, int *);
extern int mhi2q_qnx_capture_tail(const char *, char *const [], char *, unsigned, unsigned, int *,
                                  unsigned long long *);
#define TAIL_LINES 20000
static void child(const char *mode) {
    if (!strcmp(mode, "done")) {
        puts("stdout"); fputs("stderr\n", stderr);
        char value;
        assert(read(0, &value, 1) < 0 && errno == EBADF);
        exit(0);
    }
    if (!strcmp(mode, "fail")) exit(7);
    if (!strcmp(mode, "lines")) {
        for (int n = 0; n < TAIL_LINES; ++n) printf("line %05d\n", n);
        exit(0);
    }
    if (!strcmp(mode, "overflow")) {
        for (int n = 0; n < 32768; ++n) putchar('x');
        exit(0);
    }
    signal(SIGTERM, SIG_IGN);
    printf("PID=%ld\n", (long)getpid()); fflush(stdout);
    if (!strcmp(mode, "closed")) { close(1); close(2); }
    if (!strcmp(mode, "flood")) {
        char bytes[4096]; memset(bytes, 'y', sizeof(bytes));
        for (;;) if (write(1, bytes, sizeof(bytes)) < 0) exit(0);
    }
    for (;;) pause();
}
int main(int argc, char **argv) {
    if (argc == 3 && !strcmp(argv[1], "--child")) child(argv[2]);
    const char *self = getenv("MHI2Q_CAPTURE_TEST_PATH");
    if (!self) self = argv[0];
    char output[128]; int incomplete;
    char *args[] = {(char *)self, "--child", "done", 0};
    for (int n = 0; n < 10; ++n) {
        int count = mhi2q_qnx_capture(self, args, output, sizeof(output), &incomplete);
        if (count <= 0 || incomplete)
            fprintf(stderr, "capture done iteration=%d result=%d incomplete=%d output=%s\n", n, count, incomplete, output);
        assert(count > 0 && !incomplete);
        assert(strstr(output, "stdout") && strstr(output, "stderr"));
    }
    args[2] = "fail";
    assert(mhi2q_qnx_capture(self, args, output, sizeof(output), &incomplete) == -EIO);
    assert(!incomplete);
    args[2] = "overflow";
    assert(mhi2q_qnx_capture(self, args, output, sizeof(output), &incomplete) == -EOVERFLOW);
    assert(!incomplete && strlen(output) == sizeof(output) - 1);
    for (int n = 0; n < 3; ++n) {
        args[2] = n == 0 ? "hang" : n == 1 ? "closed" : "flood";
        assert(mhi2q_qnx_capture(self, args, output, sizeof(output), &incomplete) == -ETIMEDOUT);
        assert(incomplete);
        long pid = 0; assert(sscanf(output, "PID=%ld", &pid) == 1 && pid > 0);
        assert(waitpid((pid_t)pid, 0, WNOHANG) == -1 && errno == ECHILD);
    }
    assert(mhi2q_qnx_capture("/no/such/program", args, output, sizeof(output), &incomplete) == -ENOENT);
    assert(!incomplete);
    assert(mhi2q_qnx_capture(self, args, output, 1, &incomplete) == -EINVAL);
    /* Tail mode: an oldest-first log larger than the buffer keeps its newest lines. */
    {
        char tail[256]; unsigned long long total = 0;
        char *largs[] = {(char *)self, "--child", "lines", 0};
        int kept = mhi2q_qnx_capture_tail(self, largs, tail, sizeof(tail), 5000, &incomplete, &total);
        assert(kept > 0 && !incomplete && (size_t)kept == strlen(tail));
        assert(total == (unsigned long long)TAIL_LINES * strlen("line 00000\n"));
        char last[32]; snprintf(last, sizeof(last), "line %05d\n", TAIL_LINES - 1);
        assert(strlen(tail) >= strlen(last) && !strcmp(tail + strlen(tail) - strlen(last), last));
        /* Output that fits is kept whole, counted once. */
        char *dargs[] = {(char *)self, "--child", "done", 0};
        kept = mhi2q_qnx_capture_tail(self, dargs, tail, sizeof(tail), 5000, &incomplete, &total);
        assert(kept > 0 && !incomplete && total == (unsigned long long)kept);
        assert(strstr(tail, "stdout") && strstr(tail, "stderr"));
        /* Its own deadline: a hung child times out well before the 3 s default. */
        char *hargs[] = {(char *)self, "--child", "hang", 0};
        assert(mhi2q_qnx_capture_tail(self, hargs, tail, sizeof(tail), 300, &incomplete, &total) == -ETIMEDOUT);
        assert(incomplete);
        long pid = 0; assert(sscanf(tail, "PID=%ld", &pid) == 1 && pid > 0);
        assert(waitpid((pid_t)pid, 0, WNOHANG) == -1 && errno == ECHILD);
        assert(mhi2q_qnx_capture_tail(self, hargs, tail, sizeof(tail), 0, &incomplete, &total) == -EINVAL);
    }
    puts("capture: output, EOF, failure, overflow, TERM-resistant timeout, flood deadline, reap and "
         "tail mode passed");
    return 0;
}
