#include "parse_input.h"

#include <stdio.h>
#include <stdlib.h>

#define INPUT_LIMIT (1024u * 1024u)

int main(int argc, char **argv)
{
    FILE *file;
    char *data;
    size_t size;
    int read_failed;
    int close_failed;

    if (argc != 2) {
        fprintf(stderr, "usage: %s INPUT_FILE\n", argv[0]);
        return 2;
    }

    file = fopen(argv[1], "rb");
    if (file == NULL) {
        perror("open input");
        return 2;
    }

    data = malloc(INPUT_LIMIT + 1);
    if (data == NULL) {
        fclose(file);
        fputs("cannot allocate input buffer\n", stderr);
        return 2;
    }

    size = fread(data, 1, INPUT_LIMIT + 1, file);
    read_failed = ferror(file);
    close_failed = fclose(file) != 0;
    if (read_failed || close_failed || size > INPUT_LIMIT) {
        fputs("input read failed or exceeded 1 MiB\n", stderr);
        free(data);
        return 2;
    }

    data[size] = '\0';
    parse_input(data, size);
    free(data);
    return 0;
}
