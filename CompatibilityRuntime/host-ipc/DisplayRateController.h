#ifndef G0_DISPLAY_RATE_CONTROLLER_H
#define G0_DISPLAY_RATE_CONTROLLER_H
#include <math.h>
static inline int g0RefreshCompatible(double interval,double refresh) {
    if(!isfinite(interval)||!isfinite(refresh)||interval<=0||refresh<=0)return 0;
    double count=round(interval/refresh);
    return count>=1&&count<=6&&fabs(interval-count*refresh)<=.0011;
}
// Phase-only correction, corresponding to a bounded varispeed adjustment.
// Positive error means the media deadline is late relative to the refresh.
static inline double g0ClockRate(double error) {
    if(!isfinite(error)||fabs(error)<=.0008)return 1;
    return 1+fmax(-.003,fmin(.003,error/2.5));
}
#endif
