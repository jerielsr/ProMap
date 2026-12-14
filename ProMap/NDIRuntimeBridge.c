#include "NDIRuntimeBridge.h"

#include <dlfcn.h>
#include <limits.h>
#include <stddef.h>
#include <stdlib.h>
#include <string.h>

#if __has_include(<Processing.NDI.Lib.h>) && __has_include(<Processing.NDI.DynamicLoad.h>)
#include <Processing.NDI.Lib.h>
#include <Processing.NDI.DynamicLoad.h>
#define PROMAP_HAS_NDI_SDK_HEADERS 1
#else
#define PROMAP_HAS_NDI_SDK_HEADERS 0
#endif

// The NDI SDK may read source strings after recv_create_v3 returns. Keep
// copies with the opaque handles instead of relying on caller-owned buffers.
typedef struct {
    void *instance;
    char *sourceName;
    char *sourceURL;
} ProMapNDIReceiverHandle;

typedef struct {
    void *instance;
    char *extraIPs;
} ProMapNDIFinderHandle;

#if PROMAP_HAS_NDI_SDK_HEADERS

typedef struct {
    int32_t frameType;
    NDIlib_video_frame_v2_t video;
} ProMapNDIFrameStorage;

static void *gNDILibrary = NULL;
static const NDIlib_v5 *gNDI = NULL;
static int32_t gInitializationStatus = 0;
static ProMapNDISource *gCopiedSources = NULL;
static uint32_t gCopiedSourceCount = 0;
typedef int (*ProMapNDIReceiverConnectionCountFunction)(NDIlib_recv_instance_t receiver);
static ProMapNDIReceiverConnectionCountFunction gReceiverConnectionCount = NULL;

static bool ProMapNDILoadLibrary(void) {
    if (gNDI) return true;
    if (gInitializationStatus != 0) return false;

    static const char *paths[] = {
        "/usr/local/lib/libndi.dylib",
        "/usr/local/lib/libndi.7.dylib",
        "/usr/local/lib/libndi.6.dylib",
        "/usr/local/lib/libndi.5.dylib",
        "/opt/homebrew/lib/libndi.dylib",
        "/opt/homebrew/lib/libndi.7.dylib",
        "/opt/homebrew/lib/libndi.6.dylib",
        "/opt/homebrew/lib/libndi.5.dylib",
        "/Library/NDI SDK for Apple/lib/macOS/libndi.dylib"
    };
    for (size_t index = 0; index < sizeof(paths) / sizeof(paths[0]); ++index) {
        gNDILibrary = dlopen(paths[index], RTLD_NOW | RTLD_LOCAL);
        if (gNDILibrary) break;
    }

    if (!gNDILibrary) {
        gInitializationStatus = -1;
        return false;
    }
    gReceiverConnectionCount = (ProMapNDIReceiverConnectionCountFunction)dlsym(gNDILibrary, "NDIlib_recv_get_no_connections");

    typedef const NDIlib_v5 *(*NDILoadFunction)(void);
    NDILoadFunction loadFunction = (NDILoadFunction)dlsym(gNDILibrary, "NDIlib_v5_load");
    if (!loadFunction) {
        gInitializationStatus = -2;
        return false;
    }

    gNDI = loadFunction();
    if (!gNDI || !gNDI->NDIlib_initialize || !gNDI->NDIlib_initialize()) {
        gInitializationStatus = -3;
        return false;
    }
    gInitializationStatus = 1;
    return true;
}

int32_t ProMapNDIInitialize(void) {
    if (ProMapNDILoadLibrary()) return 1;
    if (gInitializationStatus == 0) gInitializationStatus = -4;
    return gInitializationStatus;
}

const char *ProMapNDIStatusMessage(int32_t status) {
    switch (status) {
        case 1: return "NDI runtime ready";
        case -1: return "NDI runtime not found. Install the NDI SDK runtime and restart ProMap.";
        case -2: return "The NDI runtime is missing its supported v5 compatibility loader. Update the NDI SDK.";
        case -3: return "The NDI runtime could not initialize.";
        case -4: return "NDI could not be initialized.";
        default: return "NDI is unavailable.";
    }
}

void *ProMapNDIFindCreate(void) {
    if (!ProMapNDILoadLibrary() || !gNDI->NDIlib_find_create_v2) return NULL;
    NDIlib_find_instance_t instance = gNDI->NDIlib_find_create_v2(NULL);
    if (!instance) return NULL;
    ProMapNDIFinderHandle *handle = calloc(1, sizeof(*handle));
    if (!handle) {
        if (gNDI->NDIlib_find_destroy) gNDI->NDIlib_find_destroy(instance);
        return NULL;
    }
    handle->instance = instance;
    return handle;
}

