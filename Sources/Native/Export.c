// Recording -> MP4, copying the video and sound as they are. Pieces are read straight from the
// recording's folder one at a time, so no extra copy of the whole recording is needed.

#include "SnoopNative.h"

#include <libavcodec/avcodec.h>
#include <libavformat/avformat.h>
#include <libavutil/avutil.h>
#include <libavutil/mathematics.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define MAX_TRACKS 4
#define MAX_STREAMS 8
#define JUMP (10 * AV_TIME_BASE)

void snoop_free(char *p) { free(p); }

static char *make_error(const char *what, int code) {
    char reason[128] = {0}, buf[384];
    if (code < 0) av_strerror(code, reason, sizeof reason);
    snprintf(buf, sizeof buf, "%s%s%s", what, code < 0 ? ": " : "", reason);
    return strdup(buf);
}

// MARK: job file

typedef struct { char **files; int count, cap; } Track;
typedef struct { Track tracks[MAX_TRACKS]; int count; } Part;
typedef struct { Part *parts; int count, cap; } Job;

static void free_job(Job *j) {
    for (int p = 0; p < j->count; p++)
        for (int t = 0; t < j->parts[p].count; t++) {
            for (int f = 0; f < j->parts[p].tracks[t].count; f++) free(j->parts[p].tracks[t].files[f]);
            free(j->parts[p].tracks[t].files);
        }
    free(j->parts);
}

static int load_job(const char *path, Job *j) {
    FILE *f = fopen(path, "r");
    char line[4096];
    if (!f) return -1;
    while (fgets(line, sizeof line, f)) {
        line[strcspn(line, "\r\n")] = 0;
        if (!strcmp(line, "P")) {
            if (j->count == j->cap) {
                int cap = j->cap ? j->cap * 2 : 16;
                Part *n = realloc(j->parts, (size_t)cap * sizeof *n);
                if (!n) { fclose(f); return -1; }
                j->parts = n; j->cap = cap;
            }
            memset(&j->parts[j->count++], 0, sizeof(Part));
        } else if (!strcmp(line, "T")) {
            if (!j->count || j->parts[j->count - 1].count == MAX_TRACKS) { fclose(f); return -1; }
            j->parts[j->count - 1].count++;
        } else if (line[0] == '/') {
            if (!j->count || !j->parts[j->count - 1].count) { fclose(f); return -1; }
            Part *p = &j->parts[j->count - 1];
            Track *t = &p->tracks[p->count - 1];
            if (t->count == t->cap) {
                int cap = t->cap ? t->cap * 2 : 64;
                char **n = realloc(t->files, (size_t)cap * sizeof *n);
                if (!n) { fclose(f); return -1; }
                t->files = n; t->cap = cap;
            }
            t->files[t->count++] = strdup(line);
        }
    }
    fclose(f);
    return j->count ? 0 : -1;
}

// MARK: reading pieces as one continuous file

typedef struct { const Track *t; int next; FILE *f; } Joined;

static int joined_read(void *opaque, uint8_t *buf, int size) {
    Joined *j = opaque;
    for (;;) {
        if (!j->f) {
            if (j->next >= j->t->count) return AVERROR_EOF;
            j->f = fopen(j->t->files[j->next++], "rb");
            if (!j->f) continue;   // skip a missing piece
        }
        size_t n = fread(buf, 1, (size_t)size, j->f);
        if (n > 0) return (int)n;
        fclose(j->f);
        j->f = NULL;
    }
}

typedef struct {
    AVFormatContext *ic;
    AVIOContext *io;
    Joined joined;
    int map[MAX_STREAMS];           // input stream -> output stream, or -1
    int64_t last[MAX_STREAMS];      // last time seen, microseconds on the input's clock
    int64_t shift;                  // corrects jumps in the clock
    AVPacket *pkt;
    int has_pkt;
} Input;

static void close_input(Input *in) {
    av_packet_free(&in->pkt);
    if (in->ic) avformat_close_input(&in->ic);
    if (in->io) { av_freep(&in->io->buffer); avio_context_free(&in->io); }
    if (in->joined.f) fclose(in->joined.f);
    memset(in, 0, sizeof *in);
}

static int open_input(Input *in, const Track *t) {
    memset(in, 0, sizeof *in);
    for (int i = 0; i < MAX_STREAMS; i++) { in->map[i] = -1; in->last[i] = AV_NOPTS_VALUE; }
    in->joined.t = t;
    uint8_t *buf = av_malloc(1 << 16);
    in->pkt = av_packet_alloc();
    if (!buf || !in->pkt) { av_free(buf); return AVERROR(ENOMEM); }
    in->io = avio_alloc_context(buf, 1 << 16, 0, &in->joined, joined_read, NULL, NULL);
    if (!in->io) { av_free(buf); return AVERROR(ENOMEM); }
    in->io->seekable = 0;
    in->ic = avformat_alloc_context();
    if (!in->ic) return AVERROR(ENOMEM);
    in->ic->pb = in->io;
    in->ic->flags |= AVFMT_FLAG_CUSTOM_IO;
    int r = avformat_open_input(&in->ic, NULL, NULL, NULL);
    if (r < 0) return r;
    return avformat_find_stream_info(in->ic, NULL);
}

