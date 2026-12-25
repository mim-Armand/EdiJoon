#include "CutCore.h"
#include <algorithm>
#include <array>
#include <cmath>
#include <memory>
#include <unordered_set>
#include <utility>
#include <vector>

namespace {
struct PlacedSegment : EJSegment {
    explicit PlacedSegment(const EJSegment &segment) : EJSegment(segment) {}
    int64_t position = 0;
    int32_t layer = 0;
    int32_t effect = 0;
    double unmuteGain = 1;

    void setGain(double value) {
        if (value == 0 && gain > 0) unmuteGain = gain;
        gain = value;
    }

    PlacedSegment slice(int64_t offset, int64_t length) const {
        auto part = *this;
        part.start += offset;
        part.position += offset;
        part.frames = length;
        return part;
    }
};
enum class RangeResult { reject, keep, erase };
struct Sequence : std::vector<PlacedSegment> {
    using std::vector<PlacedSegment>::vector;
    EJFormat format{};
};
constexpr size_t historyLimit = 128;
constexpr size_t segmentLimit = 4096;

bool pack(Sequence &clips, bool alternate) {
    int64_t sum = 0;
    int32_t layer = 1;
    for (auto &clip : clips) {
        if (clip.frames < 1 || clip.frames > INT64_MAX - sum) return false;
        clip.position = sum;
        if (alternate) clip.layer = layer;
        layer = 1 - layer;
        sum += clip.frames;
    }
    return true;
}

bool validGain(double gain) { return std::isfinite(gain) && gain >= 0 && gain <= 2; }
bool validEffect(int32_t effect) { return effect >= 0 && effect <= 4; }
bool validRange(int64_t start, int64_t frames, int64_t length) {
    return start >= 0 && frames >= 1 && frames <= length && start <= length - frames;
}

// Touching ends are valid since the project and source intervals are half-open.
bool fits(const Sequence &clips, const PlacedSegment &moved) {
    if (moved.layer < 0 || moved.layer > 1 || !validRange(moved.position, moved.frames, INT64_MAX)) return false;
    return std::none_of(clips.begin(), clips.end(), [&](const auto &clip) {
        return clip.id != moved.id && clip.layer == moved.layer &&
               moved.position < clip.position + clip.frames &&
               clip.position < moved.position + moved.frames;
    });
}
} // namespace

// Keep only edit decisions in history. Source media is immutable and never copied.
struct EJCut {
    std::vector<Sequence> history;
    bool layered = false;
    size_t cursor = 0;
    uint64_t revision = 0;
    uint64_t lastID = 0;

    const Sequence &clips() const { return history[cursor]; }
    bool accepts(uint64_t requested) const { return requested == revision && revision != UINT64_MAX; }