void *ProMapNDIFindCreateWithExtraIPs(const char *extraIPs) {
    if (!ProMapNDILoadLibrary() || !gNDI->NDIlib_find_create_v2) return NULL;
    ProMapNDIFinderHandle *handle = calloc(1, sizeof(*handle));
    if (!handle) return NULL;
    handle->extraIPs = strdup(extraIPs ? extraIPs : "");
    if (!handle->extraIPs) {
        free(handle);
        return NULL;
    }
    NDIlib_find_create_t settings = {0};
    settings.p_extra_ips = handle->extraIPs;
    handle->instance = gNDI->NDIlib_find_create_v2(&settings);
    if (!handle->instance) {
        free(handle->extraIPs);
        free(handle);
        return NULL;
    }
    return handle;
}

void ProMapNDIFindDestroy(void *finder) {
    ProMapNDIFinderHandle *handle = finder;
    if (!handle) return;
    if (handle->instance && gNDI && gNDI->NDIlib_find_destroy) {
        gNDI->NDIlib_find_destroy((NDIlib_find_instance_t)handle->instance);
    }
    free(handle->extraIPs);
    free(handle);
}

bool ProMapNDIFindWaitForSources(void *finder, uint32_t timeoutMilliseconds) {
    ProMapNDIFinderHandle *handle = finder;
    return handle && handle->instance && gNDI && gNDI->NDIlib_find_wait_for_sources
        ? gNDI->NDIlib_find_wait_for_sources((NDIlib_find_instance_t)handle->instance, timeoutMilliseconds)
        : false;
}

int32_t ProMapNDIFindCopySources(void *finder) {
    ProMapNDIFreeCopiedSources();
    ProMapNDIFinderHandle *handle = finder;
    if (!handle || !handle->instance || !gNDI || !gNDI->NDIlib_find_get_current_sources) return 0;

    uint32_t sourceCount = 0;
    const NDIlib_source_t *sources = gNDI->NDIlib_find_get_current_sources((NDIlib_find_instance_t)handle->instance, &sourceCount);
    if (!sources || sourceCount == 0) return 0;

    ProMapNDISource *copied = calloc(sourceCount, sizeof(ProMapNDISource));
    if (!copied) return 0;
    for (uint32_t index = 0; index < sourceCount; ++index) {
        const char *sourceName = sources[index].p_ndi_name;
        const char *sourceURL = sources[index].p_url_address;
        copied[index].name = sourceName ? strdup(sourceName) : strdup("");
        copied[index].url = sourceURL ? strdup(sourceURL) : strdup("");
        if (!copied[index].name || !copied[index].url) {
            for (uint32_t freeIndex = 0; freeIndex < sourceCount; ++freeIndex) {
                free(copied[freeIndex].name);
                free(copied[freeIndex].url);
            }
            free(copied);
            return 0;
        }
    }
    gCopiedSources = copied;
    gCopiedSourceCount = sourceCount;
    return (int32_t)sourceCount;
}

const char *ProMapNDIFindSourceNameAt(uint32_t index) {
    return index < gCopiedSourceCount ? gCopiedSources[index].name : NULL;
}

const char *ProMapNDIFindSourceURLAt(uint32_t index) {
    return index < gCopiedSourceCount ? gCopiedSources[index].url : NULL;
}

void ProMapNDIFreeCopiedSources(void) {
    if (!gCopiedSources) return;
    for (uint32_t index = 0; index < gCopiedSourceCount; ++index) {
        free(gCopiedSources[index].name);
        free(gCopiedSources[index].url);
    }
    free(gCopiedSources);
    gCopiedSources = NULL;
    gCopiedSourceCount = 0;
}

void *ProMapNDIReceiverCreate(const char *name, const char *url, int32_t bandwidth) {
    if (!name || !gNDI || !gNDI->NDIlib_recv_create_v3) return NULL;
    ProMapNDIReceiverHandle *handle = calloc(1, sizeof(*handle));
    if (!handle) return NULL;
    handle->sourceName = strdup(name);
    handle->sourceURL = url ? strdup(url) : NULL;
    if (!handle->sourceName || (url && !handle->sourceURL)) {
        free(handle->sourceName);
        free(handle->sourceURL);
        free(handle);
        return NULL;
    }
    NDIlib_recv_create_v3_t settings = {0};
    settings.source_to_connect_to.p_ndi_name = handle->sourceName;
    settings.source_to_connect_to.p_url_address = handle->sourceURL;
    settings.color_format = NDIlib_recv_color_format_BGRX_BGRA;
    settings.bandwidth = bandwidth == 0 ? NDIlib_recv_bandwidth_lowest : NDIlib_recv_bandwidth_highest;
    settings.allow_video_fields = false;
    settings.p_ndi_name = "ProMap NDI Input";
    handle->instance = gNDI->NDIlib_recv_create_v3(&settings);
    if (!handle->instance) {
        free(handle->sourceName);
        free(handle->sourceURL);
        free(handle);
        return NULL;
    }
    return handle;
}

