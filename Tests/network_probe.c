// Test-only fixture. Not included in the shipped application.
#include <arpa/inet.h>
#include <errno.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/wait.h>
#include <unistd.h>
extern char **environ;

static int probe(const char *port, int expect_allow) {
    int fd = socket(AF_INET, SOCK_STREAM, 0);
    int error = 0;
    if (fd < 0) {
        error = errno;
    } else {
        struct sockaddr_in target = {0};
        target.sin_len = sizeof(target);
        target.sin_family = AF_INET;
        target.sin_port = htons((unsigned short)atoi(port));
        target.sin_addr.s_addr = htonl(INADDR_LOOPBACK);
        if (connect(fd, (struct sockaddr *)&target, sizeof(target)) != 0) error = errno;
        close(fd);
    }
    fprintf(stderr, "%s loopback connection: %s\n", expect_allow ? "positive control" : "sandbox", error ? strerror(error) : "connected");
    if (expect_allow) return error != 0;
    // A refused connection or an unavailable server is not a successful denial.
    return error != EPERM && error != EACCES;
}
int main(int argc, char **argv) {
    if (argc < 3) return 2;
    if (strcmp(argv[1], "allow") == 0) return probe(argv[2], 1);
    if (strcmp(argv[1], "deny") == 0) return probe(argv[2], 0);
    if (strcmp(argv[1], "parent") != 0 || argc != 4) return 2;
    if (probe(argv[2], 0) != 0) return 1;
    pid_t pid; int status;
    char *args[] = {argv[3], "deny", argv[2], NULL};
    int rc = posix_spawn(&pid, argv[3], NULL, NULL, args, environ);
    if (rc != 0) { fprintf(stderr, "spawn: %s\n", strerror(rc)); return 1; }
    if (waitpid(pid, &status, 0) != pid || !WIFEXITED(status) || WEXITSTATUS(status) != 0) return 1;
    return 0;
}
