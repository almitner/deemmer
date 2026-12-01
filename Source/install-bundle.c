// Publish a complete verified bundle in one same-volume rename. With SWAP the
// old version ends up in the temporary staging directory for normal cleanup.
#include <errno.h>
#include <stdio.h>

int main(int argc, char **argv) {
    if (argc != 3) return 2;
    if (renamex_np(argv[1], argv[2], RENAME_EXCL) == 0) return 0;
    if (errno == EEXIST && renamex_np(argv[1], argv[2], RENAME_SWAP) == 0) return 0;
    perror("install bundle");
    return 1;
}