int32_t ProMapNDIReceiverCapture(void *receiver, ProMapNDIVideoFrame *videoOutput, void **frameHandle, uint32_t timeoutMilliseconds) {
    if (frameHandle) *frameHandle = NULL;
    ProMapNDIReceiverHandle *receiverHandle = receiver;
    if (!receiverHandle || !receiverHandle->instance || !videoOutput || !frameHandle || !gNDI || !gNDI->NDIlib_recv_capture_v3) return -1;
    memset(videoOutput, 0, sizeof(*videoOutput));

    ProMapNDIFrameStorage *storage = calloc(1, sizeof(ProMapNDIFrameStorage));
    if (!storage) return -1;
    NDIlib_frame_type_e result = gNDI->NDIlib_recv_capture_v3(
        (NDIlib_recv_instance_t)receiverHandle->instance,
        &storage->video,
        NULL,
        NULL,
        timeoutMilliseconds
    );

    if (result == NDIlib_frame_type_video) {
        storage->frameType = (int32_t)result;
        videoOutput->width = storage->video.xres;
        videoOutput->height = storage->video.yres;
        videoOutput->stride = storage->video.line_stride_in_bytes;
        videoOutput->frameRateNumerator = storage->video.frame_rate_N;
        videoOutput->frameRateDenominator = storage->video.frame_rate_D;
        videoOutput->fourCC = (uint32_t)storage->video.FourCC;
        videoOutput->data = storage->video.p_data;
        videoOutput->hasAlpha = storage->video.FourCC == NDIlib_FourCC_type_BGRA;
    } else {
        free(storage);
        return (int32_t)result;
    }
    *frameHandle = storage;
    return (int32_t)result;
}

void ProMapNDIReceiverFreeFrame(void *receiver, void *frameHandle) {
    ProMapNDIFrameStorage *storage = frameHandle;
    if (!storage) return;
    ProMapNDIReceiverHandle *receiverHandle = receiver;
    if (receiverHandle && receiverHandle->instance && gNDI) {
        if (storage->frameType == NDIlib_frame_type_video && gNDI->NDIlib_recv_free_video_v2) {
            gNDI->NDIlib_recv_free_video_v2((NDIlib_recv_instance_t)receiverHandle->instance, &storage->video);
        }
    }
    free(storage);
}

void ProMapNDIReceiverDestroy(void *receiver) {
    ProMapNDIReceiverHandle *handle = receiver;
    if (!handle) return;
    if (handle->instance && gNDI && gNDI->NDIlib_recv_destroy) {
        gNDI->NDIlib_recv_destroy((NDIlib_recv_instance_t)handle->instance);
    }
    free(handle->sourceName);
    free(handle->sourceURL);
    free(handle);
}

int32_t ProMapNDIReceiverConnectionCount(void *receiver) {
    ProMapNDIReceiverHandle *handle = receiver;
    if (!handle || !handle->instance || !gReceiverConnectionCount) return -1;
    return gReceiverConnectionCount((NDIlib_recv_instance_t)handle->instance);
}

bool ProMapNDISendAvailable(void) {
    return ProMapNDILoadLibrary() && gNDI->NDIlib_send_create
        && gNDI->NDIlib_send_send_video_v2 && gNDI->NDIlib_send_destroy;
}

void *ProMapNDISendCreate(const char *name) {
    if (!name || !ProMapNDISendAvailable()) return NULL;
    NDIlib_send_create_t settings = {0};
    settings.p_ndi_name = name;
    settings.p_groups = NULL;
    settings.clock_video = false;
    settings.clock_audio = false;
    return gNDI->NDIlib_send_create(&settings);
}

bool ProMapNDISendVideoFrame(void *sender, int32_t width, int32_t height, int32_t frameRateNumerator, int32_t frameRateDenominator, const uint8_t *bgraData) {
    if (!sender || !bgraData || width <= 0 || height <= 0 || (width & 1) != 0
        || width > INT_MAX / 4 || frameRateNumerator <= 0 || frameRateDenominator <= 0
        || !ProMapNDISendAvailable()) return false;
    NDIlib_video_frame_v2_t frame = {0};
    frame.xres = width;
    frame.yres = height;
    frame.FourCC = NDIlib_FourCC_type_BGRA;
    frame.frame_rate_N = frameRateNumerator;
    frame.frame_rate_D = frameRateDenominator;
    frame.picture_aspect_ratio = (float)width / (float)height;
    frame.frame_format_type = NDIlib_frame_format_type_progressive;
    frame.timecode = NDIlib_send_timecode_synthesize;
    frame.p_data = (uint8_t *)bgraData;
    frame.line_stride_in_bytes = width * 4;
    frame.p_metadata = NULL;
    gNDI->NDIlib_send_send_video_v2((NDIlib_send_instance_t)sender, &frame);
    return true;
}

