/*
 * m2091-keycheck: tiny static helper for the Meizu 17 Pro mainline initramfs.
 *
 * Polls every /dev/input/event* node for the current key bitmap (EVIOCGKEY)
 * and exits 0 as soon as KEY_VOLUMEUP is held down. Exits 1 if the timeout
 * expires without seeing it. Used before the default kexec-to-Flyme route so
 * holding Volume Up from power-on reliably selects the Debian rootfs.
 */
#define _GNU_SOURCE
#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <linux/input.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/ioctl.h>
#include <time.h>
#include <unistd.h>

static int volume_up_pressed(void)
{
    DIR *dir = opendir("/dev/input");
    struct dirent *de;
    int saw_event = 0;

    if (!dir)
        return -1;
    while ((de = readdir(dir)) != NULL) {
        char path[300];
        unsigned long keys[(KEY_MAX + 1 + sizeof(unsigned long) * 8 - 1) /
                           (sizeof(unsigned long) * 8)];
        int fd;

        if (strncmp(de->d_name, "event", 5) != 0)
            continue;
        snprintf(path, sizeof(path), "/dev/input/%s", de->d_name);
        fd = open(path, O_RDONLY | O_NONBLOCK | O_CLOEXEC);
        if (fd < 0)
            continue;
        memset(keys, 0, sizeof(keys));
        if (ioctl(fd, EVIOCGKEY(sizeof(keys)), keys) >= 0) {
            saw_event = 1;
            if (keys[KEY_VOLUMEUP / (sizeof(unsigned long) * 8)] &
                (1UL << (KEY_VOLUMEUP % (sizeof(unsigned long) * 8)))) {
                close(fd);
                closedir(dir);
                return 1;
            }
        }
        close(fd);
    }
    closedir(dir);
    return saw_event ? 0 : -1;
}

static long long now_ms(void)
{
    struct timespec ts;
    clock_gettime(CLOCK_MONOTONIC, &ts);
    return (long long)ts.tv_sec * 1000 + ts.tv_nsec / 1000000;
}

int main(int argc, char **argv)
{
    int timeout_ms = 1500;
    long long start;

    if (argc > 1)
        timeout_ms = atoi(argv[1]);
    if (timeout_ms < 0)
        timeout_ms = 0;
    start = now_ms();
    for (;;) {
        int r = volume_up_pressed();
        if (r == 1)
            return 0;
        if (now_ms() - start >= timeout_ms)
            return 1;
        usleep(50000);
    }
}