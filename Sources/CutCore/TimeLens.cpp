#include "TimeLens.h"
#include <algorithm>
#include <cmath>
#include <numeric>

namespace {
// Each primitive integrates a positive density and maps [0,1] onto [0,1].
// Mixing it with the linear scale reserves room even at the most distant edge.
double curve(double t, ptrdiff_t profile) {
    switch (profile) {
        case 1: return std::erf(4.7 * t) / std::erf(4.7);
        case 2: return 7.5 * t / (1.0 + 6.5 * t);
        case 3:
        case 7: {
            // A nearly constant scale at the center, with a rounded shoulder.
            const bool flat = profile == 7;
            const double a = flat ? 5.6 : 4.2;
            auto root = [flat](double x) {
                double power = (x * x) * (x * x);
                if (flat) power *= power;
                const double r = std::sqrt(std::sqrt(1.0 + power));
                return flat ? std::sqrt(r) : r;
            };
            return t * root(a) / root(a * t);
        }
        case 4: return t * std::sqrt(17.0 / (1.0 + 16.0 * t * t));
        case 5: return std::tanh(6.4 * t) / std::tanh(6.4);
        case 6: return std::expm1(-5.4 * t) / std::expm1(-5.4);
        case 8: return t * (2.0 - t) * (1.0 + (1.0 - t) * (1.0 - t));
        default: return std::atan(7.0 * t) / std::atan(7.0);
    }
}

EJTimeWindow clamped(EJTimeWindow w) {
    w.zoom = std::isfinite(w.zoom) ? std::clamp(w.zoom, 1.0, 48.0) : 1.0;
    w.offset = std::clamp(std::isnan(w.offset) ? 0.0 : w.offset, 0.0, 1.0 - 1.0 / w.zoom);
    return w;
}
} // namespace

double EJTimeMap(double x, double width, double focus, double strength, ptrdiff_t profile,
                 bool inverse) {
    if (!std::isfinite(x)) return 0;
    if (!std::isfinite(width) || x <= 0 || x >= width || !std::isfinite(focus) ||
        !std::isfinite(strength) || strength <= 0) return x;
    focus = std::clamp(focus, 0.0, width);
    if (x == focus) return focus;
    // Normalize each side independently. The two slopes at the hairline agree
    // even when the pointer is one pixel away from an edge.
    const double span = x < focus ? -focus : width - focus;
    const double target = (x - focus) / span;
    constexpr double weights[] = {0.68, 0.66, 0.61, 0.69, 0.70, 0.62, 0.57, 0.73, 0.68};
    if (profile < 0 || profile > 8) profile = 0;
    const double amount = weights[profile] * std::min(strength, 1.0);
    auto forward = [=](double t) { return std::lerp(t, curve(t, profile), amount); };
    if (!inverse) return focus + span * forward(target);
    // The derivative stays positive. Bisection is stable at flat shoulders.
    double low = 0, high = 1;
    for (int i = 0; i < 48; ++i) {
        const double mid = std::midpoint(low, high);
        if (forward(mid) < target) low = mid;
        else high = mid;
    }
    return focus + span * std::midpoint(low, high);
}

ptrdiff_t EJTimeSampleCount(ptrdiff_t frames, double width, double minimum) {
    if (frames <= 0 || !std::isfinite(width) || width <= 0 ||
        !std::isfinite(minimum) || minimum <= 0) return 0;
    // Keep allocation bounded if a view is given a pathological layout size.
    const auto cells = static_cast<ptrdiff_t>(std::clamp(width / minimum, 1.0, 4096.0));
    return std::min(frames, cells);
}

void EJTimeSamples(ptrdiff_t frames, ptrdiff_t current, const ptrdiff_t *keys, ptrdiff_t keyCount,
                   ptrdiff_t *output, ptrdiff_t count) {
    if (count <= 0 || frames <= 0) return;
    count = std::min(count, frames);
    const ptrdiff_t last = frames - 1;
    if (count == 1) {
        output[0] = current <= last / 2 ? 0 : last;
        return;
    }
    output[0] = 0;
    output[1] = last;
    ptrdiff_t filled = 2;
    if (keys) {
        for (ptrdiff_t i = 0; i < keyCount && filled < count; ++i) {
            const auto key = keys[i];
            if (key <= 0 || key >= last) continue;
            auto slot = std::lower_bound(output, output + filled, key);
            if (*slot == key) continue;
            std::move_backward(slot, output + filled, output + filled + 1);
            *slot = key;
            ++filled;
        }
    }
    // Repeatedly bisect the largest gap. Samples already visible never disappear
    // as the user zooms in. Equal gaps resolve to the earlier one.
    while (filled < count) {
        ptrdiff_t split = 1;
        for (ptrdiff_t i = 2; i < filled; ++i) {
            if (output[i] - output[i-1] > output[split] - output[split-1]) split = i;
        }
        const auto frame = std::midpoint(output[split], output[split-1]);
        std::move_backward(output + split, output + filled, output + filled + 1);
        output[split] = frame;
        ++filled;
    }
}

EJTimeWindow EJTimeMagnify(EJTimeWindow w, double factor, double anchor) {
    w = clamped(w);
    if (!std::isfinite(factor) || factor <= 0 || !std::isfinite(anchor)) return w;
    const double zoom = std::clamp(w.zoom * factor, 1.0, 48.0);
    const double offset = w.offset + std::clamp(anchor, 0.0, 1.0) * (1.0 / w.zoom - 1.0 / zoom);
    return clamped({zoom, offset});
}

EJTimeWindow EJTimePan(EJTimeWindow w, double drag) {
    w = clamped(w);
    if (std::isfinite(drag)) w.offset -= drag / w.zoom;
    return clamped(w);
}