void ProMapNDISendDestroy(void *sender) {
    if (sender && gNDI && gNDI->NDIlib_send_destroy) {
        gNDI->NDIlib_send_destroy((NDIlib_send_instance_t)sender);
    }
}

#elif defined(__APPLE__)


// The macOS NDI runtime exports the public C entry points as well as the
// optional NDIlib_v5_load function table. Binding the C entry points here
// keeps NDI usable when the runtime is installed but the SDK headers are not.
typedef struct {
    const char *name;
    const char *url;
} ProMapNDIRuntimeSource;

typedef struct {
    /* NDIlib_find_create_t ABI order: show_local_sources, p_groups, p_extra_ips. */
    bool showLocalSources;
    const char *groups;
    const char *extraIPs;
} ProMapNDIRuntimeFindSettings;

typedef struct {
    int32_t width;
    int32_t height;
    int32_t fourCC;
    int32_t frameRateNumerator;
    int32_t frameRateDenominator;
    float pictureAspectRatio;
    int32_t frameFormat;
    int64_t timecode;
    uint8_t *data;
    int32_t stride;
    const char *metadata;
    int64_t timestamp;
} ProMapNDIRuntimeVideoFrame;

typedef struct {
    ProMapNDIRuntimeSource source;
    int32_t colorFormat;
    int32_t bandwidth;
    bool allowVideoFields;
    const char *receiverName;
} ProMapNDIRuntimeReceiverSettings;

typedef struct {
    const char *name;
    const char *groups;
    bool clockVideo;
    bool clockAudio;
} ProMapNDIRuntimeSendSettings;

_Static_assert(sizeof(ProMapNDIRuntimeSource) == 16, "Unexpected NDI source ABI");
_Static_assert(offsetof(ProMapNDIRuntimeSource, name) == 0, "Unexpected NDI source name offset");
_Static_assert(offsetof(ProMapNDIRuntimeSource, url) == 8, "Unexpected NDI source URL offset");
_Static_assert(sizeof(ProMapNDIRuntimeFindSettings) == 24, "Unexpected NDI find settings ABI");
_Static_assert(offsetof(ProMapNDIRuntimeFindSettings, showLocalSources) == 0, "Unexpected NDI find source flag offset");
_Static_assert(offsetof(ProMapNDIRuntimeFindSettings, groups) == 8, "Unexpected NDI find groups offset");
_Static_assert(offsetof(ProMapNDIRuntimeFindSettings, extraIPs) == 16, "Unexpected NDI find extra IPs offset");
_Static_assert(sizeof(ProMapNDIRuntimeReceiverSettings) == 40, "Unexpected NDI receiver settings ABI");
_Static_assert(offsetof(ProMapNDIRuntimeReceiverSettings, colorFormat) == 16, "Unexpected NDI receiver color offset");
_Static_assert(offsetof(ProMapNDIRuntimeReceiverSettings, bandwidth) == 20, "Unexpected NDI receiver bandwidth offset");
_Static_assert(offsetof(ProMapNDIRuntimeReceiverSettings, allowVideoFields) == 24, "Unexpected NDI receiver field flag offset");
_Static_assert(offsetof(ProMapNDIRuntimeReceiverSettings, receiverName) == 32, "Unexpected NDI receiver name offset");
_Static_assert(sizeof(ProMapNDIRuntimeVideoFrame) == 72, "Unexpected NDI video frame ABI");
_Static_assert(offsetof(ProMapNDIRuntimeVideoFrame, frameRateNumerator) == 12, "Unexpected NDI video FPS numerator offset");
_Static_assert(offsetof(ProMapNDIRuntimeVideoFrame, frameRateDenominator) == 16, "Unexpected NDI video FPS denominator offset");
_Static_assert(offsetof(ProMapNDIRuntimeVideoFrame, frameFormat) == 24, "Unexpected NDI video format offset");
_Static_assert(offsetof(ProMapNDIRuntimeVideoFrame, timecode) == 32, "Unexpected NDI video timecode offset");
_Static_assert(offsetof(ProMapNDIRuntimeVideoFrame, data) == 40, "Unexpected NDI video frame data offset");
_Static_assert(offsetof(ProMapNDIRuntimeVideoFrame, stride) == 48, "Unexpected NDI video stride offset");
_Static_assert(offsetof(ProMapNDIRuntimeVideoFrame, metadata) == 56, "Unexpected NDI video metadata offset");
_Static_assert(offsetof(ProMapNDIRuntimeVideoFrame, timestamp) == 64, "Unexpected NDI video timestamp offset");
_Static_assert(sizeof(ProMapNDIRuntimeSendSettings) == 24, "Unexpected NDI sender settings ABI");
_Static_assert(offsetof(ProMapNDIRuntimeSendSettings, groups) == 8, "Unexpected NDI sender groups offset");
_Static_assert(offsetof(ProMapNDIRuntimeSendSettings, clockVideo) == 16, "Unexpected NDI sender video clock offset");
_Static_assert(offsetof(ProMapNDIRuntimeSendSettings, clockAudio) == 17, "Unexpected NDI sender audio clock offset");

