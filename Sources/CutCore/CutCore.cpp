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
    EJAudioFades fades{};
    uint64_t parent = 0;
    uint64_t crossfadePartner = 0;

    void setGain(double value) {
        if (value == 0 && gain > 0) unmuteGain = gain;
        gain = value;
    }

    PlacedSegment slice(int64_t offset, int64_t length) const {
        auto part = *this;
        part.parent = id;
        // Only original edges carry fades. An internal split must never
        // introduce a second transition in the middle of the recording.
        if (offset != 0) part.fades.fadeIn = 0;
        if (offset + length != frames) part.fades.fadeOut = part.fades.crossfade = 0;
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
    int32_t lanes = 2;
    uint64_t token = 0;
    int64_t frameLimit = INT64_MAX;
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

bool validFades(EJAudioFades f, int64_t frames) {
    return f.fadeIn >= 0 && f.fadeIn <= frames && f.fadeOut >= 0 && f.crossfade >= 0 &&
           !(f.fadeOut && f.crossfade) && std::max(f.fadeOut, f.crossfade) <= frames - f.fadeIn;
}

// New settings and restored projects must fit exactly. Only structural
// edits may shorten or remove a ramp. A gain or picture adjustment that
// would split an existing ramp must leave the original timeline intact.
enum class FadePolicy { adjust, assign, preserve };
bool reconcileFades(Sequence &clips, FadePolicy policy) {
    const bool strict = policy != FadePolicy::adjust;
    bool hasJoin = false;
    for (auto &clip : clips) {
        auto &f = clip.fades;
        if (!f.fadeIn && !f.fadeOut && !f.crossfade) continue;
        if (strict && !validFades(f, clip.frames)) return false;
        f.fadeIn = std::min(f.fadeIn, clip.frames);
        f.fadeOut = std::min(f.fadeOut, clip.frames - f.fadeIn);
        hasJoin |= f.crossfade > 0;
    }
    if (!hasJoin) return true;

    // Clips stay in stable editor order. Walk a temporary index in playback
    // order so resolving all joins is O(n log n) even on a dense timeline.
    std::vector<PlacedSegment *> order;
    order.reserve(clips.size());
    for (auto &clip : clips) order.push_back(&clip);
    std::sort(order.begin(), order.end(), [](auto *a, auto *b) {
        return a->layer == b->layer ? a->position < b->position : a->layer < b->layer;
    });
    int64_t incoming = 0;
    for (size_t i = 0; i < order.size(); ++i) {
        auto &left = *order[i];
        auto &duration = left.fades.crossfade;
        if (!duration) {
            incoming = 0;
            continue;
        }
        auto *right = i + 1 < order.size() ? order[i + 1] : nullptr;
        int64_t maximum = 0;
        if (right && right->layer == left.layer && left.position + left.frames == right->position &&
            (policy == FadePolicy::assign || left.crossfadePartner == right->id) && !right->fades.fadeIn) {
            left.crossfadePartner = right->id;
            // A crossfade can borrow audio from either unused source edge.
            // Saturate the sum for sources near the integer limit.
            const auto tail = left.sourceFrames - left.start - left.frames;
            const auto handles = tail + std::min(right->start, INT64_MAX - tail);
            maximum = std::min({left.frames - left.fades.fadeIn - incoming,
                                right->frames - right->fades.fadeOut, handles});
        }
        if (strict && duration > maximum) return false;
        duration = std::min(duration, maximum);
        incoming = duration;
    }
    return true;
}

// Touching ends are valid since the project and source intervals are half-open.
bool fits(const Sequence &clips, const PlacedSegment &moved) {
    if (moved.layer < 0 || moved.layer >= clips.lanes || !validRange(moved.position, moved.frames, clips.frameLimit)) return false;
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

    explicit EJCut(bool layered, Sequence initial = {}) : layered(layered) {
        history.reserve(historyLimit + 2);
        history.push_back(std::move(initial));
    }

    void beginProject(Sequence initial, uint64_t serial) {
        history.resize(1);
        initial.token = revision + 1;
        history.front() = std::move(initial);
        lastID = serial;
        cursor = 0;
        ++revision;
    }

    const Sequence &clips() const { return history[cursor]; }
    bool accepts(uint64_t requested) const { return requested == revision && revision != UINT64_MAX; }
    // Never grow a saveable project beyond its file format. Standalone C
    // callers that already supply wider IDs retain their full 64-bit domain.
    uint64_t idLimit() const { return lastID <= UINT32_MAX ? UINT32_MAX : UINT64_MAX; }

    template<class Operation>
    bool transact(uint64_t requested, Operation apply, FadePolicy policy = FadePolicy::adjust,
                  bool allowEmpty = false) {
        if (!accepts(requested)) return false;
        try {
            // A split, range edit or two-layer ripple can add at most two
            // clips. Avoid doubling the allocation retained by each undo.
            Sequence next;
            next.reserve(clips().size() + 2);
            next = clips();
            if (!apply(next) || (next.empty() && !allowEmpty) || next.size() > segmentLimit) return false;
            if (!layered && !pack(next, false)) return false;
            if (!reconcileFades(next, policy)) return false;
            // Capacity was reserved at creation, so commit cannot allocate or
            // discard a redo path on failure.
            // The first import establishes the new project's undo baseline.
            next.token = revision + 1;
            if (clips().empty() && history.size() == 1 && !allowEmpty) history.clear();
            else history.erase(history.begin() + cursor + 1, history.end());
            history.push_back(std::move(next));
            if (history.size() > historyLimit + 1) history.erase(history.begin());
            cursor = history.size() - 1;
            ++revision;
            return true;
        } catch (...) { return false; }
    }

    template<class Operation>
    bool change(uint64_t requested, uint64_t id, Operation apply, FadePolicy policy = FadePolicy::adjust) {
        return transact(requested, [&](Sequence &next) {
            auto match = std::find_if(next.begin(), next.end(), [id](const auto &c) { return c.id == id; });
            return match != next.end() && apply(next, match);
        }, policy);
    }

    // Build all fragments before committing. A failed edit cannot leak a
    // preliminary split, consume an ID or discard redo history.
    template<class Operation>
    bool changeRange(uint64_t requested, uint64_t id, int64_t offset, int64_t frames, Operation apply,
                     FadePolicy policy = FadePolicy::adjust) {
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
            if (count - 1 > idLimit() - serial || next.size() + count - 1 > segmentLimit) return false;
            for (size_t i = 0; i < count; ++i) {
                if (i != retained) parts[i].id = ++serial;
            }
            // The selected part keeps the ID. A crossfade into its original
            // leading edge now targets the unselected head instead.
            if (parts[0].id != id) {
                for (auto &peer : next) {
                    if (peer.fades.crossfade && peer.crossfadePartner == id)
                        peer.crossfadePartner = parts[0].id;
                }
            }
            *clip = parts[0];
            next.insert(clip + 1, parts.begin() + 1, parts.begin() + count);
            // Test the destination against both leftovers as well as all peers.
            return result == RangeResult::erase || fits(next, selected);
        }, policy);
        if (done) lastID = serial;
        return done;
    }
};

