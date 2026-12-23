#pragma once

// Unpacks a .gz file. Copies it unchanged if it isn't gzipped. Returns 0 on success.
int snoop_gunzip(const char *in_path, const char *out_path);

typedef void (*snoop_progress_cb)(void *ctx, double seconds_done);

// Turns a recording into MP4 without re-encoding. `job_path` is a text file:
//   P          a stretch of video with continuous timing starts here
//   T          a track (its files follow, in order)
//   /path      a piece
// Breaks in timing between stretches are closed up. If the picture or sound format changes
// part-way (adverts often do this) a new file is started: out.mp4, out 2.mp4, ...
// Returns NULL on success or an error message to free with snoop_free. *files = how many were made.
char *snoop_export(const char *job_path, const char *out_base, int *files,
                   snoop_progress_cb cb, void *ctx, volatile int *cancel);

void snoop_free(char *p);