typedef bool (*ProMapNDIInitializeFunction)(void);
typedef void *(*ProMapNDIFindCreateFunction)(const void *settings);
typedef void (*ProMapNDIFindDestroyFunction)(void *finder);
typedef bool (*ProMapNDIFindWaitFunction)(void *finder, uint32_t timeoutMilliseconds);
typedef const ProMapNDIRuntimeSource *(*ProMapNDIFindSourcesFunction)(void *finder, uint32_t *sourceCount);
typedef void *(*ProMapNDIReceiverCreateFunction)(const ProMapNDIRuntimeReceiverSettings *settings);
typedef int32_t (*ProMapNDIReceiverCaptureFunction)(void *receiver, ProMapNDIRuntimeVideoFrame *video, void *audio, void *metadata, uint32_t timeoutMilliseconds);
typedef void (*ProMapNDIReceiverFreeVideoFunction)(void *receiver, const ProMapNDIRuntimeVideoFrame *video);
typedef void (*ProMapNDIReceiverDestroyFunction)(void *receiver);
typedef int32_t (*ProMapNDIReceiverConnectionCountFunction)(void *receiver);
typedef void *(*ProMapNDISendCreateFunction)(const ProMapNDIRuntimeSendSettings *settings);
typedef void (*ProMapNDISendVideoFunction)(void *sender, const ProMapNDIRuntimeVideoFrame *video);
typedef void (*ProMapNDISendDestroyFunction)(void *sender);

typedef struct {
    ProMapNDIInitializeFunction initialize;
    ProMapNDIFindCreateFunction findCreate;
    ProMapNDIFindDestroyFunction findDestroy;
    ProMapNDIFindWaitFunction findWait;
    ProMapNDIFindSourcesFunction findSources;
    ProMapNDIReceiverCreateFunction receiverCreate;
    ProMapNDIReceiverCaptureFunction receiverCapture;
    ProMapNDIReceiverFreeVideoFunction receiverFreeVideo;
    ProMapNDIReceiverDestroyFunction receiverDestroy;
    ProMapNDIReceiverConnectionCountFunction receiverConnectionCount;
    ProMapNDISendCreateFunction sendCreate;
    ProMapNDISendVideoFunction sendVideo;
    ProMapNDISendDestroyFunction sendDestroy;
} ProMapNDIRuntimeFunctions;

typedef struct {
    int32_t frameType;
    ProMapNDIRuntimeVideoFrame video;
} ProMapNDIFrameStorage;

static void *gNDILibrary = NULL;
static ProMapNDIRuntimeFunctions gNDI = {0};
static int32_t gInitializationStatus = 0;
static ProMapNDISource *gCopiedSources = NULL;
static uint32_t gCopiedSourceCount = 0;