static EJCut *createCut(const EJSegment *clips, ptrdiff_t count, bool layered) {
    if (count < 1 || size_t(count) > segmentLimit) return nullptr;
    try {
        auto cut = std::make_unique<EJCut>(layered, Sequence(clips, clips + count));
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

EJCut *EJCutCreateEmpty(bool layered) {
    try { return new EJCut(layered); }
    catch (...) { return nullptr; }
}

bool EJCutStartEmpty(EJCut *cut, uint64_t rev) {
    if (!cut->accepts(rev)) return false;
    cut->beginProject({}, 0);
    return true;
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
    if (cut->lastID == cut->idLimit() || cut->clips().size() >= segmentLimit) return false;
    bool done = cut->change(rev, id, [=](Sequence &next, auto clip) {
        if (offset < 1 || offset >= clip->frames) return false;
        auto tail = clip->slice(offset, clip->frames - offset);
        tail.id = cut->lastID + 1;
        *clip = clip->slice(0, offset);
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
    if (!cut->layered || layer < 0 || layer >= cut->clips().lanes) return false;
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

bool EJCutRipple(EJCut *cut, uint64_t rev, uint64_t id, int64_t offset, int64_t frames, bool allLayers) {
    if (!cut->layered) return false;
    uint64_t serial = cut->lastID;
    const bool done = cut->change(rev, id, [&](Sequence &next, auto target) {
        if (!validRange(offset, frames, target->frames)) return false;
        const int32_t layer = target->layer;
        const int64_t start = target->position + offset, end = start + frames;
        // Projecting each selected layer through the same time interval
        // keeps overlapping media aligned, regardless of clip storage order.
        next.clear();
        for (const auto &clip : cut->clips()) {
            const auto stop = clip.position + clip.frames;
            if ((!allLayers && clip.layer != layer) || stop <= start) {
                next.push_back(clip);
                // A shortened incoming shot can keep its ID, but its old head
                // is now deleted material. Do not borrow it for the new join.
                if ((allLayers || clip.layer == layer) && stop == start && clip.fades.crossfade) {
                    next.back().fades.crossfade = 0;
                    next.back().crossfadePartner = 0;
                }
            } else if (clip.position >= end) {
                next.push_back(clip);
                next.back().position -= frames;
            } else {
                const bool keepHead = clip.position < start;
                if (keepHead) next.push_back(clip.slice(0, start - clip.position));
                if (stop > end) {
                    auto tail = clip.slice(end - clip.position, stop - end);
                    if (keepHead) {
                        if (serial == cut->idLimit()) return false;
                        tail.id = ++serial;
                    }
                    tail.position = start;
                    next.push_back(tail);
                }
            }
        }
        return true;
    });
    if (done) cut->lastID = serial;
    return done;
}

bool EJCutCloseGap(EJCut *cut, uint64_t rev, int32_t layer, int64_t start, int64_t frames) {
    if (!cut->layered || layer < 0 || layer >= cut->clips().lanes || !validRange(start, frames, INT64_MAX)) return false;
    return cut->transact(rev, [=](Sequence &next) {
        bool moved = false;
        for (auto &clip : next) {
            if (clip.layer != layer || clip.position + clip.frames <= start) continue;
            if (clip.position < start + frames) return false;
            clip.position -= frames;
            moved = true;
        }
        return moved;
    });
}

static bool setEdge(PlacedSegment &clip, bool leading, int64_t boundary) {
    const auto end = clip.position + clip.frames;
    if (leading) {
        if (boundary < 0 || boundary == clip.position || boundary >= end) return false;
        const auto sourceEnd = clip.start + clip.frames;
        if (end - boundary > sourceEnd) return false;
        clip.frames = end - boundary;
        clip.start = sourceEnd - clip.frames;
        clip.position = boundary;
    } else {
        if (boundary <= clip.position || boundary == end) return false;
        clip.frames = boundary - clip.position;
        if (clip.frames > clip.sourceFrames - clip.start) return false;
    }
    return true;
}

bool EJCutEdge(EJCut *cut, uint64_t rev, uint64_t id, bool leading, int64_t boundary) {
    if (!cut->layered) return false;
    return cut->change(rev, id, [=](Sequence &next, auto clip) {
        return setEdge(*clip, leading, boundary) && fits(next, *clip);
    });
}

bool EJCutRoll(EJCut *cut, uint64_t rev, uint64_t leftID, uint64_t rightID, int64_t boundary) {
    if (!cut->layered) return false;
    return cut->change(rev, leftID, [=](Sequence &next, auto left) {
        auto right = std::find_if(next.begin(), next.end(), [=](const auto &c) { return c.id == rightID; });
        // The union of the two intervals does not change. Other shots cannot
        // collide with a valid roll, even on a full layer.
        return right != next.end() && left->layer == right->layer &&
               left->position + left->frames == right->position &&
               setEdge(*left, false, boundary) && setEdge(*right, true, boundary);
    });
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
    }, FadePolicy::preserve);
}

bool EJCutRangeEffect(EJCut *cut, uint64_t rev, uint64_t id, int64_t offset, int64_t frames, int32_t effect) {
    if (!validEffect(effect)) return false;
    return cut->changeRange(rev, id, offset, frames, [=](auto &selected) {
        if (selected.effect == effect) return RangeResult::reject;
        selected.effect = effect;
        return RangeResult::keep;
    }, FadePolicy::preserve);
}

EJAudioFades EJCutFades(const EJCut *cut, ptrdiff_t index) {
    if (index < 0 || size_t(index) >= cut->clips().size()) return {};
    return cut->clips()[index].fades;
}

bool EJCutConstrainFades(EJCut *cut, uint64_t rev, ptrdiff_t index, EJAudioFades fades) {
    if (!cut->accepts(rev) || index < 0 || size_t(index) >= cut->clips().size()) return false;
    auto &clip = cut->history[cut->cursor][index];
    if (!validFades(fades, clip.frames) || fades.fadeIn > clip.fades.fadeIn ||
        fades.fadeOut > clip.fades.fadeOut || fades.crossfade > clip.fades.crossfade) return false;
    clip.fades = fades;
    if (!fades.crossfade) clip.crossfadePartner = 0;
    return true;
}

bool EJCutSetFades(EJCut *cut, uint64_t rev, uint64_t id, EJAudioFades fades) {
    if (!cut->layered || fades.fadeIn < 0 || fades.fadeOut < 0 || fades.crossfade < 0) return false;
    return cut->transact(rev, [=](Sequence &next) mutable {
        auto clip = std::find_if(next.begin(), next.end(), [=](const auto &c) { return c.id == id; });
        if (clip == next.end()) return false;
        const auto prior = clip->fades;
        // Whichever control changed owns this edge. An ordinary fade and a
        // transition may never compete to draw the same gain ramp.
        if (fades.fadeOut && fades.crossfade) {
            if (fades.fadeOut == prior.fadeOut) fades.fadeOut = 0;
            else if (fades.crossfade == prior.crossfade) fades.crossfade = 0;
            else return false;
        }
        if (!validFades(fades, clip->frames) ||
            (fades.fadeIn == prior.fadeIn && fades.fadeOut == prior.fadeOut &&
             fades.crossfade == prior.crossfade)) return false;
        for (auto &peer : next) {
            if (peer.layer != clip->layer) continue;
            if (fades.fadeIn && peer.position + peer.frames == clip->position)
                peer.fades.crossfade = 0;
            if (fades.crossfade && peer.position == clip->position + clip->frames)
                peer.fades.fadeIn = 0;
        }
        clip->fades = fades;
        return true;
    }, FadePolicy::assign);
}

bool EJCutInsert(EJCut *cut, uint64_t rev, const EJSegment *segment, int32_t effect,
                 int32_t layer, int64_t position, double unmuteGain) {
    return EJCutInsertWithFades(cut, rev, segment, effect, layer, position, unmuteGain, {});
}

bool EJCutInsertWithFades(EJCut *cut, uint64_t rev, const EJSegment *segment, int32_t effect,
                          int32_t layer, int64_t position, double unmuteGain, EJAudioFades fades) {
    if (!cut->layered || cut->lastID == cut->idLimit() || cut->clips().size() >= segmentLimit ||
        !validGain(unmuteGain) || unmuteGain == 0 ||
        fades.crossfade != 0 || !validFades(fades, segment->frames) ||
        !validEffect(effect) || !validGain(segment->gain) || segment->source < 0 ||
        !validRange(segment->start, segment->frames, segment->sourceFrames)) return false;
    auto paste = PlacedSegment(*segment);
    paste.id = cut->lastID + 1;
    paste.effect = effect;
    paste.fades = fades;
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
    std::array<std::vector<std::pair<int64_t,int64_t>>,32> rows;
    for (const auto &c : clips) {
        if (c.layer < 0 || c.layer >= clips.lanes || !validRange(c.position, c.frames, limit)) return false;
        rows[c.layer].emplace_back(c.position, c.position + c.frames);
    }
    for (auto &row : rows) {
        std::sort(row.begin(), row.end());
        for (size_t i = 1; i < row.size(); ++i) if (row[i].first < row[i-1].second) return false;
    }
    return true;
}

// Convert split portions of the same recording together. Quantizing the two
// sides of each cut independently can overlap a neighbour or replay samples.
static bool regridAudio(Sequence &clips, EJFormat format, const int64_t *lengths,
                        int64_t frameLimit) {
    const double scale = double(format.numerator) / format.denominator / 30.0;
    auto mapped = [scale](int64_t frame) -> int64_t { return std::llround(frame * scale); };
    // A moved or pasted clip need not be in playback order. Leave the actual
    // sequence in place so editor indices, IDs and source lengths stay paired.
    std::array<std::vector<size_t>, 32> rows;
    for (size_t i = 0; i < clips.size(); ++i) {
        if (clips[i].layer < 0 || clips[i].layer >= clips.lanes || lengths[i] < 1) return false;
        rows[clips[i].layer].push_back(i);
    }
    for (auto &row : rows) {
        std::sort(row.begin(), row.end(), [&](size_t a, size_t b) {
            return clips[a].position < clips[b].position;
        });
        int64_t previousEnd = -1, cursor = 0;
        for (size_t first = 0; first < row.size();) {
            size_t past = first + 1;
            while (past < row.size()) {
                const auto &a = clips[row[past - 1]], &b = clips[row[past]];
                if (a.source != b.source || a.position + a.frames != b.position ||
                    a.start + a.frames != b.start) break;
                ++past;
            }
            const auto &head = clips[row[first]], &tail = clips[row[past - 1]];
            const int64_t length = lengths[row[first]], count = int64_t(past - first);
            if (length < count) return false; // Cannot retain every edit without repeating audio.
            if (head.position != previousEnd) cursor = std::max(cursor, mapped(head.position));
            previousEnd = tail.position + tail.frames;

            // The old final frame can include padding. Only the new source
            // length tells us exactly which frame contains the last sample.
            int64_t start = mapped(head.start);
            const auto end = tail.start + tail.frames == tail.sourceFrames ? length :
                std::min(mapped(tail.start + tail.frames), length);
            // Never expand a trim to accommodate more cuts than the retained
            // audio can represent on this grid. The transaction stays atomic.
            if (end - start < count) return false;
            for (size_t i = first; i < past; ++i) {
                auto &clip = clips[row[i]];
                if (lengths[row[i]] != length) return false;
                const int64_t remaining = int64_t(past - i - 1);
                // Reserve one frame for every subsequent edit, even if two
                // nearby boundaries round to the same frame on a slower grid.
                const auto boundary = remaining == 0 ? end :
                    std::clamp(mapped(clip.start + clip.frames), start + 1, end - remaining);
                clip.sourceFrames = length;
                clip.start = start;
                clip.frames = boundary - start;
                clip.fades = {mapped(clip.fades.fadeIn), mapped(clip.fades.fadeOut),
                              mapped(clip.fades.crossfade)};
                clip.position = cursor;
                if (!validRange(cursor, clip.frames, frameLimit)) return false;
                cursor += clip.frames;
                start = boundary;
            }
            first = past;
        }
    }
    return true;
}

static bool restore(EJCut *cut, uint64_t rev, const EJPlacement *clips, ptrdiff_t count,
                    EJFormat format, int64_t frameLimit, const EJAudioFades *fades,
                    int32_t lanes = 2, bool batch = false, bool opening = true) {
    if (!cut->accepts(rev) || !cut->layered || count < (batch ? 0 : 1) ||
        (count && !clips) || frameLimit < 1 || lanes < 2 || lanes > 32 || size_t(count) > segmentLimit ||
        !validFormat(format)) return false;
    try {
        Sequence loaded;
        loaded.reserve(count);
        loaded.lanes = lanes;
        loaded.format = format;
        loaded.frameLimit = frameLimit;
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
            if (fades) item.fades = fades[i];
            serial = std::max(serial, s.id);
        }
        // Opening starts a fresh identity space. If a file exhausted the
        // serial, relocate just its highest IDs before binding transitions.
        // Leave room for at least one maximum-size batch of new clips.
        constexpr uint64_t reserveFrom = UINT32_MAX - segmentLimit + 1;
        if (opening && serial >= reserveFrom && serial <= UINT32_MAX) {
            uint64_t replacement = 0;
            serial = 0;
            for (auto &item : loaded) {
                if (item.id >= reserveFrom) {
                    do { ++replacement; } while (seen.contains(replacement));
                    item.id = replacement;
                }
                serial = std::max(serial, item.id);
            }
        }
        if (!validPositions(loaded, frameLimit) || !reconcileFades(loaded, FadePolicy::assign)) return false;
        if (!opening) {
            if (serial > UINT32_MAX || !cut->transact(rev, [&](Sequence &next) {
                next = std::move(loaded);
                return true;
            }, FadePolicy::preserve, true)) return false;
            cut->lastID = std::max(cut->lastID, serial);
        } else {
            cut->beginProject(std::move(loaded), serial);
        }
        return true;
    } catch (...) { return false; }
}

uint64_t EJCutSnapshotToken(const EJCut *cut) { return cut->clips().token; }
uint64_t EJCutSerial(const EJCut *cut) { return cut->lastID; }
uint64_t EJCutParent(const EJCut *cut, ptrdiff_t index) {
    return size_t(index) < cut->clips().size() ? cut->clips()[index].parent : 0;
}
bool EJCutHasSnapshot(const EJCut *cut, uint64_t token) {
    return std::any_of(cut->history.begin(), cut->history.end(),
                       [=](const auto &s) { return s.token == token; });
}
bool EJCutPublish(EJCut *cut, uint64_t rev, const EJPlacement *clips, ptrdiff_t count,
                  EJFormat format, int64_t frameLimit, const EJAudioFades *fades,
                  int32_t lanes, bool opening) {
    return restore(cut, rev, clips, count, format, frameLimit, fades, lanes, true, opening);
}

bool EJCutRestore(EJCut *cut, uint64_t rev, const EJPlacement *clips, ptrdiff_t count,
                  EJFormat format, int64_t frameLimit) {
    return restore(cut, rev, clips, count, format, frameLimit, nullptr);
}

bool EJCutRestoreWithFades(EJCut *cut, uint64_t rev, const EJPlacement *clips, ptrdiff_t count,
                           EJFormat format, int64_t frameLimit, const EJAudioFades *fades) {
    return restore(cut, rev, clips, count, format, frameLimit, fades);
}

bool EJCutImport(EJCut *cut, uint64_t rev, const EJImport *items,
                 ptrdiff_t count, bool replace, int64_t frameLimit, EJFormat format,
                 const int64_t *rescaledLengths, ptrdiff_t rescaledCount) {
    if (!validFormat(format)) return false;
    if (!cut->layered || count < 1 || size_t(count) > segmentLimit ||
        uint64_t(count) > cut->idLimit() - cut->lastID || frameLimit < 1) return false;
    uint64_t serial = cut->lastID;
    const bool done = cut->transact(rev, [&](Sequence &next) {
        if (replace) next.clear();
        // If the project began as audio-only, map both endpoints of every
        // existing interval onto the first video's clock in the same undo step.
        if (!next.empty() && !next.format.width && format.width) {
            if (!rescaledLengths || size_t(rescaledCount) != next.size()) return false;
            if (!regridAudio(next, format, rescaledLengths, frameLimit)) return false;
        }
        next.format = format;
        next.frameLimit = frameLimit;
        if (next.size() + size_t(count) > segmentLimit) return false;
        next.reserve(next.size() + size_t(count));
        int64_t end[32] = {};
        for (const auto &c : next) end[c.layer] = std::max(end[c.layer], c.position + c.frames);
        for (ptrdiff_t i = 0; i < count; ++i) {
            const auto &item = items[i];
            if (item.source < 0 || item.layer < 0 || item.layer >= next.lanes ||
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
