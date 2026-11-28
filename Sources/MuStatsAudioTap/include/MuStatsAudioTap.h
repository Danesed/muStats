#ifndef MUSTATS_AUDIO_TAP_H
#define MUSTATS_AUDIO_TAP_H

#include <CoreAudio/CoreAudio.h>
#include <stdint.h>

// The render callback of the per-app volume, in C on purpose.
//
// Core Audio calls it on a real-time thread some hundred times a second, where an
// allocation, a lock or a reference count taken at the wrong moment is a dropout
// the user hears. Swift gives no promise about any of the three inside a closure;
// C does, by having none of them. Everything the callback touches is in one
// struct, and the only thing it shares with another thread is one atomic float.

#pragma clang assume_nonnull begin

typedef struct MuTapRender MuTapRender;

MuTapRender *_Nullable MuTapRenderCreate(void);
// Only once the IO proc is destroyed: the callback holds this pointer.
void MuTapRenderDestroy(MuTapRender *render);

// The gain the callback moves towards, from any thread.
void MuTapRenderSetGain(MuTapRender *render, float gain);

// Only while the device is stopped. `left` and `right` are the output device's
// channels for stereo, counted from zero across all of its streams; `startGain`
// is where the ramp begins, zero to fade in.
void MuTapRenderPrepare(MuTapRender *render, double sampleRate,
                        uint32_t left, uint32_t right, float startGain);

// How many times the callback has run. For the diagnostics, never for logic.
uint64_t MuTapRenderCallbackCount(const MuTapRender *render);

// The AudioDeviceIOProc. `clientData` is the MuTapRender.
OSStatus MuTapRenderIOProc(AudioObjectID device, const AudioTimeStamp *now,
                           const AudioBufferList *input, const AudioTimeStamp *inputTime,
                           AudioBufferList *output, const AudioTimeStamp *outputTime,
                           void *_Nullable clientData);

// The two pure pieces, exposed for the tests.

// The gain `frames` frames after `gain`, moving to `target` by at most `step` a frame.
float MuTapRamp(float gain, float target, float step, uint32_t frames);

// Copies the tap's stereo, the last buffer of `input`, to the `left` and `right`
// channels of `output` with the ramped gain, and silences every other channel.
// Returns the gain after the last frame.
float MuTapMix(const AudioBufferList *_Nullable input, AudioBufferList *output,
               uint32_t left, uint32_t right, float gain, float target, float step);

#pragma clang assume_nonnull end

#endif
