#pragma once
#include <algorithm>

// When to ask 4D again to describe a window that has no session.
//
// A window is asked a few times and then left, as one that is not a form never attaches. A form
// whose session ends within seconds is failing, and each restart runs its description again, on
// the user's time: from the third in a row, such restarts pause, twice as long each time, up to a
// minute. After a session that lasted, as before 4D shows another form in the same window, the
// next starts at once.
struct AXBWatchRetry {
    static constexpr int kProbes = 6;
    static constexpr double kLasting = 1.5, kLongestPause = 60;
    int probes = 0, failures = 0;
    double attachedAt = 0, notBefore = 0;

    void sawSession(double now) {
        if (!attachedAt) attachedAt = now;
        probes = 0;
    }
    // Whether to ask now. Call on each pass that finds the window without a session.
    bool shouldAsk(double now) {
        if (attachedAt) {
            failures = now - attachedAt < kLasting ? failures + 1 : 0;
            notBefore = failures > 2 ? now + std::min(kLongestPause, double(1 << std::min(failures - 3, 6))) : 0;
            attachedAt = 0;
        }
        if (now < notBefore || probes >= kProbes) return false;
        probes++;
        return true;
    }
    // The window came forward or was drawn: ask again, but never cut a failing form's pause short.
    void renew() { probes = 0; }
};
