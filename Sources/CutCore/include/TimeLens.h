#ifndef EDIJOON_TIMELENS_H
#define EDIJOON_TIMELENS_H

#include <stdbool.h>
#include <stddef.h>

#ifdef __cplusplus
extern "C" {
#endif

// Positions and width are in display points. The lens fixes 0, focus and width.
double EJTimeMap(double x, double width, double focus, double strength, ptrdiff_t profile,
                 bool inverse);

// All frame positions are local to the clip. Current may precede or follow it.
ptrdiff_t EJTimeSampleCount(ptrdiff_t frames, double width, double minimum);
void EJTimeSamples(ptrdiff_t frames, ptrdiff_t current, const ptrdiff_t * _Nullable keys,
                   ptrdiff_t keyCount, ptrdiff_t * _Nonnull output, ptrdiff_t count);

// Offset is a fraction of the entire sequence. Anchor and drag are fractions
// of the viewport. A positive drag moves the content towards the right.
typedef struct {
    double zoom;
    double offset;
} EJTimeWindow;
EJTimeWindow EJTimeMagnify(EJTimeWindow window, double factor, double anchor);
EJTimeWindow EJTimePan(EJTimeWindow window, double drag);

#ifdef __cplusplus
}
#endif
#endif
