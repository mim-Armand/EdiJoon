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
// Start end-to-end, alternating between the top (1) and base (0) layers.
// Edits on a layered cut preserve all unrelated positions, including gaps.
EJCut * _Nullable EJCutCreateLayered(const EJSegment * _Nonnull clips, ptrdiff_t count);
// Start with no clips or history. Reset advances the revision so pending edits expire.
EJCut * _Nullable EJCutCreateEmpty(bool layered);
bool EJCutStartEmpty(EJCut * _Nonnull cut, uint64_t rev);
void EJCutDestroy(EJCut * _Nonnull cut);
ptrdiff_t EJCutCount(const EJCut * _Nonnull cut);
int64_t EJCutFrames(const EJCut * _Nonnull cut);
uint64_t EJCutRevision(const EJCut * _Nonnull cut);
// Mark nonnegative source IDs referenced by the current cut or its undo/redo history.
void EJCutMarkSources(const EJCut * _Nonnull cut, uint8_t * _Nonnull marks, ptrdiff_t count);
bool EJCutRead(const EJCut * _Nonnull cut, ptrdiff_t index, EJSegment * _Nonnull segment);
// Project position is independent of EJSegment.start, which addresses source media.
// Both accessors return -1 for invalid indices. A sequential cut uses layer 0.
int64_t EJCutPosition(const EJCut * _Nonnull cut, ptrdiff_t index);
int32_t EJCutLayer(const EJCut * _Nonnull cut, ptrdiff_t index);
// 0 original, 1 monochrome, 2 warm, 3 cool, 4 vivid. Invalid indices return -1.
int32_t EJCutEffect(const EJCut * _Nonnull cut, ptrdiff_t index);

// Commands target a stable segment ID at the specified revision. Trim uses
// absolute source frames and keeps the project position of a layered segment.
// Split is relative to the current segment's start.
bool EJCutTrim(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, int64_t start, int64_t frames);
bool EJCutSplit(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, int64_t offset);
bool EJCutRemove(EJCut * _Nonnull cut, uint64_t rev, uint64_t id);
// Move reorders a sequential cut. Place relocates a layered clip without
// changing its array index. Intersecting ranges must occupy different layers.
bool EJCutMove(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, ptrdiff_t finalIndex);
bool EJCutPlace(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, int32_t layer, int64_t position);
bool EJCutGain(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, double gain);

// Layered edits address [offset, offset + frames) relative to the named clip.
// Each edit takes one undo. Moves and effects retain the selected piece's ID.
// Deletion leaves a gap and keeps that ID on the first remaining fragment.
bool EJCutDeleteRange(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, int64_t offset, int64_t frames);
// Ripple removes the selected interval and its time from the clip's layer,
// or from both layers. CloseGap removes time only if that interval is empty.
bool EJCutRipple(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, int64_t offset,
                 int64_t frames, bool allLayers);
bool EJCutCloseGap(EJCut * _Nonnull cut, uint64_t rev, int32_t layer, int64_t start, int64_t frames);
// Boundaries are absolute project frames. A trailing boundary is exclusive.
// Edge preserves the opposite endpoint. Roll preserves both outer endpoints.
bool EJCutEdge(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, bool leading, int64_t boundary);
bool EJCutRoll(EJCut * _Nonnull cut, uint64_t rev, uint64_t leftID, uint64_t rightID, int64_t boundary);
bool EJCutMoveRange(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, int64_t offset, int64_t frames,
                    int32_t layer, int64_t position);
// Effects preserve the existing fade envelope. A range that would shorten
// a fade or either side of a crossfade is rejected without a partial edit.
bool EJCutRangeGain(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, int64_t offset, int64_t frames,
                    double gain);
bool EJCutRangeEffect(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, int64_t offset, int64_t frames,
                      int32_t effect);
// The nonzero gain to restore when unmuting stays with the source through
// slices and history. Paste preserves it and assigns a fresh segment ID.
double EJCutUnmuteGain(const EJCut * _Nonnull cut, ptrdiff_t index);
bool EJCutInsert(EJCut * _Nonnull cut, uint64_t rev, const EJSegment * _Nonnull segment,
                 int32_t effect, int32_t layer, int64_t position, double unmuteGain);

