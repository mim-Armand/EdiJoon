#ifndef EDIJOON_CUTCORE_H
#define EDIJOON_CUTCORE_H

#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include "TimeLens.h"

#ifdef __cplusplus
extern "C" {
#endif

// All time values use project frames. The client serializes access to each timeline.
typedef struct EJCut EJCut;
typedef struct {
    uint64_t id;
    int32_t source;
    int64_t sourceFrames;
    int64_t start;
    int64_t frames;
    double gain;
} EJSegment;

EJCut * _Nullable EJCutCreate(const EJSegment * _Nonnull clips, ptrdiff_t count);
void EJCutDestroy(EJCut * _Nonnull cut);
ptrdiff_t EJCutCount(const EJCut * _Nonnull cut);
int64_t EJCutFrames(const EJCut * _Nonnull cut);
uint64_t EJCutRevision(const EJCut * _Nonnull cut);
bool EJCutRead(const EJCut * _Nonnull cut, ptrdiff_t index, EJSegment * _Nonnull segment);

// Commands target a stable segment ID at the specified revision. Trim uses
// absolute source frames. Split is relative to the current segment's start.
bool EJCutTrim(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, int64_t start, int64_t frames);
bool EJCutSplit(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, int64_t offset);
bool EJCutRemove(EJCut * _Nonnull cut, uint64_t rev, uint64_t id);
bool EJCutMove(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, ptrdiff_t finalIndex);
bool EJCutGain(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, double gain);
bool EJCutCanUndo(const EJCut * _Nonnull cut);
bool EJCutCanRedo(const EJCut * _Nonnull cut);
bool EJCutUndo(EJCut * _Nonnull cut, uint64_t rev);
bool EJCutRedo(EJCut * _Nonnull cut, uint64_t rev);

// Deterministic, nonnegative display heights. No audio samples or playback.
void EJCutDisplayBins(uint32_t seed, float * _Nonnull bins, ptrdiff_t count);

#ifdef __cplusplus
}
#endif
#endif