    template<class Operation>
    bool transact(uint64_t requested, Operation apply) {
        if (!accepts(requested)) return false;
        try {
            Sequence next = clips();
            if (!apply(next) || next.empty() || next.size() > segmentLimit) return false;
            if (!layered && !pack(next, false)) return false;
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

    template<class Operation>
    bool change(uint64_t requested, uint64_t id, Operation apply) {
        return transact(requested, [&](Sequence &next) {
            auto match = std::find_if(next.begin(), next.end(), [id](const auto &c) { return c.id == id; });
            return match != next.end() && apply(next, match);
        });
    }

    // Build all fragments before committing. A failed edit cannot leak a
    // preliminary split, consume an ID or discard redo history.
    template<class Operation>
    bool changeRange(uint64_t requested, uint64_t id, int64_t offset, int64_t frames, Operation apply) {
        if (!layered) return false;
        uint64_t serial = lastID;
        bool done = change(requested, id, [&](Sequence &next, auto clip) {
            if (!validRange(offset, frames, clip->frames)) return false;
            auto selected = clip->slice(offset, frames);
            const auto result = apply(selected);
            if (result == RangeResult::reject) return false;

            const auto end = offset + frames;
            std::array<PlacedSegment, 3> parts{*clip, *clip, *clip};
            size_t count = 0, retained = 0;
            if (offset > 0) parts[count++] = clip->slice(0, offset);
            if (result == RangeResult::keep) {
                retained = count;
                parts[count++] = selected;
            }
            if (end < clip->frames) parts[count++] = clip->slice(end, clip->frames - end);
            if (count == 0) {
                next.erase(clip);
                return true;
            }
            if (count - 1 > UINT64_MAX - serial || next.size() + count - 1 > segmentLimit) return false;
            for (size_t i = 0; i < count; ++i) {
                if (i != retained) parts[i].id = ++serial;
            }
            *clip = parts[0];
            next.insert(clip + 1, parts.begin() + 1, parts.begin() + count);
            // Test the destination against both leftovers as well as all peers.
            return result == RangeResult::erase || fits(next, selected);
        });
        if (done) lastID = serial;
        return done;
    }
};

static EJCut *createCut(const EJSegment *clips, ptrdiff_t count, bool layered) {
    if (count < 1 || size_t(count) > segmentLimit) return nullptr;
    try {
        auto cut = std::make_unique<EJCut>();
        cut->layered = layered;
        cut->history.reserve(historyLimit + 2);
        cut->history.emplace_back(clips, clips + count);
        if (!pack(cut->history.front(), layered)) return nullptr;
        std::unordered_set<uint64_t> seen;
        for (const auto &clip : cut->clips()) {
            if (!validRange(clip.start, clip.frames, clip.sourceFrames) ||
                !validGain(clip.gain) || clip.source < 0 || !seen.insert(clip.id).second) return nullptr;
            cut->lastID = std::max(cut->lastID, clip.id);
        }
        return cut.release();
    } catch (...) { return nullptr; }
}

EJCut *EJCutCreate(const EJSegment *clips, ptrdiff_t count) {
    return createCut(clips, count, false);
}

EJCut *EJCutCreateLayered(const EJSegment *clips, ptrdiff_t count) {
    return createCut(clips, count, true);
}

void EJCutDestroy(EJCut *cut) { delete cut; }
ptrdiff_t EJCutCount(const EJCut *cut) { return cut->clips().size(); }

void EJCutMarkSources(const EJCut *cut, uint8_t *marks, ptrdiff_t count) {
    for (const auto &snapshot : cut->history) {
        for (const auto &clip : snapshot) {
            if (clip.source >= 0 && clip.source < count) marks[clip.source] = 1;
        }
    }
}
int64_t EJCutFrames(const EJCut *cut) {
    int64_t end = 0;
    for (const auto &clip : cut->clips()) end = std::max(end, clip.position + clip.frames);
    return end;
}
uint64_t EJCutRevision(const EJCut *cut) { return cut->revision; }

bool EJCutRead(const EJCut *cut, ptrdiff_t index, EJSegment *segment) {
    if (index < 0 || size_t(index) >= cut->clips().size()) return false;
    *segment = cut->clips()[index];
    return true;
}

int64_t EJCutPosition(const EJCut *cut, ptrdiff_t index) {
    if (index < 0 || size_t(index) >= cut->clips().size()) return -1;
    return cut->clips()[index].position;
}

int32_t EJCutLayer(const EJCut *cut, ptrdiff_t index) {
    if (index < 0 || size_t(index) >= cut->clips().size()) return -1;
    return cut->clips()[index].layer;
}

int32_t EJCutEffect(const EJCut *cut, ptrdiff_t index) {
    if (index < 0 || size_t(index) >= cut->clips().size()) return -1;
    return cut->clips()[index].effect;
}

double EJCutUnmuteGain(const EJCut *cut, ptrdiff_t index) {
    if (index < 0 || size_t(index) >= cut->clips().size()) return 1;
    const auto &clip = cut->clips()[index];
    return clip.gain > 0 ? clip.gain : clip.unmuteGain;
}

bool EJCutTrim(EJCut *cut, uint64_t rev, uint64_t id, int64_t start, int64_t frames) {
    return cut->change(rev, id, [=](Sequence &next, auto clip) {
        if (!validRange(start, frames, clip->sourceFrames) ||
            (clip->start == start && clip->frames == frames)) return false;
        clip->start = start;
        clip->frames = frames;
        return !cut->layered || fits(next, *clip);
    });
}

bool EJCutSplit(EJCut *cut, uint64_t rev, uint64_t id, int64_t offset) {
    if (cut->lastID == UINT64_MAX || cut->clips().size() >= segmentLimit) return false;
    bool done = cut->change(rev, id, [=](Sequence &next, auto clip) {
        if (offset < 1 || offset >= clip->frames) return false;
        auto tail = *clip;
        tail.id = cut->lastID + 1;
        tail.start += offset;
        tail.position += offset;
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
    if (cut->layered) return false;
    return cut->change(rev, id, [=](Sequence &next, auto clip) {
        if (finalIndex < 0 || size_t(finalIndex) >= next.size() || finalIndex == clip - next.begin()) return false;
        auto moved = *clip;
        next.erase(clip);
        next.insert(next.begin() + finalIndex, moved);
        return true;
    });
}

bool EJCutPlace(EJCut *cut, uint64_t rev, uint64_t id, int32_t layer, int64_t position) {
    if (!cut->layered || layer < 0 || layer > 1) return false;
    return cut->change(rev, id, [=](Sequence &next, auto clip) {
        if (clip->layer == layer && clip->position == position) return false;
        clip->layer = layer;
        clip->position = position;
        return fits(next, *clip);
    });
}

bool EJCutGain(EJCut *cut, uint64_t rev, uint64_t id, double gain) {
    return cut->change(rev, id, [=](Sequence &, auto clip) {
        if (!validGain(gain) || clip->gain == gain) return false;
        clip->setGain(gain);
        return true;
    });
}

bool EJCutDeleteRange(EJCut *cut, uint64_t rev, uint64_t id, int64_t offset, int64_t frames) {
    return cut->changeRange(rev, id, offset, frames, [](auto &) { return RangeResult::erase; });
}

bool EJCutMoveRange(EJCut *cut, uint64_t rev, uint64_t id, int64_t offset, int64_t frames,
                    int32_t layer, int64_t position) {
    return cut->changeRange(rev, id, offset, frames, [=](auto &selected) {
        if (selected.layer == layer && selected.position == position) return RangeResult::reject;
        selected.layer = layer;
        selected.position = position;
        return RangeResult::keep;
    });
}

bool EJCutRangeGain(EJCut *cut, uint64_t rev, uint64_t id, int64_t offset, int64_t frames, double gain) {
    if (!validGain(gain)) return false;
    return cut->changeRange(rev, id, offset, frames, [=](auto &selected) {
        if (selected.gain == gain) return RangeResult::reject;
        selected.setGain(gain);
        return RangeResult::keep;
    });
}

bool EJCutRangeEffect(EJCut *cut, uint64_t rev, uint64_t id, int64_t offset, int64_t frames, int32_t effect) {
    if (!validEffect(effect)) return false;
    return cut->changeRange(rev, id, offset, frames, [=](auto &selected) {
        if (selected.effect == effect) return RangeResult::reject;
        selected.effect = effect;
        return RangeResult::keep;
    });
}

bool EJCutInsert(EJCut *cut, uint64_t rev, const EJSegment *segment,
                 int32_t effect, int32_t layer, int64_t position, double unmuteGain) {
    if (!cut->layered || cut->lastID == UINT64_MAX || cut->clips().size() >= segmentLimit ||
        !validGain(unmuteGain) || unmuteGain == 0 ||
        !validEffect(effect) || !validGain(segment->gain) || segment->source < 0 ||
        !validRange(segment->start, segment->frames, segment->sourceFrames)) return false;
    auto paste = PlacedSegment(*segment);
    paste.id = cut->lastID + 1;
    paste.effect = effect;
    paste.unmuteGain = unmuteGain;
    paste.layer = layer;
    paste.position = position;
    bool done = cut->transact(rev, [&](Sequence &next) {
        if (!fits(next, paste)) return false;
        next.push_back(paste);
        return true;
    });
    if (done) cut->lastID = paste.id;
    return done;
}

EJFormat EJCutFormat(const EJCut *cut) { return cut->clips().format; }

static bool validFormat(EJFormat f) {
    if (f.width == 0) return !f.height && !f.numerator && !f.denominator;
    return f.width > 0 && f.height > 0 && f.numerator > 0 && f.denominator > 0;
}

static bool validPositions(const Sequence &clips, int64_t limit) {
    std::array<std::vector<std::pair<int64_t,int64_t>>,2> rows;
    for (const auto &c : clips) {
        if (c.layer < 0 || c.layer > 1 || !validRange(c.position, c.frames, limit)) return false;
        rows[c.layer].emplace_back(c.position, c.position + c.frames);
    }
    for (auto &row : rows) {
        std::sort(row.begin(), row.end());
        for (size_t i = 1; i < row.size(); ++i) if (row[i].first < row[i-1].second) return false;
    }
    return true;
}

bool EJCutRestore(EJCut *cut, uint64_t rev, const EJPlacement *clips, ptrdiff_t count,
                  EJFormat format, int64_t frameLimit) {
    if (!cut->accepts(rev) || !cut->layered || count < 1 || size_t(count) > segmentLimit ||
        !validFormat(format)) return false;
    try {
        Sequence loaded;
        loaded.reserve(count);
        loaded.format = format;
        std::unordered_set<uint64_t> seen;
        uint64_t serial = 0;
        for (ptrdiff_t i = 0; i < count; ++i) {
            const auto &record = clips[i];
            const auto &s = record.segment;
            if (!s.id || !seen.insert(s.id).second || s.source < 0 || !validGain(s.gain) ||
                !validRange(s.start, s.frames, s.sourceFrames) || !validEffect(record.effect) ||
                !validGain(record.unmuteGain) || record.unmuteGain == 0) return false;
            auto &item = loaded.emplace_back(s);
            item.position = record.position;
            item.layer = record.layer;
            item.effect = record.effect;
            item.unmuteGain = record.unmuteGain;
            serial = std::max(serial, s.id);
        }
        if (!validPositions(loaded, frameLimit)) return false;
        cut->history.resize(1);
        cut->history.front() = std::move(loaded);
        cut->lastID = serial;
        cut->cursor = 0;
        ++cut->revision;
        return true;
    } catch (...) { return false; }
}

bool EJCutImport(EJCut *cut, uint64_t rev, const EJImport *items,
                 ptrdiff_t count, bool replace, int64_t frameLimit, EJFormat format,
                 const int64_t *rescaledLengths, ptrdiff_t rescaledCount) {
    if (!validFormat(format)) return false;
    if (!cut->layered || count < 1 || size_t(count) > segmentLimit ||
        uint64_t(count) > UINT64_MAX - cut->lastID || frameLimit < 1) return false;
    uint64_t serial = cut->lastID;
    const bool done = cut->transact(rev, [&](Sequence &next) {
        if (replace) next.clear();
        // If the project began as audio-only, map both endpoints of every
        // existing interval onto the first video's clock in the same undo step.
        if (!next.empty() && !next.format.width && format.width) {
            if (!rescaledLengths || size_t(rescaledCount) != next.size()) return false;
            const double scale = double(format.numerator) / format.denominator / 30.0;
            for (size_t i = 0; i < next.size(); ++i) {
                auto &c = next[i];
                const auto start = std::llround(c.position * scale);
                const auto end = std::llround((c.position + c.frames) * scale);
                // The audio file's old last frame may include padding. Clamp
                // to actual media length on the new grid without slipping a trim.
                if (rescaledLengths[i] < 1) return false;
                c.sourceFrames = rescaledLengths[i];
                c.start = std::min<int64_t>(std::llround(c.start * scale), c.sourceFrames - 1);
                c.frames = std::min(c.sourceFrames - c.start, std::max<int64_t>(1, end - start));
                c.position = start;
            }
            if (!validPositions(next, frameLimit)) return false;
        }
        next.format = format;
        if (next.size() + size_t(count) > segmentLimit) return false;
        next.reserve(next.size() + size_t(count));
        int64_t end[2] = {};
        for (const auto &c : next) end[c.layer] = std::max(end[c.layer], c.position + c.frames);
        for (ptrdiff_t i = 0; i < count; ++i) {
            const auto &item = items[i];
            if (item.source < 0 || item.layer < 0 || item.layer > 1 ||
                !validRange(end[item.layer], item.frames, frameLimit)) return false;
            auto &clip = next.emplace_back(EJSegment{++serial, item.source, item.frames, 0, item.frames, 1});
            clip.layer = item.layer;
            clip.position = end[item.layer];
            end[item.layer] += item.frames;
        }
        return true;
    });
    if (done) cut->lastID = serial;
    return done;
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

void EJAccumulateAudioPeaks(const float *pcm, ptrdiff_t frames, ptrdiff_t channels,
                            double startSeconds, double sampleRate, double binsPerSecond,
                            float *peaks, ptrdiff_t count) {
    if (channels <= 0 || frames <= 0 || frames > PTRDIFF_MAX / channels || count <= 0 ||
        !(sampleRate > 0) || !(binsPerSecond > 0)) return;
    const double start = startSeconds * binsPerSecond;
    const double step = binsPerSecond / sampleRate;
    if (!std::isfinite(start) || !std::isfinite(step) || step <= 0) return;

    // One timestamp calculation per bin. Read all channels before advancing
    // so out-of-phase stereo still has a visible waveform.
    auto frameAt = [&](double bin) {
        const auto frame = std::ceil((bin - start) / step);
        if (frame >= double(frames)) return frames;
        return ptrdiff_t(std::max(0.0, frame));
    };
    for (ptrdiff_t f = frameAt(0); f < frames;) {
        const double position = start + f * step;
        if (position >= count) break;
        const auto bin = ptrdiff_t(std::max(0.0, position));
        const auto end = std::max(f + 1, frameAt(double(bin) + 1));
        float peak = peaks[bin];
        for (auto i = f * channels; i < end * channels; ++i) {
            const float magnitude = std::abs(pcm[i]);
            if (std::isfinite(magnitude)) peak = std::max(peak, magnitude);
        }
        peaks[bin] = std::min(1.0f, peak);
        f = end;
    }
}
