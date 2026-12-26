/* Spike A: run the engine's C ABI on iOS (simulator). Imports one JPEG, applies the first built-in preset, renders
   via lt_render, writes the pixels as JPEG with ImageIO, then reports timings and peak memory.
   usage: harness <in.jpg> <out.jpg> <configDir> */
#include "../include/lighttable_engine.h"
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#include <mach/mach.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <time.h>

static double now_ms(void) {
    struct timespec t;
    clock_gettime(CLOCK_MONOTONIC, &t);
    return t.tv_sec * 1e3 + t.tv_nsec / 1e6;
}

static void report_memory(const char *when) {
    task_vm_info_data_t info;
    mach_msg_type_number_t count = TASK_VM_INFO_COUNT;
    task_info(mach_task_self(), TASK_VM_INFO, (task_info_t)&info, &count);
    struct rusage usage;
    getrusage(RUSAGE_SELF, &usage);
    printf("mem %s: footprint %.1f MB, footprint peak %.1f MB, maxrss %.1f MB\n", when, info.phys_footprint / 1e6,
           info.ledger_phys_footprint_peak / 1e6, usage.ru_maxrss / 1e6);
}

/* Runs a command and returns its reply (caller frees); exits on {"ok":false}. */
static char *run(LtSession *s, const char *command, const char *params) {
    char *reply = lt_execute(s, command, params);
    if (!reply || !strstr(reply, "\"ok\":true")) {
        fprintf(stderr, "%s failed: %s\n", command, reply ? reply : "(null)");
        exit(1);
    }
    return reply;
}

/* The first number after key in json; enough for the replies this harness reads. */
static unsigned long long number_after(const char *json, const char *key) {
    const char *at = strstr(json, key);
    if (!at) return 0;
    at += strlen(key);
    while (*at && (*at < '0' || *at > '9')) at++;
    return strtoull(at, NULL, 10);
}

static int write_jpeg(const LtImage *image, const char *path) {
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGDataProviderRef data = CGDataProviderCreateWithData(NULL, image->pixels, image->pixels_len, NULL);
    CGImageRef cg = CGImageCreate(image->width, image->height, 8, 32, image->stride, space,
                                  kCGBitmapByteOrderDefault | kCGImageAlphaPremultipliedLast, data, NULL, false,
                                  kCGRenderingIntentDefault);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, strlen(path), false);
    CGImageDestinationRef dest = CGImageDestinationCreateWithURL(url, CFSTR("public.jpeg"), 1, NULL);
    CGImageDestinationAddImage(dest, cg, NULL);
    bool ok = CGImageDestinationFinalize(dest);
    CFRelease(dest);
    CFRelease(url);
    CGImageRelease(cg);
    CGDataProviderRelease(data);
    CGColorSpaceRelease(space);
    return ok ? 0 : 1;
}

int main(int argc, char **argv) {
    if (argc != 4 && argc != 5) {
        fprintf(stderr, "usage: harness <in.jpg> <out.jpg> <configDir> [maxEdge]\n");
        return 2;
    }
    uint32_t edge = argc == 5 ? (uint32_t)atoi(argv[4]) : 0;
    report_memory("start");
    double t0 = now_ms();
    lt_gpu_warm_up();
    char config[1024];
    snprintf(config, sizeof config, "{\"memoryBudgetMb\":512,\"configDir\":\"%s\",\"lensDatabase\":false}", argv[3]);
    LtSession *s = lt_session_new(config);
    if (!s) {
        fprintf(stderr, "lt_session_new failed\n");
        return 1;
    }
    double t1 = now_ms();

    char params[2048];
    snprintf(params, sizeof params, "{\"paths\":[\"%s\"],\"mode\":\"add\"}", argv[1]);
    char *imported = run(s, "library.import", params);
    unsigned long long photo = number_after(imported, "\"imported\"");
    lt_string_free(imported);
    if (!photo) {
        fprintf(stderr, "no photo imported\n");
        return 1;
    }

    char *presets = run(s, "presets.list", "{}");
    const char *id_at = strstr(presets, "\"id\":\"");
    if (!id_at) {
        fprintf(stderr, "no presets: %s\n", presets);
        return 1;
    }
    id_at += 6;
    char preset[256] = {0};
    strncpy(preset, id_at, strcspn(id_at, "\"") < 255 ? strcspn(id_at, "\"") : 255);
    lt_string_free(presets);

    snprintf(params, sizeof params, "{\"id\":\"%s\",\"amount\":100,\"ids\":[%llu]}", preset, photo);
    lt_string_free(run(s, "preset.apply", params));
    double t2 = now_ms();

    LtImage *image = lt_render(s, photo, edge, edge, 0, 1);
    double t3 = now_ms();
    if (!image || image->error) {
        fprintf(stderr, "lt_render failed: %s\n", image && image->error ? image->error : "(null)");
        return 1;
    }
    printf("photo %llu, preset %s, rendered %ux%u, gpu_fallback %d\n", photo, preset, image->width, image->height,
           image->gpu_fallback);
    int failed = write_jpeg(image, argv[2]);
    lt_image_free(image);

    LtImage *again = lt_render(s, photo, edge, edge, 0, 2);
    double t4 = now_ms();
    lt_image_free(again);

    printf("ms: session %.0f, import+preset %.0f, first render %.0f, second render %.0f\n", t1 - t0, t2 - t1, t3 - t2,
           t4 - t3);
    report_memory("end");
    lt_session_free(s);
    printf(failed ? "jpeg write FAILED\n" : "wrote %s\n", argv[2]);
    return failed;
}
