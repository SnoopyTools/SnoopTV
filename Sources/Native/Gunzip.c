#include "SnoopNative.h"
#include <stdio.h>
#include <zlib.h>

int snoop_gunzip(const char *in_path, const char *out_path) {
    gzFile in = gzopen(in_path, "rb");   // reads plain files as they are
    if (!in) return -1;
    FILE *out = fopen(out_path, "wb");
    if (!out) { gzclose(in); return -2; }
    static const int size = 1 << 16;
    char buf[1 << 16];
    int n, bad = 0;
    while ((n = gzread(in, buf, size)) > 0)
        if (fwrite(buf, 1, (size_t)n, out) != (size_t)n) { bad = -3; break; }
    if (n < 0) bad = -4;
    if (fclose(out) != 0) bad = -3;
    gzclose(in);
    return bad;
}
