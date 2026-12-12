// SPDX-License-Identifier: MIT
// Read only the GS201 composer's two 32 KiB CGC DMA buffers.
// The DRM GETPROPERTIES path for cgc_lut_fd is not needed.
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/dma-buf.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <sys/mman.h>
#include <sys/stat.h>
#include <sys/syscall.h>
#include <unistd.h>

#define COUNT (17 * 17 * 17 * 3)
#define SIZE 32768
static uint16_t tables[2][COUNT];

static void check(int ok, const char *what)
{
	if (!ok) {
		perror(what);
		exit(1);
	}
}

int main(int argc, char **argv)
{
	char path[128], cmd[128] = {0};
	int n = 0;

	if (argc != 2 || atoi(argv[1]) <= 1)
		return 2;
	int pid = atoi(argv[1]);
	int hwc = syscall(SYS_pidfd_open, pid, 0);
	check(hwc >= 0, "composer");
	snprintf(path, sizeof(path), "/proc/%d/cmdline", pid);
	int id = open(path, O_RDONLY);
	check(id >= 0 && read(id, cmd, sizeof(cmd)-1) > 0, "cmdline");
	close(id);
	const char *base = strrchr(cmd, '/');
	if (strcmp(base ? base+1 : cmd, "android.hardware.composer.hwc3-service.pixel"))
		return 2;
	snprintf(path, sizeof(path), "/proc/%d/fd", pid);
	DIR *dir = opendir(path);
	check(dir != NULL, "composer buffers");
	struct dirent *entry;
	while ((entry = readdir(dir))) {
		char name[96] = {0};
		struct stat st;
		struct dma_buf_sync sync = { .flags = DMA_BUF_SYNC_READ | DMA_BUF_SYNC_START };
		if (readlinkat(dirfd(dir), entry->d_name, name, sizeof(name)-1) < 0 ||
		    strcmp(name, "/dmabuf:system-uncached"))
			continue;
		int fd = syscall(SYS_pidfd_getfd, hwc, atoi(entry->d_name), 0);
		check(fd >= 0, "CGC fd");
		check(!fstat(fd, &st), "CGC stat");
		if (st.st_size == SIZE) {
			check(n < 2, "ambiguous CGC buffers");
			const uint16_t *map = mmap(NULL, SIZE, PROT_READ, MAP_SHARED, fd, 0);
			check(map != MAP_FAILED, "CGC map");
			check(!ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync), "CGC start");
			memcpy(tables[n], map, sizeof(tables[n]));
			sync.flags = DMA_BUF_SYNC_READ | DMA_BUF_SYNC_END;
			check(!ioctl(fd, DMA_BUF_IOCTL_SYNC, &sync), "CGC end");
			munmap((void *)map, SIZE);
			for (int i = 0; i < COUNT; i++)
				if (tables[n][i] > 8191)
					return 3;
			n++;
		}
		close(fd);
	}
	closedir(dir);
	close(hwc);
	if (n != 2) {
		fprintf(stderr, "expected two CGC buffers, found %d\n", n);
		return 3;
	}
	return fwrite(tables, sizeof(tables), 1, stdout) != 1;
}
