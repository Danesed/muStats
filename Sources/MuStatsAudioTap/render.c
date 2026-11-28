#include "MuStatsAudioTap.h"

#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

struct MuTapRender {
    // Written by the main thread when a lever moves, read once per callback.
    _Atomic float target;
    // The IO thread's own: where the ramp is now.
    float gain;
    // The most the gain may move in one frame: the whole range in 30 ms, slow
    // enough that a jump from 100% to mute is a fade and not a click.
    float step;
    uint32_t left;
    uint32_t right;
    _Atomic uint64_t callbacks;
};

static const double kRampSeconds = 0.030;

MuTapRender *MuTapRenderCreate(void) {
    MuTapRender *render = calloc(1, sizeof(MuTapRender));
    if (render == NULL) { return NULL; }
    atomic_init(&render->target, 1.0f);
    atomic_init(&render->callbacks, 0);
    render->gain = 1.0f;
    render->step = 1.0f / (float)(kRampSeconds * 48000.0);
    render->left = 0;
    render->right = 1;
    return render;
}

void MuTapRenderDestroy(MuTapRender *render) {
    free(render);
}

void MuTapRenderSetGain(MuTapRender *render, float gain) {
    if (render == NULL) { return; }
    if (!(gain >= 0.0f)) { gain = 0.0f; }  // also catches NaN
    if (gain > 1.0f) { gain = 1.0f; }
    atomic_store_explicit(&render->target, gain, memory_order_relaxed);
}

void MuTapRenderPrepare(MuTapRender *render, double sampleRate,
                        uint32_t left, uint32_t right, float startGain) {
    if (render == NULL) { return; }
    if (!(sampleRate >= 8000.0)) { sampleRate = 48000.0; }
    render->step = 1.0f / (float)(kRampSeconds * sampleRate);
    render->left = left;
    render->right = right;
    render->gain = startGain;
}

uint64_t MuTapRenderCallbackCount(const MuTapRender *render) {
    if (render == NULL) { return 0; }
    return atomic_load_explicit(&render->callbacks, memory_order_relaxed);
}

static inline float advance(float gain, float target, float step) {
    if (gain < target) {
        gain += step;
        if (gain > target) { gain = target; }
    } else if (gain > target) {
        gain -= step;
        if (gain < target) { gain = target; }
    }
    return gain;
}

float MuTapRamp(float gain, float target, float step, uint32_t frames) {
    float distance = target - gain;
    float reach = step * (float)frames;
    if (distance > reach) { return gain + reach; }
    if (distance < -reach) { return gain - reach; }
    return target;
}

static void silence(AudioBufferList *output) {
    for (UInt32 i = 0; i < output->mNumberBuffers; i++) {
        AudioBuffer *buffer = &output->mBuffers[i];
        if (buffer->mData != NULL) { memset(buffer->mData, 0, buffer->mDataByteSize); }
    }
}

float MuTapMix(const AudioBufferList *input, AudioBufferList *output,
               uint32_t left, uint32_t right, float gain, float target, float step) {
    if (output == NULL) { return gain; }

    // The tap's stream comes after the streams of the device's own inputs, which
    // an output device with a microphone built in brings along: it is the last.
    const float *source = NULL;
    UInt32 sourceChannels = 0, sourceFrames = 0;
    if (input != NULL) {
        for (UInt32 i = input->mNumberBuffers; i > 0; i--) {
            const AudioBuffer *buffer = &input->mBuffers[i - 1];
            if (buffer->mData != NULL && buffer->mNumberChannels > 0) {
                source = (const float *)buffer->mData;
                sourceChannels = buffer->mNumberChannels;
                sourceFrames = buffer->mDataByteSize / (UInt32)(sizeof(float) * sourceChannels);
                break;
            }
        }
    }
    // Nothing to play: silence, and the ramp jumps, since nobody hears it move.
    if (source == NULL || sourceFrames == 0) {
        silence(output);
        return target;
    }
    // Muted and already there: silence, and no arithmetic.
    if (gain == 0.0f && target == 0.0f) {
        silence(output);
        return 0.0f;
    }

    UInt32 total = 0;
    for (UInt32 i = 0; i < output->mNumberBuffers; i++) { total += output->mBuffers[i].mNumberChannels; }
    // A device that names channels it does not have gets its first two.
    if (left >= total || right >= total || left == right) {
        left = 0;
        right = total > 1 ? 1 : 0;
    }
    const UInt32 sourceRight = sourceChannels > 1 ? 1 : 0;

    UInt32 channel = 0;
    UInt32 rendered = 0;
    for (UInt32 i = 0; i < output->mNumberBuffers; i++) {
        AudioBuffer *buffer = &output->mBuffers[i];
        const UInt32 channels = buffer->mNumberChannels;
        if (buffer->mData == NULL || channels == 0) { channel += channels; continue; }
        float *out = (float *)buffer->mData;
        const UInt32 capacity = buffer->mDataByteSize / (UInt32)(sizeof(float) * channels);
        const UInt32 frames = capacity < sourceFrames ? capacity : sourceFrames;
        if (frames > rendered) { rendered = frames; }

        for (UInt32 k = 0; k < channels; k++, channel++) {
            const int isLeft = channel == left, isRight = channel == right;
            if (!isLeft && !isRight) {
                for (UInt32 f = 0; f < capacity; f++) { out[f * channels + k] = 0.0f; }
                continue;
            }
            // Every channel walks the same ramp from the same start, so left and
            // right carry the same gain on every frame.
            float g = gain;
            if (total == 1) {
                // One speaker: both sides, halved.
                for (UInt32 f = 0; f < frames; f++) {
                    g = advance(g, target, step);
                    out[f] = (source[f * sourceChannels] + source[f * sourceChannels + sourceRight]) * 0.5f * g;
                }
            } else {
                const UInt32 from = isLeft ? 0 : sourceRight;
                if (g == target) {
                    for (UInt32 f = 0; f < frames; f++) {
                        out[f * channels + k] = source[f * sourceChannels + from] * g;
                    }
                } else {
                    for (UInt32 f = 0; f < frames; f++) {
                        g = advance(g, target, step);
                        out[f * channels + k] = source[f * sourceChannels + from] * g;
                    }
                }
            }
            for (UInt32 f = frames; f < capacity; f++) { out[f * channels + k] = 0.0f; }
        }
    }
    return MuTapRamp(gain, target, step, rendered);
}

OSStatus MuTapRenderIOProc(AudioObjectID device, const AudioTimeStamp *now,
                           const AudioBufferList *input, const AudioTimeStamp *inputTime,
                           AudioBufferList *output, const AudioTimeStamp *outputTime,
                           void *clientData) {
    (void)device; (void)now; (void)inputTime; (void)outputTime;
    MuTapRender *render = (MuTapRender *)clientData;
    if (render == NULL || output == NULL) { return noErr; }
    const float target = atomic_load_explicit(&render->target, memory_order_relaxed);
    render->gain = MuTapMix(input, output, render->left, render->right,
                            render->gain, target, render->step);
    atomic_fetch_add_explicit(&render->callbacks, 1, memory_order_relaxed);
    return noErr;
}