static bool ProMapNDILoadLibrary(void) {
    if (gNDI.initialize) return true;
    if (gInitializationStatus != 0) return false;

    static const char *paths[] = {
        "/usr/local/lib/libndi.dylib",
        "/usr/local/lib/libndi.7.dylib",
        "/usr/local/lib/libndi.6.dylib",
        "/usr/local/lib/libndi.5.dylib",
        "/opt/homebrew/lib/libndi.dylib",
        "/opt/homebrew/lib/libndi.7.dylib",
        "/opt/homebrew/lib/libndi.6.dylib",
        "/opt/homebrew/lib/libndi.5.dylib",
        "/Library/NDI SDK for Apple/lib/macOS/libndi.dylib"
    };
    for (size_t index = 0; index < sizeof(paths) / sizeof(paths[0]); ++index) {
        gNDILibrary = dlopen(paths[index], RTLD_NOW | RTLD_LOCAL);
        if (gNDILibrary) break;
    }
    if (!gNDILibrary) {
        gInitializationStatus = -1;
        return false;
    }

    gNDI.initialize = (ProMapNDIInitializeFunction)dlsym(gNDILibrary, "NDIlib_initialize");
    gNDI.findCreate = (ProMapNDIFindCreateFunction)dlsym(gNDILibrary, "NDIlib_find_create_v2");
    gNDI.findDestroy = (ProMapNDIFindDestroyFunction)dlsym(gNDILibrary, "NDIlib_find_destroy");
    gNDI.findWait = (ProMapNDIFindWaitFunction)dlsym(gNDILibrary, "NDIlib_find_wait_for_sources");
    gNDI.findSources = (ProMapNDIFindSourcesFunction)dlsym(gNDILibrary, "NDIlib_find_get_current_sources");
    gNDI.receiverCreate = (ProMapNDIReceiverCreateFunction)dlsym(gNDILibrary, "NDIlib_recv_create_v3");
    gNDI.receiverCapture = (ProMapNDIReceiverCaptureFunction)dlsym(gNDILibrary, "NDIlib_recv_capture_v3");
    gNDI.receiverFreeVideo = (ProMapNDIReceiverFreeVideoFunction)dlsym(gNDILibrary, "NDIlib_recv_free_video_v2");
    gNDI.receiverDestroy = (ProMapNDIReceiverDestroyFunction)dlsym(gNDILibrary, "NDIlib_recv_destroy");
    gNDI.receiverConnectionCount = (ProMapNDIReceiverConnectionCountFunction)dlsym(gNDILibrary, "NDIlib_recv_get_no_connections");
    gNDI.sendCreate = (ProMapNDISendCreateFunction)dlsym(gNDILibrary, "NDIlib_send_create");
    gNDI.sendVideo = (ProMapNDISendVideoFunction)dlsym(gNDILibrary, "NDIlib_send_send_video_v2");
    gNDI.sendDestroy = (ProMapNDISendDestroyFunction)dlsym(gNDILibrary, "NDIlib_send_destroy");

    if (!gNDI.initialize || !gNDI.findCreate || !gNDI.findDestroy || !gNDI.findWait
        || !gNDI.findSources || !gNDI.receiverCreate || !gNDI.receiverCapture
        || !gNDI.receiverFreeVideo || !gNDI.receiverDestroy) {
        gInitializationStatus = -2;
        return false;
    }
    if (!gNDI.initialize()) {
        gInitializationStatus = -3;
        return false;
    }
    gInitializationStatus = 1;
    return true;
}

int32_t ProMapNDIInitialize(void) {
    if (ProMapNDILoadLibrary()) return 1;
    if (gInitializationStatus == 0) gInitializationStatus = -4;
    return gInitializationStatus;
}

const char *ProMapNDIStatusMessage(int32_t status) {
    switch (status) {
        case 1: return "NDI runtime ready";
        case -1: return "NDI runtime not found. Install the NDI SDK runtime and restart ProMap.";
        case -2: return "The installed NDI runtime is missing required receive functions. Update the NDI SDK.";
        case -3: return "The NDI runtime could not initialize.";
        case -4: return "NDI could not be initialized.";
        default: return "NDI is unavailable.";
    }
}

void *ProMapNDIFindCreate(void) {
    if (!ProMapNDILoadLibrary()) return NULL;
    ProMapNDIFinderHandle *handle = calloc(1, sizeof(*handle));
    if (!handle) return NULL;
    handle->instance = gNDI.findCreate(NULL);
    if (!handle->instance) {
        free(handle);
        return NULL;
    }
    return handle;
}

void *ProMapNDIFindCreateWithExtraIPs(const char *extraIPs) {
    if (!ProMapNDILoadLibrary()) return NULL;
    ProMapNDIFinderHandle *handle = calloc(1, sizeof(*handle));
    if (!handle) return NULL;
    handle->extraIPs = strdup(extraIPs ? extraIPs : "");
    if (!handle->extraIPs) {
        free(handle);
        return NULL;
    }
    ProMapNDIRuntimeFindSettings settings = {
        .showLocalSources = true,
        .groups = NULL,
        .extraIPs = handle->extraIPs
    };
    handle->instance = gNDI.findCreate(&settings);
    if (!handle->instance) {
        free(handle->extraIPs);
        free(handle);
        return NULL;
    }
    return handle;
}

void ProMapNDIFindDestroy(void *finder) {
    ProMapNDIFinderHandle *handle = finder;
    if (!handle) return;
    if (handle->instance && gNDI.findDestroy) gNDI.findDestroy(handle->instance);
    free(handle->extraIPs);
    free(handle);
}

bool ProMapNDIFindWaitForSources(void *finder, uint32_t timeoutMilliseconds) {
    ProMapNDIFinderHandle *handle = finder;
    return handle && handle->instance && gNDI.findWait
        ? gNDI.findWait(handle->instance, timeoutMilliseconds) : false;
}

