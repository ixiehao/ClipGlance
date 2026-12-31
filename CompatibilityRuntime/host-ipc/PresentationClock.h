#ifndef G0_PRESENTATION_CLOCK_H
#define G0_PRESENTATION_CLOCK_H
#include <math.h>

// The display-link phase refers to a refresh boundary in the host clock.
// Receipt error is folded into that same refresh interval; a late frame
// must not move the media clock or teach the estimator a whole-frame delay.
static inline double g0PhaseCorrection(double previous, double actual, double phase, double period) {
    if (!isfinite(previous) || !isfinite(actual) || !isfinite(phase) ||
        !isfinite(period) || period <= 0 || actual <= 0 || phase <= 0) return previous;
    double sample = remainder(actual - phase, period);
    double delta = remainder(sample - previous, period);
    double limit = period * .18;
    delta = fmax(-limit, fmin(limit, delta));
    return remainder(previous + .15 * delta, period);
}

static inline double g0NearestRefresh(double desired, double phase, double period, double correction) {
    if (!isfinite(desired) || !isfinite(phase) || !isfinite(period) ||
        !isfinite(correction) || period <= 0 || phase <= 0) return NAN;
    double anchor = phase + correction;
    return anchor + round((desired - anchor) / period) * period;
}

// Present slightly before the intended vblank. The GPU/WindowServer
// can queue the completed buffer and promote it on the intended refresh.
static inline double g0SubmissionTime(double refresh, double period) {
    return refresh - period * .47;
}
#endif
