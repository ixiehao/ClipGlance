#import <Foundation/Foundation.h>
#import <CoreMedia/CoreMedia.h>
#import <CoreVideo/CoreVideo.h>

typedef struct MediaSource MediaSource;
typedef struct {
    uint64_t frames;
    uint64_t hardwareFrames;
    uint64_t softwareFrames;
    uint64_t audioSamples;
    uint64_t rejectedPTS;
    uint64_t discontinuities;
    int width,height;
    int audioRate,channels;
    int streamIndex;
    char codec[64];
    double origin;
} MediaSourceStats;
// track is zero-based among audio streams; video ignores track.
MediaSource *MediaSourceOpen(const char *path, BOOL video, int track,
                             BOOL requireHardware, double startSeconds);
MediaSource *MediaSourceOpenAtAbsolute(const char *path, BOOL video, int track, BOOL requireHardware, double sourceSeconds);
MediaSource *MediaSourceOpenAtAbsoluteCancelable(const char *path, BOOL video, int track, BOOL requireHardware, double sourceSeconds, int (*interrupt)(void *), void *opaque);
// Trusted runtime variant: worker is derived from the verified snapshot root.
MediaSource *MediaSourceOpenAtAbsoluteCancelableRuntime(const char *runtimeRoot, const char *path, BOOL video, int track, BOOL requireHardware, double sourceSeconds, int (*interrupt)(void *), void *opaque);
void MediaSourceClose(MediaSource *source);
// Returns 1 with an owned sample buffer, 0 at EOF, -1 on error.
int MediaSourceNext(MediaSource *source, CMSampleBufferRef *sample);
MediaSourceStats MediaSourceGetStats(MediaSource *source);
const char *MediaSourceError(MediaSource *source);

// Read-only process identity for telemetry and external test termination.
int MediaSourceProcessID(MediaSource *source);
