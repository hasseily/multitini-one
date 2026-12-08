/* SPDX-License-Identifier: GPL-3.0-only */
/* Link with the companion Appletini production multiboot.c and crc32.c. */
#include "multiboot.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static int file_read(void *ctx, uint32_t offset, void *dest, uint32_t size)
{
    FILE *f = ctx;
    return fseek(f, (long)offset, SEEK_SET) || fread(dest, 1, size, f) != size;
}

int main(int argc, char **argv)
{
    assert(argc == 3);
    FILE *f = fopen(argv[2], "rb");
    assert(f && !fseek(f, 0, SEEK_END));
    long length = ftell(f);
    assert(length > 0 && (unsigned long)length <= MB_MULTITINI_CAPACITY);
    mb_reader_t reader = {f, file_read, (uint32_t)length};
    mb_image_t image;
    assert(mb_image_validate(&reader, MB_PRODUCT_MULTITINI, 0, &image) == MB_OK);
    assert(image.version == 2 && image.product == MB_PRODUCT_MULTITINI);
    int status = mb_require_b1_capability(&reader, 0);
    printf("%s: v2 Multitini; mb_require_b1_capability = %d\n", argv[2], status);
    assert(!fclose(f));
    if (!strcmp(argv[1], "legacy")) return status != MB_E_MARKER;
    assert(!strcmp(argv[1], "compatible"));
    return status != MB_OK;
}