static void read_next(Input *in) {
    in->has_pkt = 0;
    for (;;) {
        int r = av_read_frame(in->ic, in->pkt);
        if (r == AVERROR(EAGAIN)) continue;
        if (r < 0) return;
        AVPacket *p = in->pkt;
        int s = p->stream_index;
        if (s >= MAX_STREAMS || in->map[s] < 0 || (p->dts == AV_NOPTS_VALUE && p->pts == AV_NOPTS_VALUE)) { av_packet_unref(p); continue; }
        if (p->dts == AV_NOPTS_VALUE) p->dts = p->pts;
        if (p->pts == AV_NOPTS_VALUE) p->pts = p->dts;
        in->has_pkt = 1;
        return;
    }
}

// MARK: writing

typedef struct {
    AVFormatContext *oc;
    int64_t last_dts[MAX_STREAMS];
    int64_t origin;                 // where this file starts on the overall timeline
} Output;

static int close_output(Output *o) {
    int r = 0;
    if (!o->oc) return 0;
    r = av_write_trailer(o->oc);
    int c = avio_closep(&o->oc->pb);
    avformat_free_context(o->oc);
    o->oc = NULL;
    return r < 0 ? r : c;
}

// Some channels leave stray zeros after the header; they mean nothing.
static size_t header_size(const AVCodecParameters *c) {
    int n = c->extradata_size;
    while (n > 0 && c->extradata[n - 1] == 0) n--;
    return (size_t)n;
}

static int same_format(const AVCodecParameters *a, const AVCodecParameters *b) {
    if (a->codec_id != b->codec_id || a->width != b->width || a->height != b->height ||
        a->sample_rate != b->sample_rate || a->ch_layout.nb_channels != b->ch_layout.nb_channels) return 0;
    if (a->codec_type != AVMEDIA_TYPE_VIDEO) return 1;
    size_t n = header_size(a);
    return n == header_size(b) && (n == 0 || !memcmp(a->extradata, b->extradata, n));
}