int32_t ProMapNDIFindCopySources(void *finder) {
    ProMapNDIFreeCopiedSources();
    ProMapNDIFinderHandle *handle = finder;
    if (!handle || !handle->instance || !gNDI.findSources) return 0;

    uint32_t sourceCount = 0;
    const ProMapNDIRuntimeSource *sources = gNDI.findSources(handle->instance, &sourceCount);
    if (!sources || sourceCount == 0) return 0;

    ProMapNDISource *copied = calloc(sourceCount, sizeof(ProMapNDISource));
    if (!copied) return 0;
    for (uint32_t index = 0; index < sourceCount; ++index) {
        copied[index].name = strdup(sources[index].name ? sources[index].name : "");
        copied[index].url = strdup(sources[index].url ? sources[index].url : "");
        if (!copied[index].name || !copied[index].url) {
            for (uint32_t freeIndex = 0; freeIndex < sourceCount; ++freeIndex) {
                free(copied[freeIndex].name);
                free(copied[freeIndex].url);
            }
            free(copied);
            return 0;
        }
    }
    gCopiedSources = copied;
    gCopiedSourceCount = sourceCount;
    return (int32_t)sourceCount;
}

const char *ProMapNDIFindSourceNameAt(uint32_t index) {
    return index < gCopiedSourceCount ? gCopiedSources[index].name : NULL;
}

const char *ProMapNDIFindSourceURLAt(uint32_t index) {
    return index < gCopiedSourceCount ? gCopiedSources[index].url : NULL;
}

void ProMapNDIFreeCopiedSources(void) {
    if (!gCopiedSources) return;
    for (uint32_t index = 0; index < gCopiedSourceCount; ++index) {
        free(gCopiedSources[index].name);
        free(gCopiedSources[index].url);
    }
    free(gCopiedSources);
    gCopiedSources = NULL;
    gCopiedSourceCount = 0;
}

void *ProMapNDIReceiverCreate(const char *name, const char *url, int32_t bandwidth) {
    if (!name || !gNDI.receiverCreate) return NULL;
    ProMapNDIReceiverHandle *handle = calloc(1, sizeof(*handle));
    if (!handle) return NULL;
    handle->sourceName = strdup(name);
    handle->sourceURL = url ? strdup(url) : NULL;
    if (!handle->sourceName || (url && !handle->sourceURL)) {
        free(handle->sourceName);
        free(handle->sourceURL);
        free(handle);
        return NULL;
    }
    ProMapNDIRuntimeReceiverSettings settings = {0};
    settings.source.name = handle->sourceName;
    settings.source.url = handle->sourceURL;
    settings.colorFormat = 0; // BGRX without alpha, BGRA with alpha
    settings.bandwidth = bandwidth == 0 ? 0 : 100; // lowest or highest bandwidth
    settings.allowVideoFields = false;
    settings.receiverName = "ProMap NDI Input";
    handle->instance = gNDI.receiverCreate(&settings);
    if (!handle->instance) {
        free(handle->sourceName);
        free(handle->sourceURL);
        free(handle);
        return NULL;
    }
    return handle;
}

int32_t ProMapNDIReceiverCapture(void *receiver, ProMapNDIVideoFrame *videoOutput, void **frameHandle, uint32_t timeoutMilliseconds) {
    if (frameHandle) *frameHandle = NULL;
    ProMapNDIReceiverHandle *receiverHandle = receiver;
    if (!receiverHandle || !receiverHandle->instance || !videoOutput || !frameHandle || !gNDI.receiverCapture) return -1;
    memset(videoOutput, 0, sizeof(*videoOutput));

    ProMapNDIFrameStorage *storage = calloc(1, sizeof(ProMapNDIFrameStorage));
    if (!storage) return -1;
    int32_t result = gNDI.receiverCapture(receiverHandle->instance, &storage->video, NULL, NULL, timeoutMilliseconds);
    if (result == 1) {
        storage->frameType = result;
        videoOutput->width = storage->video.width;
        videoOutput->height = storage->video.height;
        videoOutput->stride = storage->video.stride;
        videoOutput->frameRateNumerator = storage->video.frameRateNumerator;
        videoOutput->frameRateDenominator = storage->video.frameRateDenominator;
        videoOutput->fourCC = (uint32_t)storage->video.fourCC;
        videoOutput->data = storage->video.data;
        uint32_t bgraForward = (uint32_t)'B' | ((uint32_t)'G' << 8) | ((uint32_t)'R' << 16) | ((uint32_t)'A' << 24);
        uint32_t bgraReverse = ((uint32_t)'B' << 24) | ((uint32_t)'G' << 16) | ((uint32_t)'R' << 8) | (uint32_t)'A';
        videoOutput->hasAlpha = videoOutput->fourCC == bgraForward || videoOutput->fourCC == bgraReverse;
    } else {
        free(storage);
        return result;
    }
    *frameHandle = storage;
    return result;
}

void ProMapNDIReceiverFreeFrame(void *receiver, void *frameHandle) {
    ProMapNDIFrameStorage *storage = frameHandle;
    if (!storage) return;
    ProMapNDIReceiverHandle *receiverHandle = receiver;
    if (receiverHandle && receiverHandle->instance) {
        if (storage->frameType == 1 && gNDI.receiverFreeVideo) gNDI.receiverFreeVideo(receiverHandle->instance, &storage->video);
    }
    free(storage);
}

