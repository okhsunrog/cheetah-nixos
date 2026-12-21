// SPDX-License-Identifier: MIT
// Wait for DECON notifications. No checks, timers or subprocesses while lit.
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <poll.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

static int read_panel(int fd)
{
	char buf[3];
	ssize_t n = pread(fd, buf, sizeof(buf), 0);

	if (n != 2 || buf[1] != '\n' || (buf[0] != '0' && buf[0] != '1'))
		return -1;
	return buf[0] - '0';
}

static long long sleep_ms(void)
{
	struct timespec boot, mono;

	if (clock_gettime(CLOCK_BOOTTIME, &boot) || clock_gettime(CLOCK_MONOTONIC, &mono))
		return -1;
	return (boot.tv_sec - mono.tv_sec) * 1000LL + (boot.tv_nsec - mono.tv_nsec) / 1000000;
}

static int check_and_suspend(const char *command)
{
	int status;
	pid_t child = fork();

	if (child < 0)
		return -1;
	if (!child) {
		execl(command, command, "request", (char *)NULL);
		_exit(127);
	}
	while (waitpid(child, &status, 0) < 0) {
		if (errno != EINTR)
			return -1;
	}
	return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

int main(int argc, char **argv)
{
	char *end;
	long delay;
	int timeout;
	bool requested = false;
	long long before = 0;

	if (argc != 4)
		return 2;
	errno = 0;
	delay = strtol(argv[2], &end, 10);
	if (errno || *end || delay < 1 || delay > INT_MAX / 1000)
		return 2;

	struct pollfd panel = { .fd = open(argv[1], O_RDONLY | O_CLOEXEC), .events = POLLPRI };
	if (panel.fd < 0) {
		perror(argv[1]);
		return 1;
	}
	timeout = delay * 1000;
	for (;;) {
		int dark = read_panel(panel.fd);
		if (dark < 0) {
			fprintf(stderr, "Cannot read panel state from %s\n", argv[1]);
			return 1;
		}
		int rc = poll(&panel, 1, dark ? timeout : -1);
		if (rc < 0 && errno == EINTR)
			continue;
		if (rc < 0 || (panel.revents & (POLLHUP | POLLNVAL))) {
			fprintf(stderr, "Lost panel state notifications\n");
			return 1;
		}
		if (rc > 0) {
			// A transition, including a coalesced on/off, restarts the delay.
			timeout = delay * 1000;
			requested = false;
			continue;
		}
		// logind accepts a request before the suspend has actually run.
		// Back off on failed entry or an immediate wake.
		if (requested && sleep_ms() - before < 1000) {
			requested = false;
			timeout = 60000;
			continue;
		}
		before = sleep_ms();
		requested = check_and_suspend(argv[3]) == 0;
		timeout = requested ? 10000 : 30000;
	}
}
