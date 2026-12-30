#pragma once
#include <algorithm>
#include <map>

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

// How long the watcher leaves a form to its own area, which starts it with the host project's
// methods, on the form's first idle moment. Both starting one form replaced the first session with
// a second. An area that has not started by then, as one a subform owns, never will.
struct AXBAreaFirst {
    static constexpr double kHeadStart = 1, kForget = 10;
    std::map<long, double> asked;

    // Whether to leave this window for now. The head start begins as the form first answers, not
    // when it was asked: a form that loads slowly answers late. A window asked about again much
    // later may show another form, even if the last one never started.
    bool wait(long window, double now) {
        for (auto it = asked.begin(); it != asked.end();) it = now - it->second > kForget ? asked.erase(it) : std::next(it);
        return now - asked.emplace(window, now).first->second < kHeadStart;
    }
    // A session opened. The next form shown in this window gets a head start of its own.
    void started(long window) { asked.erase(window); }
};
