#include "CutCore.h"
#include <algorithm>
#include <cmath>
#include <memory>
#include <unordered_set>
#include <utility>
#include <vector>

namespace {
using Sequence = std::vector<EJSegment>;
constexpr size_t historyLimit = 128;
constexpr size_t segmentLimit = 4096;

int64_t frameCount(const Sequence &clips) {
    int64_t sum = 0;
    for (const auto &clip : clips) {
        if (clip.frames < 1 || clip.frames > INT64_MAX - sum) return -1;
        sum += clip.frames;
    }
    return sum;
}

bool validGain(double gain) { return std::isfinite(gain) && gain >= 0 && gain <= 2; }
bool validRange(int64_t start, int64_t frames, int64_t length) {
    return start >= 0 && frames >= 1 && frames <= length && start <= length - frames;
}
} // namespace

// Keep only edit decisions in history. Source media is immutable and never copied.
struct EJCut {
    std::vector<Sequence> history;
    size_t cursor = 0;
    uint64_t revision = 0;
    uint64_t lastID = 0;

    const Sequence &clips() const { return history[cursor]; }
    bool accepts(uint64_t requested) const { return requested == revision && revision != UINT64_MAX; }

    template<class Operation>
    bool change(uint64_t requested, uint64_t id, Operation apply) {
        if (!accepts(requested)) return false;
        try {
            Sequence next = clips();
            auto match = std::find_if(next.begin(), next.end(), [id](const auto &c) { return c.id == id; });
            if (match == next.end() || !apply(next, match) || frameCount(next) < 1) return false;
            // Capacity was reserved at creation, so commit cannot allocate or
            // discard a redo path on failure.
            history.erase(history.begin() + cursor + 1, history.end());
            history.push_back(std::move(next));
            if (history.size() > historyLimit + 1) history.erase(history.begin());
            cursor = history.size() - 1;
            ++revision;
            return true;
        } catch (...) { return false; }
    }
};

EJCut *EJCutCreate(const EJSegment *clips, ptrdiff_t count) {
    if (count < 1 || size_t(count) > segmentLimit) return nullptr;
    try {
        auto cut = std::make_unique<EJCut>();
        cut->history.reserve(historyLimit + 2);
        cut->history.emplace_back(clips, clips + count);
        if (frameCount(cut->clips()) < 1) return nullptr;
        std::unordered_set<uint64_t> seen;
        for (const auto &clip : cut->clips()) {
            if (!validRange(clip.start, clip.frames, clip.sourceFrames) ||
                !validGain(clip.gain) || clip.source < 0 || !seen.insert(clip.id).second) return nullptr;
            cut->lastID = std::max(cut->lastID, clip.id);
        }
        return cut.release();
    } catch (...) { return nullptr; }
}

void EJCutDestroy(EJCut *cut) { delete cut; }
ptrdiff_t EJCutCount(const EJCut *cut) { return cut->clips().size(); }
int64_t EJCutFrames(const EJCut *cut) { return frameCount(cut->clips()); }
uint64_t EJCutRevision(const EJCut *cut) { return cut->revision; }

bool EJCutRead(const EJCut *cut, ptrdiff_t index, EJSegment *segment) {
    if (index < 0 || size_t(index) >= cut->clips().size()) return false;
    *segment = cut->clips()[index];
    return true;
}

bool EJCutTrim(EJCut *cut, uint64_t rev, uint64_t id, int64_t start, int64_t frames) {
    return cut->change(rev, id, [=](Sequence &, auto clip) {
        if (!validRange(start, frames, clip->sourceFrames) ||
            (clip->start == start && clip->frames == frames)) return false;
        clip->start = start;
        clip->frames = frames;
        return true;
    });
}

bool EJCutSplit(EJCut *cut, uint64_t rev, uint64_t id, int64_t offset) {
    if (cut->lastID == UINT64_MAX || cut->clips().size() >= segmentLimit) return false;
    bool done = cut->change(rev, id, [=](Sequence &next, auto clip) {
        if (offset < 1 || offset >= clip->frames) return false;
        auto tail = *clip;
        tail.id = cut->lastID + 1;
        tail.start += offset;
        tail.frames -= offset;
        clip->frames = offset;
        next.insert(clip + 1, tail);
        return true;
    });
    if (done) ++cut->lastID; // Never recycle an ID, even after undo.
    return done;
}

bool EJCutRemove(EJCut *cut, uint64_t rev, uint64_t id) {
    return cut->change(rev, id, [](Sequence &next, auto clip) {
        if (next.size() == 1) return false;
        next.erase(clip);
        return true;
    });
}

bool EJCutMove(EJCut *cut, uint64_t rev, uint64_t id, ptrdiff_t finalIndex) {
    return cut->change(rev, id, [=](Sequence &next, auto clip) {
        if (finalIndex < 0 || size_t(finalIndex) >= next.size() || finalIndex == clip - next.begin()) return false;
        auto moved = *clip;
        next.erase(clip);
        next.insert(next.begin() + finalIndex, moved);
        return true;
    });
}

bool EJCutGain(EJCut *cut, uint64_t rev, uint64_t id, double gain) {
    return cut->change(rev, id, [=](Sequence &, auto clip) {
        if (!validGain(gain) || clip->gain == gain) return false;
        clip->gain = gain;
        return true;
    });
}

bool EJCutCanUndo(const EJCut *cut) { return cut->cursor > 0; }
bool EJCutCanRedo(const EJCut *cut) { return cut->cursor + 1 < cut->history.size(); }

bool EJCutUndo(EJCut *cut, uint64_t rev) {
    if (!cut->accepts(rev) || !EJCutCanUndo(cut)) return false;
    --cut->cursor;
    ++cut->revision;
    return true;
}

bool EJCutRedo(EJCut *cut, uint64_t rev) {
    if (!cut->accepts(rev) || !EJCutCanRedo(cut)) return false;
    ++cut->cursor;
    ++cut->revision;
    return true;
}

void EJCutDisplayBins(uint32_t seed, float *bins, ptrdiff_t count) {
    uint32_t state = seed + 37;
    for (ptrdiff_t i = 0; i < count; ++i) {
        state = state * 1664525u + 1013904223u;
        const double x = double(i) / double(count);
        const double envelope = 0.58 + 0.25 * std::sin(x * 21 + seed) + 0.17 * std::sin(x * 47);
        bins[i] = float(0.04 + envelope * (0.18 + 0.78 * double(state >> 16) / 65536.0));
    }
}
