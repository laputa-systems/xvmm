#include <errno.h>
#include <stdio.h>
#include <unistd.h>

static int read_page(void *page, size_t size) {
    size_t offset = 0;
    while (offset < size) {
        ssize_t n = read(STDIN_FILENO, (char *)page + offset, size - offset);
        if (n < 0 && errno == EINTR) continue;
        if (n < 0) {
            perror("guest page");
            return -1;
        }
        if (n == 0) {
            fprintf(stderr, "short guest page: %zu of %zu bytes\n", offset, size);
            return -1;
        }
        offset += (size_t)n;
    }
    return 0;
}