// Durations use project frames. A crossfade belongs to the outgoing clip and
// is valid only while that same pair remains adjacent on the same layer.
typedef struct {
    int64_t fadeIn, fadeOut, crossfade;
} EJAudioFades;
EJAudioFades EJCutFades(const EJCut * _Nonnull cut, ptrdiff_t index);
bool EJCutSetFades(EJCut * _Nonnull cut, uint64_t rev, uint64_t id, EJAudioFades fades);
// Finish the current edit before publishing it. The decoder knows the true
// audio interval, which may be shorter than the picture. Only reductions
// are allowed. They belong to this revision, with no separate undo step.
bool EJCutConstrainFades(EJCut * _Nonnull cut, uint64_t rev, ptrdiff_t index, EJAudioFades fades);
bool EJCutInsertWithFades(EJCut * _Nonnull cut, uint64_t rev, const EJSegment * _Nonnull segment,
                          int32_t effect, int32_t layer, int64_t position, double unmuteGain,
                          EJAudioFades fades);

typedef struct {
    int32_t source;
    int64_t frames;
    int32_t layer;
} EJImport;
typedef struct {
    int32_t numerator, denominator, width, height;
} EJFormat;

typedef struct {
    EJSegment segment;
    int64_t position;
    int32_t layer;
    int32_t effect;
    double unmuteGain;
} EJPlacement;

EJFormat EJCutFormat(const EJCut * _Nonnull cut);
// A scene edit replaces the proposed intervals atomically. The snapshot token
// follows undo/redo, whereas the public revision always increases.
uint64_t EJCutSnapshotToken(const EJCut * _Nonnull cut);
uint64_t EJCutSerial(const EJCut * _Nonnull cut);
uint64_t EJCutParent(const EJCut * _Nonnull cut, ptrdiff_t index);
bool EJCutHasSnapshot(const EJCut * _Nonnull cut, uint64_t token);
bool EJCutPublish(EJCut * _Nonnull cut, uint64_t rev, const EJPlacement * _Nullable clips,
                  ptrdiff_t count, EJFormat format, int64_t frameLimit,
                  const EJAudioFades * _Nullable fades, int32_t lanes, bool opening);
// Validate before publishing a project. A successful open starts fresh history.
// For 32-bit projects only, IDs in the final 4,096 slots are remapped on
// open to leave headroom. Read current IDs before issuing any commands.
bool EJCutRestore(EJCut * _Nonnull cut, uint64_t rev, const EJPlacement * _Nonnull clips,
                  ptrdiff_t count, EJFormat format, int64_t frameLimit);
bool EJCutRestoreWithFades(EJCut * _Nonnull cut, uint64_t rev, const EJPlacement * _Nonnull clips,
                           ptrdiff_t count, EJFormat format, int64_t frameLimit,
                           const EJAudioFades * _Nonnull fades);
// Append a batch to independent layer ends, optionally replacing the sample
// reel. The first batch on an empty timeline starts history. All other
// imports are undoable as one operation per batch.
bool EJCutImport(EJCut * _Nonnull cut, uint64_t rev, const EJImport * _Nonnull items,
                 ptrdiff_t count, bool replace, int64_t frameLimit, EJFormat format,
                 const int64_t * _Nullable rescaledLengths, ptrdiff_t rescaledCount);

bool EJCutCanUndo(const EJCut * _Nonnull cut);
bool EJCutCanRedo(const EJCut * _Nonnull cut);
bool EJCutUndo(EJCut * _Nonnull cut, uint64_t rev);
bool EJCutRedo(EJCut * _Nonnull cut, uint64_t rev);

// Deterministic, nonnegative display heights. No audio samples or playback.
void EJCutDisplayBins(uint32_t seed, float * _Nonnull bins, ptrdiff_t count);

// Fold a timestamped interleaved float PCM buffer into a zero-initialized
// source envelope. Use the same binsPerSecond for every buffer of a track.
void EJAccumulateAudioPeaks(const float * _Nonnull pcm, ptrdiff_t frames, ptrdiff_t channels,
                            double startSeconds, double sampleRate, double binsPerSecond,
                            float * _Nonnull peaks, ptrdiff_t count);

#ifdef __cplusplus
}
#endif
#endif