char *snoop_export(const char *job_path, const char *out_base, int *files,
                   snoop_progress_cb cb, void *ctx, volatile int *cancel) {
    Job job = {0};
    Output out = {0};
    AVCodecParameters *format[MAX_STREAMS] = {0};   // as read from the input, to spot changes
    int format_count = 0;
    char *err = NULL;
    int r = 0, opened = 0;
    int64_t timeline = 0;           // end of everything written so far, microseconds
    double reported = -1;

    *files = 0;
    av_log_set_level(AV_LOG_ERROR);
    if (load_job(job_path, &job) < 0) return strdup("The recording is empty");

    for (int p = 0; p < job.count && !err; p++) {
        Input in[MAX_TRACKS];
        memset(in, 0, sizeof in);
        const AVCodecParameters *want[MAX_STREAMS] = {0};
        int in_count = 0, want_count = 0;
        int video_in = -1, video_s = -1;

        for (int t = 0; t < job.parts[p].count; t++) {
            if ((r = open_input(&in[in_count], &job.parts[p].tracks[t])) < 0) { close_input(&in[in_count]); continue; }
            in_count++;
        }
        for (int i = 0; i < in_count; i++)
            for (unsigned s = 0; s < in[i].ic->nb_streams && s < MAX_STREAMS; s++) {
                const AVCodecParameters *c = in[i].ic->streams[s]->codecpar;
                if (c->codec_type != AVMEDIA_TYPE_VIDEO || c->width <= 0 || (in[i].ic->streams[s]->disposition & AV_DISPOSITION_ATTACHED_PIC)) continue;
                if (video_in < 0 || c->width > in[video_in].ic->streams[video_s]->codecpar->width) { video_in = i; video_s = (int)s; }
            }
        for (int pass = 0; pass < 2; pass++)   // video first, then every sound track
            for (int i = 0; i < in_count; i++)
                for (unsigned s = 0; s < in[i].ic->nb_streams && s < MAX_STREAMS; s++) {
                    const AVCodecParameters *c = in[i].ic->streams[s]->codecpar;
                    int take = pass == 0 ? (i == video_in && (int)s == video_s) : (c->codec_type == AVMEDIA_TYPE_AUDIO && c->sample_rate > 0);
                    if (!take || want_count == MAX_STREAMS) continue;
                    in[i].map[s] = want_count;
                    want[want_count++] = c;
                }
        if (!want_count) { for (int i = 0; i < in_count; i++) close_input(&in[i]); continue; }

        int fits = out.oc && want_count == format_count;
        for (int i = 0; fits && i < want_count; i++) fits = same_format(want[i], format[i]);

        if (!fits) {
            char path[4096];
            AVDictionary *opts = NULL;
            if ((r = close_output(&out)) < 0) { err = make_error("Can't finish the MP4", r); goto part_done; }
            opened++;
            if (opened == 1) snprintf(path, sizeof path, "%s.mp4", out_base);
            else snprintf(path, sizeof path, "%s %d.mp4", out_base, opened);
            r = avformat_alloc_output_context2(&out.oc, NULL, "mp4", path);
            if (r < 0 || !out.oc) { err = make_error("Can't create the MP4", r); goto part_done; }
            for (int i = 0; i < MAX_STREAMS; i++) avcodec_parameters_free(&format[i]);
            format_count = want_count;
            for (int i = 0; i < want_count; i++) {
                AVStream *st = avformat_new_stream(out.oc, NULL);
                format[i] = avcodec_parameters_alloc();
                if (!st || !format[i] || avcodec_parameters_copy(st->codecpar, want[i]) < 0 || avcodec_parameters_copy(format[i], want[i]) < 0) {
                    err = strdup("Out of memory"); goto part_done;
                }
                st->codecpar->codec_tag = want[i]->codec_id == AV_CODEC_ID_HEVC ? MKTAG('h', 'v', 'c', '1') : 0;
                st->time_base = want[i]->codec_type == AVMEDIA_TYPE_VIDEO ? (AVRational){1, 90000} : (AVRational){1, want[i]->sample_rate};
                out.last_dts[i] = AV_NOPTS_VALUE;
            }
            out.origin = timeline;
            if ((r = avio_open(&out.oc->pb, path, AVIO_FLAG_WRITE)) < 0) {
                err = make_error("Can't write the MP4", r);
                avformat_free_context(out.oc); out.oc = NULL; goto part_done;
            }
            av_dict_set(&opts, "movflags", "+faststart", 0);
            r = avformat_write_header(out.oc, &opts);
            av_dict_free(&opts);
            if (r < 0) {
                err = make_error("This channel's format can't be saved as MP4", r);
                avio_closep(&out.oc->pb); avformat_free_context(out.oc); out.oc = NULL; goto part_done;
            }
            *files = opened;
        }

        // Everything in this stretch is moved so that its earliest packet lands at the end of the last one
        int64_t first = INT64_MAX, end = timeline;
        for (int i = 0; i < in_count; i++) {
            read_next(&in[i]);
            if (in[i].ic->start_time != AV_NOPTS_VALUE && in[i].ic->start_time < first) first = in[i].ic->start_time;
        }
        if (first == INT64_MAX) first = 0;

        for (;;) {
            if (cancel && *cancel) { err = strdup("Cancelled"); break; }
            int pick = -1;
            int64_t pick_t = INT64_MAX;
            for (int i = 0; i < in_count; i++) {
                if (!in[i].has_pkt) continue;
                AVPacket *k = in[i].pkt;
                int64_t t = av_rescale_q(k->dts, in[i].ic->streams[k->stream_index]->time_base, AV_TIME_BASE_Q);
                int64_t prev = in[i].last[k->stream_index];
                if (prev != AV_NOPTS_VALUE) {   // clock jumped without the stream saying so
                    int64_t moved = t + in[i].shift - prev;
                    if (moved > JUMP || moved < -JUMP) in[i].shift -= moved - AV_TIME_BASE / 25;
                }
                t += in[i].shift;
                if (t < pick_t) { pick_t = t; pick = i; }
            }
            if (pick < 0) break;

            Input *cur = &in[pick];
            AVPacket *k = cur->pkt;
            int s = k->stream_index, os = cur->map[s];
            AVRational tb = cur->ic->streams[s]->time_base;
            AVStream *ost = out.oc->streams[os];
            cur->last[s] = pick_t;

            int64_t move = cur->shift - first + timeline - out.origin;
            int64_t length = av_rescale_q(k->duration, tb, AV_TIME_BASE_Q);
            int64_t stop = pick_t - first + timeline + (length > 0 ? length : 0);
            if (stop > end) end = stop;
            av_packet_rescale_ts(k, tb, ost->time_base);
            k->dts += av_rescale_q(move, AV_TIME_BASE_Q, ost->time_base);
            k->pts += av_rescale_q(move, AV_TIME_BASE_Q, ost->time_base);
            if (out.last_dts[os] != AV_NOPTS_VALUE && k->dts <= out.last_dts[os]) k->dts = out.last_dts[os] + 1;
            if (k->pts < k->dts) k->pts = k->dts;
            out.last_dts[os] = k->dts;
            k->stream_index = os;
            k->pos = -1;
            r = av_interleaved_write_frame(out.oc, k);
            if (r < 0) { err = make_error("Error writing the MP4", r); break; }
            double done = (double)end / AV_TIME_BASE;
            if (cb && done - reported >= 1) { reported = done; cb(ctx, done); }
            read_next(cur);
        }
        timeline = end;

part_done:
        for (int i = 0; i < in_count; i++) close_input(&in[i]);
    }

    r = close_output(&out);
    if (!err && r < 0) err = make_error("Can't finish the MP4", r);
    if (!err && !opened) err = strdup("No video or sound could be read from this recording");
    for (int i = 0; i < MAX_STREAMS; i++) avcodec_parameters_free(&format[i]);
    free_job(&job);
    return err;
}