void ProMapNDIReceiverDestroy(void *receiver) {
    ProMapNDIReceiverHandle *handle = receiver;
    if (!handle) return;
    if (handle->instance && gNDI.receiverDestroy) gNDI.receiverDestroy(handle->instance);
    free(handle->sourceName);
    free(handle->sourceURL);
    free(handle);
}

int32_t ProMapNDIReceiverConnectionCount(void *receiver) {
    ProMapNDIReceiverHandle *handle = receiver;
    if (!handle || !handle->instance || !gNDI.receiverConnectionCount) return -1;
    return gNDI.receiverConnectionCount(handle->instance);
}

bool ProMapNDISendAvailable(void) {
    return ProMapNDILoadLibrary() && gNDI.sendCreate && gNDI.sendVideo && gNDI.sendDestroy;
}

void *ProMapNDISendCreate(const char *name) {
    if (!name || !ProMapNDISendAvailable()) return NULL;
    ProMapNDIRuntimeSendSettings settings = {0};
    settings.name = name;
    settings.groups = NULL;
    settings.clockVideo = false;
    settings.clockAudio = false;
    return gNDI.sendCreate(&settings);
}

bool ProMapNDISendVideoFrame(void *sender, int32_t width, int32_t height, int32_t frameRateNumerator, int32_t frameRateDenominator, const uint8_t *bgraData) {
    if (!sender || !bgraData || width <= 0 || height <= 0 || (width & 1) != 0
        || width > INT_MAX / 4 || frameRateNumerator <= 0 || frameRateDenominator <= 0
        || !ProMapNDISendAvailable()) return false;
    ProMapNDIRuntimeVideoFrame frame = {0};
    frame.width = width;
    frame.height = height;
    frame.fourCC = 0x41524742; // NDIlib_FourCC_type_BGRA
    frame.frameRateNumerator = frameRateNumerator;
    frame.frameRateDenominator = frameRateDenominator;
    frame.pictureAspectRatio = (float)width / (float)height;
    frame.frameFormat = 1; // NDIlib_frame_format_type_progressive
    frame.timecode = INT64_MAX; // NDIlib_send_timecode_synthesize
    frame.data = (uint8_t *)bgraData;
    frame.stride = width * 4;
    gNDI.sendVideo(sender, &frame);
    return true;
}

void ProMapNDISendDestroy(void *sender) {
    if (sender && gNDI.sendDestroy) gNDI.sendDestroy(sender);
}

#else

int32_t ProMapNDIInitialize(void) { return 0; }
const char *ProMapNDIStatusMessage(int32_t status) {
    (void)status;
    return "NDI SDK headers were not available when ProMap was built. Install the NDI SDK and rebuild to enable NDI inputs.";
}
void *ProMapNDIFindCreate(void) { return NULL; }
void *ProMapNDIFindCreateWithExtraIPs(const char *extraIPs) { (void)extraIPs; return NULL; }
void ProMapNDIFindDestroy(void *finder) { (void)finder; }
bool ProMapNDIFindWaitForSources(void *finder, uint32_t timeoutMilliseconds) {
    (void)finder; (void)timeoutMilliseconds; return false;
}
int32_t ProMapNDIFindCopySources(void *finder) { (void)finder; return 0; }
const char *ProMapNDIFindSourceNameAt(uint32_t index) { (void)index; return NULL; }
const char *ProMapNDIFindSourceURLAt(uint32_t index) { (void)index; return NULL; }
void ProMapNDIFreeCopiedSources(void) {}
void *ProMapNDIReceiverCreate(const char *name, const char *url, int32_t bandwidth) {
    (void)name; (void)url; (void)bandwidth; return NULL;
}
int32_t ProMapNDIReceiverCapture(void *receiver, ProMapNDIVideoFrame *videoFrame, void **frameHandle, uint32_t timeoutMilliseconds) {
    (void)receiver; (void)videoFrame; (void)frameHandle; (void)timeoutMilliseconds; return -1;
}
int32_t ProMapNDIReceiverConnectionCount(void *receiver) { (void)receiver; return -1; }
void ProMapNDIReceiverFreeFrame(void *receiver, void *frameHandle) {
    (void)receiver; (void)frameHandle;
}
void ProMapNDIReceiverDestroy(void *receiver) { (void)receiver; }
bool ProMapNDISendAvailable(void) { return false; }
void *ProMapNDISendCreate(const char *name) { (void)name; return NULL; }
bool ProMapNDISendVideoFrame(void *sender, int32_t width, int32_t height, int32_t frameRateNumerator, int32_t frameRateDenominator, const uint8_t *bgraData) { (void)sender; (void)width; (void)height; (void)frameRateNumerator; (void)frameRateDenominator; (void)bgraData; return false; }
void ProMapNDISendDestroy(void *sender) { (void)sender; }

#endif
