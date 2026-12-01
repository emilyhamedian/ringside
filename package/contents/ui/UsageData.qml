// SPDX-FileCopyrightText: 2026 Emily Hamedian <me@emily.dev>
// SPDX-License-Identifier: GPL-3.0-or-later

pragma ComponentBehavior: Bound
import QtQuick
import org.kde.plasma.plasma5support as P5Support
import "code/items.js" as Items
import "code/credits.js" as Credits
import "code/drain.js" as Drain
import "code/limits.js" as Limits
import "code/log.js" as Log
import "code/report.js" as Report
import "code/reset.js" as Reset
import "code/shell.js" as Shell

// The Claude, Codex, Kimi and OpenCode Go readings, from
// contents/code/usage.py run on a timer.
// Only the ids in `providers` are polled; with none, the helper never runs.
//
// A provider that answered or is signed out takes the new entry. One that
// failed keeps its last reading with lastError, lastErrorAt, reason, host
// and retryAt set (see usage.py), which greys its item and then strikes it
// through. Until its first report a polled provider is loading, and shows
// as waiting; if that first check fails it gets an entry with the failure
// and no readings, so its item stays, struck. A provider stored as signed
// out skips the loading look, and like one that is never answered stays
// hidden, the settings page saying why from usageStatus.
//
// It also drives the opt-in session starter: the helper reports the starter
// of each provider that has one (Kimi and OpenCode Go don't) in every
// report, with the windows its plan lets Ringside start and those the user
// switched on, and the widget runs the helper with --start when one is due
// and with --starter-set, the provider's whole set of windows, when one of
// its switches is turned.
//
// Each run's report carries the helper's lines for the journal, which go
// there under ringside.usage, as does a helper run that gave no report.
//
// A window that started over early tells of it in its popup for a day, or
// until the popup that showed it closes (see earlyReset()).
Item {
    id: usage

    // Plasmoid.configuration, or an object with the keys usageRefreshMinutes,
    // claudeInnerLimit, codexInnerLimit, knownLimits, usageStatus and
    // seenResets, and optionally claudeProgram, codexProgram and
    // opencodeProgram.
    required property var config
    // Ids to poll, e.g. ["claude", "codex"].
    property var providers: []
    // The helper. A test seam.
    property string helperPath: Shell.path(Qt.resolvedUrl("../code/usage.py"))
    // The merged entry per polled id, in the helper's shape (see usage.py).
    property var entries: ({})
    // Credit reports stay independent of the weekly reading kept on failure.
    property var credits: ({})
    readonly property bool showCredits: config.showCredits === true
    // Per id, what the last check that reported on it found draining since
    // the check before (see code/drain.js).
    property var drains: ({})
    // Why the helper itself gave no report; empty once one arrives.
    property string helperError: ""
    // Bound to a bool, so they notify only when they flip, not on every poll.
    readonly property bool claudePresent: present("claude")
    readonly property bool codexPresent: present("codex")
    readonly property bool kimiPresent: present("kimi")
    readonly property bool opencodePresent: present("opencode")
    readonly property bool antigravityPresent: present("antigravity")
    // Minutes between checks.
    readonly property int refreshMinutes: config.usageRefreshMinutes
    // A check is running, and when the timer's current interval started:
    // its last tick, or a change of interval, which starts it over. In
    // whole epoch seconds, as every time here.
    property bool checking: false
    property real lastRun: NaN

    // Known ids only, in a fixed order: the helper rejects an unknown one.
    readonly property var ids: Items.USAGE.filter(id => Array.from(usage.providers).includes(id))
    // Split by sh quoting rules, whether KProcess starts python3 itself or
    // hands the line to sh, so the install path and each chosen program are
    // quoted (see code/shell.js). -B keeps Python from writing bytecode into
    // the package.
    readonly property string command: helperCommand(ids, "")
    // The claude, codex, opencode and agy programs chosen in the settings; empty
    // finds them. Every run passes them, so choosing one checks it at once.
    readonly property var programs: ({ claude: String(config.claudeProgram ?? ""), codex: String(config.codexProgram ?? ""),
                                       opencode: String(config.opencodeProgram ?? ""),
                                       antigravity: String(config.antigravityProgram ?? "") })
    readonly property var proxySettings: ({
        url: String(config.proxyUrl ?? "").trim(),
        keyFile: String(config.proxyKeyFile ?? "").trim(),
        kimiRegion: String(config.proxyKimiRegion || "auto"),
        direct: Limits.POOL_PROVIDERS.filter(id => config[id + "UsageSource"] === "direct")
    })
    property int routeRevision: 0
    property var runRevisions: ({})
    property var lastProxySettings: null
    property bool waitingForOldPoll: false
    readonly property var innerChoices: ({ claude: config.claudeInnerLimit, codex: config.codexInnerLimit,
                                           antigravity: config.antigravityInnerLimit })
    // The last poll's status per id, as the settings page reads it.
    property var statuses: ({})
    // The polled ids with a report, or a failure of a helper run that
    // polled them, since the widget started or they were turned on.
    property var answered: []
    // Each provider's off is pending, running, or waiting to retry a failed write.
    property var starterDisablePending: ({})
    property var starterDisableRunning: ({})
    property var starterDisableRetryAt: ({})
    property var starterDisableRuns: ({})
    // The session starter per id, as the last report gave it.
    property var starters: ({})
    // The windows a provider's starter can work toward, in the order the
    // helper writes them.
    readonly property var windowOrder: ["session", "week"]
    // What a provider's plan is taken to allow before any report says:
    // Claude's week and OpenCode Go's week and month run on set schedules,
    // so only a session can be started; Codex's and Antigravity's weeks
    // start with a message, as their sessions do.
    readonly property var assumedWindows: ({ claude: ["session"], codex: ["session", "week"], opencode: ["session"],
                                             antigravity: ["session", "week"] })
    // The switch positions asked for and not yet reported back, per id, as
    // the set of windows written: "session,week", or "" for none.
    property var starterWanted: ({})
    // A same-valued request made after an earlier one is a new request: the
    // earlier command's completion must not settle it.
    property int starterGeneration: 0
    property var starterWantedGeneration: ({})
    property var starterWrites: ({})
    // Per id, the --start runs in a row that gave no report or left the
    // starter due: { count, at, retryAt, error, state }, state being the
    // starter's when it failed. Kept while reports show the starter on and
    // due, or in that state with next no later than the retry.
    property var startFailures: ({})
    // Per id, the switch change that didn't take: { on, error }, on being
    // the windows asked for. Shown until a switch is turned again or the
    // report shows them as asked.
    property var switchFailures: ({})
    // The helper's own failure last written to the journal, so a failure
    // that repeats on every check is written once, and its end once.
    property string helperTrouble: ""
    // The popup open now, from Monitor.openPopup, and the one open before,
    // so an early reset it told of counts as seen once it closes.
    property string openPopup: ""
    property string lastPopup: ""
    // When something else this widget asks of the internet last answered, in
    // epoch seconds, or NaN: Monitor gives the public address check's.
    property real answeredAt: NaN
    // The ids the next check asks the helper to try again despite its hold
    // (see checkNow()), taken by refresh().
    property var retryIds: []

    LoggingCategory {
        id: journal
        name: "ringside.usage"
        defaultLogLevel: LoggingCategory.Info
    }

    // Windows that just started over (see code/reset.js), sent before
    // `entries` changes so a ring can play the reset from its old reading.
    signal resetsDetected(var events)

    function starterEnabled(id) {
        return config[id + "SessionStarter"] === true;
    }

    // The windows the provider's plan lets Ringside start, as last reported
    // (merge() keeps them across a report that can't tell), or as stored
    // for the settings page, or else as assumed.
    function knownWindows(id) {
        const reported = starters[id]?.windows;
        if (reported) {
            return Array.from(reported);
        }
        try {
            const stored = JSON.parse(config.usageStatus || "{}")[id]?.windows;
            return stored ? Array.from(stored) : null;
        } catch (err) {
            return null;
        }
    }

    function startable(id) {
        return knownWindows(id) ?? Array.from(assumedWindows[id] ?? []);
    }

    // A reported starter's switched-on windows, as --starter-set writes them.
    function onText(s) {
        return Array.from(s?.on ?? []).join(",");
    }

    function entry(id) {
        return entries[id] ?? null;
    }

    function starterPaused(id) {
        const e = entry(id);
        return Limits.pooled(e) || starters[id]?.reason === "proxy-source"
            || (!e && Limits.POOL_PROVIDERS.includes(id) && !proxySettings.direct.includes(id)
                && (proxySettings.url !== "" || proxySettings.keyFile !== ""));
    }

    function credit(id) {
        return showCredits && ids.includes(id) && !Limits.pooled(entry(id)) ? credits[id] ?? null : null;
    }

    function creditUsed(id, nowMs) {
        const e = entry(id);
        return ids.includes(id) && !Limits.pooled(e) && Credits.used(e, credits[id], refreshMinutes, nowMs);
    }

    // Whether the weekly percentage ("weekly") or the credit balance
    // ("credit") drained between the last two checks, which is when the ring
    // pulses. A failed check shows nothing draining.
    function draining(id, kind, nowMs) {
        return ids.includes(id) && !Limits.pooled(entry(id)) && !degraded(id)
            && Drain.active(drains[id], kind, refreshMinutes, nowMs / 1000);
    }

    // The time in whole epoch seconds, as the helper gives its times.
    function nowSeconds() {
        return Math.floor(Date.now() / 1000);
    }

    // What a helper run is for, read from the end of its command (see
    // helperCommand()): the switches it sets, as { id, on }, on being the
    // windows written ("" for off), or null;
    function starterSet(source) {
        const set = / --starter-set (\w+)=([\w,]+)$/.exec(source);
        return set ? { id: set[1], on: set[2] === "off" ? "" : set[2] } : null;
    }

    // the ids a check polls, none for any other run;
    function polledIds(source) {
        return / --providers ([\w,]+)$/.exec(source)?.[1].split(",") ?? [];
    }

    // and the ids a --start runs for, none for any other run.
    function startedIds(source) {
        return / --providers ([\w,]+) --start$/.exec(source)?.[1].split(",") ?? [];
    }

    // The chosen programs, first-check and retried ids come before
    // --providers, so the patterns that read a run's ids and mode from its
    // end stay fixed.
    function helperCommand(providerIds, args, initialIds = [], retriedIds = []) {
        const proxy = proxySettings;
        return providerIds.length > 0
            ? "python3 -B " + Shell.quoted(helperPath)
              + providerIds.filter(id => programs[id]).map(id => " --program " + Shell.quoted(id + "=" + programs[id]))
                           .join("")
              + (providerIds.some(id => Limits.POOL_PROVIDERS.includes(id) && !proxy.direct.includes(id)) ? " --proxy-auto" : "")
              + (proxy.url ? " --proxy-url " + Shell.quoted(proxy.url) : "")
              + (proxy.keyFile ? " --proxy-key-file " + Shell.quoted(proxy.keyFile) : "")
              + (proxy.direct.length ? " --direct-providers " + proxy.direct.join(",") : "")
              + (proxy.kimiRegion !== "auto" ? " --proxy-kimi-region " + Shell.quoted(proxy.kimiRegion) : "")
              + (args === "" && initialIds.length > 0 ? " --initial-providers " + initialIds.join(",") : "")
              + (args === "" && retriedIds.length > 0 ? " --retry-providers " + retriedIds.join(",") : "")
              + (args === "" ? " --credits-providers " + providerIds.join(",") : "")
              + " --providers " + providerIds.join(",") + args : "";
    }

    function launch(source) {
        runRevisions = Object.assign({}, runRevisions, { [source]: routeRevision });
        runner.connectSource(source);
    }

    // As reported; after a switch change the helper couldn't write, "failed"
    // with reason "switch" and its error; after a --start that failed or
    // left the starter due, "failed" with reason "helper", the error, and
    // next at the retry.
    function starter(id) {
        const s = starters[id] ?? null;
        if (starterPaused(id)) {
            return Object.assign({}, s, { state: "paused", reason: "proxy-source", next: null });
        }
        const w = switchFailures[id];
        const f = startFailures[id];
        return s && w && onText(s) !== w.on ? Object.assign({}, s, { state: "failed", reason: "switch", error: w.error })
             : s && f ? Object.assign({}, s, { state: "failed", reason: "helper", at: f.at, next: f.retryAt, error: f.error })
             : s;
    }

    // The windows switched on: as asked while the helper writes them, then
    // as reported, so a change that didn't stick snaps back.
    function starterWindows(id) {
        const wanted = starterWanted[id];
        return wanted !== undefined ? wanted.split(",").filter(w => w !== "") : Array.from(starter(id)?.on ?? []);
    }

    // Where one window's switch stands.
    function starterOn(id, window) {
        return starterWindows(id).includes(window);
    }

    // Turning one switch writes the provider's whole set, in order, of the
    // windows its plan can start, so a window the plan no longer has goes
    // with the next change.
    function setStarter(id, window, on) {
        const can = startable(id);
        if (!ids.includes(id) || starterPaused(id) || on && (!starterEnabled(id) || !can.includes(window))) {
            return;
        }
        const set = windowOrder.filter(w => can.includes(w) && (w === window ? on : starterOn(id, w))).join(",");
        starterGeneration += 1;
        starterWanted = Object.assign({}, starterWanted, { [id]: set });
        starterWantedGeneration = Object.assign({}, starterWantedGeneration, { [id]: starterGeneration });
        if (switchFailures[id]) {
            const failures = Object.assign({}, switchFailures);
            delete failures[id];
            switchFailures = failures;
        }
        writeStarter();
    }

    // Each provider's setting is a kill switch, not just a hidden control.
    // Wait for any earlier switch write, then turn that provider off, even
    // when this widget hides it. A new opt-in runs only once the off succeeds.
    function requestDisable(id) {
        if (!starterEnabled(id)) {
            starterDisablePending = Object.assign({}, starterDisablePending, { [id]: true });
            const wanted = Object.assign({}, starterWanted);
            delete wanted[id];
            starterWanted = wanted;
        }
        disableStarters(id);
    }

    function disableStarters(id) {
        if (starterDisablePending[id] !== true || starterDisableRunning[id] === true
                || nowSeconds() < (starterDisableRetryAt[id] ?? 0)
                || runner.connectedSources.some(s => starterSet(s) !== null)) {
            return;
        }
        starterDisablePending = Object.assign({}, starterDisablePending, { [id]: false });
        starterDisableRunning = Object.assign({}, starterDisableRunning, { [id]: true });
        const switchOnly = !ids.includes(id) || starterPaused(id);
        const source = helperCommand([id], (switchOnly ? " --starter-switch-only" : "") + " --starter-set " + id + "=off");
        starterDisableRuns = Object.assign({}, starterDisableRuns, { [source]: id });
        launch(source);
    }

    function starterDisableRun(source) {
        return starterDisableRuns[source] ?? null;
    }

    function starterDisableFailed(id, error) {
        starterDisablePending = Object.assign({}, starterDisablePending, { [id]: true });
        starterDisableRetryAt = Object.assign({}, starterDisableRetryAt, { [id]: nowSeconds() + 300 });
        switchRefused(id, "", error);
    }

    function starterDisableSucceeded(id) {
        starterDisablePending = Object.assign({}, starterDisablePending, { [id]: false });
        starterDisableRetryAt = Object.assign({}, starterDisableRetryAt, { [id]: 0 });
        const failures = Object.assign({}, switchFailures);
        delete failures[id];
        switchFailures = failures;
    }

    // One --starter-set at a time, so a quick on and off land in order. An
    // off or retry for one provider never blocks an opt-in for the other.
    function writeStarter() {
        const id = Object.keys(starterWanted).find(id => {
            const e = entry(id);
            const directReady = !starterPaused(id) && (routeRevision === 0 || e?.status === "ok" && e.lastError === undefined);
            return starterEnabled(id) && (starterWanted[id] === "" || directReady)
                && starterDisablePending[id] !== true && starterDisableRunning[id] !== true;
        });
        if (id === undefined) {
            Items.USAGE.forEach(id => {
                if (starterDisablePending[id] === true) {
                    disableStarters(id);
                }
            });
            return;
        }
        if (!runner.connectedSources.some(s => starterSet(s) !== null)) {
            const switchOnly = starterWanted[id] === "" && (!entry(id) || starterPaused(id));
            const args = (switchOnly ? " --starter-switch-only" : "") + " --starter-set " + id + "=" + (starterWanted[id] || "off");
            const source = helperCommand(switchOnly ? [id] : ids, args);
            starterWrites = Object.assign({}, starterWrites, { [source]: starterWantedGeneration[id] });
            launch(source);
        }
    }

    // Runs --start for the providers whose starter is due and whose switch
    // is on as the user last set it, never while one already runs (a send
    // can take minutes, and the helper holds its lock throughout) and never
    // while a switch change is being written, so a start the user just
    // turned off can't race the change. A change that lands calls this again.
    // A switch turned off while a --start runs is the helper's to catch: it
    // reads the switch again just before it sends.
    function startDue() {
        const busy = runner.connectedSources.some(s => startedIds(s).length > 0 || starterSet(s) !== null);
        const now = nowSeconds();
        // A switch the user turned off and the helper couldn't write starts
        // nothing either, until it is turned again.
        const due = ids.filter(id => {
            const s = starter(id);
            return starterEnabled(id) && !starterPaused(id) && starterWanted[id] === undefined && starterWindows(id).length > 0
                && s?.reason !== "switch" && Number.isFinite(s?.next) && s.next <= now;
        });
        if (due.length > 0 && !busy) {
            launch(helperCommand(due, " --start"));
        }
    }

    // A --start that gave no report retries after 5 minutes, doubling up to
    // the 5-hour session window, rather than on every tick: the failure may
    // repeat, and a helper that dies after sending would send again. The
    // readings it left untouched keep no failure.
    function startFailed(failedIds, error) {
        const now = nowSeconds();
        const failures = Object.assign({}, startFailures);
        failedIds.forEach(id => {
            const count = (failures[id]?.count ?? 0) + 1;
            failures[id] = { count: count, at: now, retryAt: now + Math.min(300 * 2 ** (count - 1), 5 * 3600), error: error,
                             state: starters[id]?.state ?? null };
        });
        startFailures = failures;
    }

    // A --start that reported but left a starter due, or didn't report it,
    // would run again on every tick, so it backs off as a failed one does,
    // with what the helper said on stderr as the error.
    function startLeftDue(started, error) {
        const now = nowSeconds();
        const due = started.filter(id => {
            const s = starters[id];
            return s?.enabled === true && Number.isFinite(s.next) && s.next <= now;
        });
        if (due.length > 0) {
            startFailed(due, error);
        }
    }

    function switchRefused(id, on, error) {
        switchFailures = Object.assign({}, switchFailures, { [id]: { on: on, error: error } });
    }

    // Polled, with no report yet, and not signed out when last stored.
    function loading(id) {
        if (!ids.includes(id) || answered.includes(id)) {
            return false;
        }
        try {
            return !proxySettings.direct.includes(id) && Limits.POOL_PROVIDERS.includes(id)
                && (proxySettings.url !== "" || proxySettings.keyFile !== "")
                || JSON.parse(config.usageStatus || "{}")[id]?.status !== "signed_out";
        } catch (err) {
            return true;
        }
    }

    function present(id) {
        const e = entry(id);
        return loading(id) || e !== null && e.status !== "signed_out";
    }

    function degraded(id) {
        const e = entry(id);
        return e !== null && e.lastError !== undefined;
    }

    // A failed check keeps the last reading, in grey, while it is under two
    // check intervals old and its week runs; after that the item is struck
    // through, and shows no reading until a check succeeds.
    function struck(id, nowMs) {
        const e = entry(id);
        const now = nowMs / 1000;
        let reset = Limits.pooled(e) ? Limits.nextReset(e.weekly, nowMs) : e?.weekly?.resetsAt;
        if (id === "antigravity" && !e?.weekly) {
            const windows = [e?.session, ...Array.from(e?.scoped ?? []), ...Array.from(e?.extraSessions ?? [])];
            reset = Math.max(...windows.map(window => window?.resetsAt ?? 0));
        }
        return degraded(id) && !(reset > now && now - e.fetchedAt < 2 * refreshMinutes * 60);
    }

    // The window whose early reset the popup tells of (see code/reset.js),
    // beside a reading from a check that worked, or null.
    function earlyReset(id, nowMs) {
        const e = entry(id);
        return degraded(id) || Limits.pooled(e) ? null : Reset.notice(e, seenResets()[id] ?? 0, nowMs / 1000);
    }

    function seenResets() {
        try {
            return JSON.parse(config.seenResets || "{}") ?? {};
        } catch (err) {
            return {};
        }
    }

    // A popup that closes with an early reset in it has shown it.
    function markSeen(id) {
        if (earlyReset(id, Date.now()) !== null) {
            config.seenResets = JSON.stringify(Object.assign(seenResets(), { [id]: Reset.newest(entry(id)) }));
        }
    }

    // The limit drawn inside the weekly ring, or null.
    function inner(id) {
        const e = entry(id);
        return e ? Limits.pick(e.scoped, config[id + "InnerLimit"], id === "claude" && Limits.pooled(e)) : null;
    }

    function refresh() {
        // Snapshot the first-check ids for this run. Answering changes no
        // command binding, so its report doesn't trigger another check.
        const source = helperCommand(ids, "", ids.filter(id => !answered.includes(id)),
                                     ids.filter(id => retryIds.includes(id)));
        if (source === "") {
            return;
        }
        if (runner.connectedSources.includes(source)) {
            waitingForOldPoll = runRevisions[source] !== routeRevision;
        } else {
            retryIds = [];
            waitingForOldPoll = false;
            // Set first: a source the engine still holds answers at once.
            checking = true;
            launch(source);
        }
    }

    function updateRoutes() {
        const before = lastProxySettings;
        const after = proxySettings;
        lastProxySettings = after;
        if (before === null) {
            return;
        }
        const changed = Limits.POOL_PROVIDERS.filter(id => {
            const wasDirect = before.direct.includes(id);
            const isDirect = after.direct.includes(id);
            return wasDirect !== isDirect || !isDirect && (before.url !== after.url || before.keyFile !== after.keyFile
                || id === "kimi" && before.kimiRegion !== after.kimiRegion);
        });
        if (changed.length === 0) {
            return;
        }
        ++routeRevision;
        for (const name of ["entries", "credits", "drains", "starters", "startFailures", "statuses"]) {
            const kept = Object.assign({}, usage[name]);
            changed.forEach(id => { delete kept[id]; });
            usage[name] = kept;
        }
        answered = answered.filter(id => !changed.includes(id));
        writeStatus();
        Qt.callLater(refresh);
        Qt.callLater(writeStarter);
    }

    // When the timer next runs the helper for a provider whose check
    // failed: the first tick once the helper's hold on it is over, since
    // the ticks before that only replay the failure. A hold set by the
    // check a tick ran ends a moment after the tick one hold later, and
    // counts as over by then. In epoch seconds.
    function nextCheck(id) {
        const e = entry(id);
        const step = refreshMinutes * 60;
        const hold = e && Number.isFinite(e.retryAt) ? e.retryAt : lastRun + step;
        return lastRun + Math.max(1, Math.ceil((hold - lastRun - 10) / step)) * step;
    }

    // Whether a check that failed for want of a connection, reaching no
    // server or getting no answer in time, has seen the internet answer
    // since: the other provider's check read, or the public address was
    // found, after it failed, and that source's newest word is still a
    // success. A retry that fails again is newer than both, so each retry
    // waits for the internet to answer once more.
    function backOnline(id) {
        const e = entry(id);
        if (e === null || e.lastError === undefined || !["offline", "timeout"].includes(e.reason)) {
            return false;
        }
        return answeredAt > e.lastErrorAt || Object.keys(entries).some(other => {
            const o = other !== id ? entry(other) : null;
            return o !== null && o.status === "ok" && o.lastError === undefined && o.fetchedAt > e.lastErrorAt;
        });
    }

    // Whether a failed check is worth trying again now: once the helper's
    // hold is over, so it would really ask, or after a connection failure
    // once the internet is back (see backOnline()), when the helper skips
    // that hold, which is its own and no wait the provider asked for; not
    // while a check runs or with the next real check under a minute away;
    // and never for a helper that can't read its files or can't be started,
    // or a Codex CLI that isn't installed or a chosen one that can't run,
    // which would only fail again until the user acts, or one that found
    // another check holding its lock, which a click would only queue behind.
    function canRetry(id, nowMs) {
        const e = entry(id);
        const now = nowMs / 1000;
        return e !== null && e.lastError !== undefined && !["files", "missing", "not-installed", "program", "busy"].includes(e.reason)
            && !checking && (now >= e.retryAt || backOnline(id)) && nextCheck(id) - now > 60;
    }

    // Checks now, and counts the next interval from here: the timer's
    // start runs the check. A provider back online is checked despite the
    // helper's hold, while there is one; a timer tick never asks for that.
    function checkNow(id) {
        retryIds = backOnline(id) && nowSeconds() < entry(id).retryAt ? [id] : [];
        poller.restart();
    }

    // Forgets the ids no longer polled, and with none left the helper's
    // failure too.
    function forgetUnpolled() {
        const only = map => {
            const kept = {};
            ids.filter(id => map[id] !== undefined).forEach(id => { kept[id] = map[id]; });
            return kept;
        };
        for (const name of ["entries", "credits", "drains", "starters", "starterWanted", "starterWantedGeneration", "startFailures", "switchFailures"]) {
            if (Object.keys(usage[name]).some(id => !ids.includes(id))) {
                usage[name] = only(usage[name]);
            }
        }
        if (answered.some(id => !ids.includes(id))) {
            answered = answered.filter(id => ids.includes(id));
        }
        if (Object.keys(statuses).some(id => !ids.includes(id)) || ids.length === 0 && helperError !== "") {
            statuses = only(statuses);
            if (ids.length === 0) {
                helperError = "";
            }
            writeStatus();
        }
    }

    function merge(report) {
        const now = nowSeconds();
        const at = report.fetchedAt ?? now;
        const merged = {};
        const latest = {};
        const starting = Object.assign({}, starters);
        const balances = Object.assign({}, credits);
        for (const id of ids) {
            const was = entries[id];
            const next = report.providers[id];
            // A helper waiting on another check learned nothing about the
            // current pool or whether the provider should fall back.
            if (Limits.pooled(was) && next?.reason === "busy") {
                merged[id] = Object.assign({}, was, { lastError: next.message ?? next.status,
                    lastErrorAt: at, reason: "busy", retryAt: next.retryAt ?? at });
                if (statuses[id]) {
                    latest[id] = statuses[id];
                }
                continue;
            }
            const pooled = Limits.pooled(next);
            const changedSource = next && was && pooled !== Limits.pooled(was);
            if (pooled || changedSource) {
                delete balances[id];
            }
            if (!pooled && next?.credits !== undefined) {
                balances[id] = next.credits;
            }
            // A report that can't tell what the plan allows keeps what the
            // last one said.
            const windows = next?.starter?.windows ? Array.from(next.starter.windows) : knownWindows(id);
            if (next?.starter) {
                starting[id] = Object.assign({}, next.starter, { windows: windows });
            }
            if (!next) {
                if (was) {
                    merged[id] = was;
                }
                if (statuses[id]) {
                    latest[id] = statuses[id];
                }
                continue;
            }
            // What the settings page needs of this check: whether the
            // program was found or can run, whether the starter is on,
            // which is when Claude's program is needed, and the windows the
            // plan lets it start, which decide the provider's setting.
            latest[id] = { status: next.status, message: next.message ?? "", program: next.program,
                           starter: next.starter?.enabled === true, windows: windows, source: next.source,
                           proxyStatus: next.proxyStatus, accounts: next.accounts?.length,
                           starterPaused: pooled || next.starter?.reason === "proxy-source" ? true : undefined };
            if (pooled || next.status === "ok" || next.status === "signed_out") {
                merged[id] = next;
            } else if (was || loading(id)) {
                merged[id] = Object.assign({}, changedSource ? { status: next.status } : was ?? { status: next.status },
                                           { lastError: next.message ?? next.status, lastErrorAt: at,
                                             reason: next.reason ?? "other", host: next.host ?? "",
                                             retryAt: next.retryAt ?? at, proxyStatus: next.proxyStatus });
            }
        }
        const reported = ids.filter(id => report.providers[id] && !answered.includes(id));
        const events = Reset.detect(entries, merged, at);
        // A credit ring represents spending, so it must not replay a weekly
        // percentage's reset when entering or leaving that display.
        for (const id of ids) {
            if (Limits.pooled(entries[id]) || Limits.pooled(merged[id]) || creditUsed(id, now * 1000)
                || Credits.used(merged[id], balances[id], refreshMinutes, now * 1000)) {
                Object.keys(events).filter(key => key.startsWith(id + ".")).forEach(key => { delete events[key]; });
            }
        }
        if (Object.keys(events).length > 0) {
            resetsDetected(events);
        }
        // Each provider this check reported on, against the check before.
        const falling = Object.assign({}, drains);
        ids.filter(id => report.providers[id]).forEach(id => {
            if (Limits.pooled(entries[id]) || Limits.pooled(merged[id])) {
                delete falling[id];
            } else {
                falling[id] = Drain.step(drains[id], entries[id], merged[id], credits[id], balances[id], refreshMinutes, now);
            }
        });
        entries = merged;
        credits = balances;
        drains = falling;
        statuses = latest;
        if (reported.length > 0) {
            answered = answered.concat(reported);
        }
        // A failed start ends once the starter is off, moves to another
        // state or comes due after the retry. A starter still due, even at
        // a later time, as when the helper can't save its state and reports
        // every starter due at once, keeps its back-off. So does one the
        // helper claimed five minutes for before the --start died, which
        // reports its old state with that claim as next.
        const failures = {};
        for (const id in startFailures) {
            const s = starting[id];
            const f = startFailures[id];
            if (s?.enabled && Number.isFinite(s.next) && (s.next <= now || s.state === f.state && s.next <= f.retryAt)) {
                failures[id] = f;
            }
        }
        starters = starting;
        startFailures = failures;
        // Another widget may have opted a provider in after this one disabled
        // it. The retry timer turns only that provider off again. A switch
        // the plan can't use counts: it would start sessions again should
        // the plan change.
        const pending = Object.assign({}, starterDisablePending);
        Items.USAGE.forEach(id => {
            if (!starterEnabled(id) && onText(starting[id]) !== "") {
                pending[id] = true;
            }
        });
        starterDisablePending = pending;
        rememberLimits();
        writeStatus();
    }

    // The helper's lines, as usage.py's event() made them.
    function writeEvents(events) {
        for (const e of Array.isArray(events) ? events : []) {
            if (["debug", "info", "warning"].includes(e?.level) && typeof e.message === "string") {
                Log.write(journal, e.level, e.message);
            }
        }
    }

    // A helper failure for the journal: what failed and, from the last
    // line of a traceback, only the error's name, since its message may
    // name anything the helper was handling.
    function troubleText(failure) {
        const error = /^([A-Za-z_][\w.]*)(?::|$)/.exec(failure.detail)?.[1];
        const text = failure.reason === "missing" ? "python3 was not found on the Plasma session's PATH"
                   : failure.reason === "crashed" ? "the usage helper crashed"
                   : failure.reason === "unreadable" ? "the usage helper's output couldn't be read"
                   : "the usage helper exited with code " + failure.code;
        return error ? text + " (" + error + ")" : text;
    }

    // A failed check run, written as a warning when it starts or changes,
    // and as debug while it repeats.
    function noteTrouble(text) {
        Log.write(journal, text === helperTrouble ? "debug" : "warning", text);
        helperTrouble = text;
    }

    function failureText(failure) {
        switch (failure.reason) {
        case "missing":
            return i18nc("@info", "python3 was not found on the Plasma session's PATH.");
        case "crashed":
            return failure.detail
                ? i18nc("@info %1 is the error the usage helper printed", "The usage helper stopped unexpectedly: %1", failure.detail)
                : i18nc("@info", "The usage helper stopped unexpectedly.");
        case "unreadable":
            return failure.detail
                ? i18nc("@info %1 is the error the usage helper printed", "The usage helper's output couldn't be read: %1", failure.detail)
                : i18nc("@info", "The usage helper's output couldn't be read.");
        }
        return failure.detail
            ? i18nc("@info %1 is an exit code, %2 the error the usage helper printed", "The usage helper exited with code %1: %2",
                    failure.code, failure.detail)
            : i18nc("@info %1 is an exit code", "The usage helper exited with code %1.", failure.code);
    }

    // What the settings page offers for the inner rings: refreshed with each
    // report and each change of choice, and written only when it changes.
    function rememberLimits() {
        let stored = {};
        try {
            stored = JSON.parse(config.knownLimits || "{}");
        } catch (err) {
            stored = {};
        }
        const known = JSON.stringify(Limits.known(entries, stored, innerChoices));
        if (config.knownLimits !== known) {
            config.knownLimits = known;
        }
    }

    function writeStatus() {
        const status = JSON.stringify(Object.assign({}, statuses, { helperError: helperError }));
        if (config.usageStatus !== status) {
            config.usageStatus = status;
        }
    }

    Connections {
        target: usage.config
        function onClaudeSessionStarterChanged() { usage.requestDisable("claude"); }
        function onCodexSessionStarterChanged() { usage.requestDisable("codex"); }
        function onOpencodeSessionStarterChanged() { usage.requestDisable("opencode"); }
        function onAntigravitySessionStarterChanged() { usage.requestDisable("antigravity"); }
    }

    Component.onCompleted: {
        lastProxySettings = proxySettings;
        requestDisable("claude");
        requestDisable("codex");
        requestDisable("opencode");
        requestDisable("antigravity");
    }

    onProxySettingsChanged: updateRoutes()

    // Also sent while the widget starts; a choice made before any reading
    // has nothing to add to what is stored.
    onInnerChoicesChanged: {
        if (Object.keys(entries).length > 0) {
            rememberLimits();
        }
    }

    onOpenPopupChanged: {
        if (ids.includes(lastPopup)) {
            markSeen(lastPopup);
        }
        lastPopup = openPopup;
    }

    // A changed list polls at once; ids no longer polled go straight away.
    onCommandChanged: {
        forgetUnpolled();
        if (command !== "") {
            Qt.callLater(refresh);
        }
    }

    P5Support.DataSource {
        id: runner
        engine: "executable"
        connectedSources: []
        onNewData: (source, data) => {
            disconnectSource(source);
            const obsolete = source in usage.runRevisions && usage.runRevisions[source] !== usage.routeRevision;
            const revisions = Object.assign({}, usage.runRevisions);
            delete revisions[source];
            usage.runRevisions = revisions;
            const disabling = usage.starterDisableRun(source);
            if (disabling) {
                usage.starterDisableRunning = Object.assign({}, usage.starterDisableRunning, { [disabling]: false });
                const runs = Object.assign({}, usage.starterDisableRuns);
                delete runs[source];
                usage.starterDisableRuns = runs;
            }
            // The source may still be listed until this handler returns.
            usage.checking = connectedSources.some(s => s !== source && usage.polledIds(s).length > 0);
            // A switch change is settled by this run's report, or by its
            // failure, which leaves the switch where it was reported and,
            // like a failed --start, says so only under the switch. So does
            // a report that shows the switch unchanged with the reason the
            // helper couldn't write it on stderr; without one, another
            // widget's change came first, and that is no failure.
            const set = usage.starterSet(source);
            const started = usage.startedIds(source);
            const writeGeneration = usage.starterWrites[source];
            const wanted = set && writeGeneration === usage.starterWantedGeneration[set.id]
                && usage.starterWanted[set.id] === set.on ? set.id : "";
            let report = null;
            try {
                report = JSON.parse(data.stdout);
            } catch (err) {
                report = null;
            }
            usage.writeEvents(report?.events);
            const failure = Report.helperFailure(data);
            const switchOnly = / --starter-switch-only --starter-set /.test(source);
            const written = set ? report?.providers?.[set.id]?.starter : null;
            const settled = wanted && (!obsolete || written && failure.detail === "") ? wanted : "";
            if (obsolete || switchOnly && report?.providers) {
                if (obsolete && usage.waitingForOldPoll) {
                    Qt.callLater(usage.refresh);
                }
                if (!obsolete && written) {
                    const windows = written.windows ?? usage.knownWindows(set.id);
                    usage.starters = Object.assign({}, usage.starters, { [set.id]: Object.assign({}, written, { windows: windows }) });
                }
            } else if (!report?.providers && started.length > 0) {
                Log.write(journal, "warning", "the session starter run for " + started.join(",") + " failed: "
                          + usage.troubleText(failure));
                usage.startFailed(started, usage.failureText(failure));
            } else if (!report?.providers && set) {
                Log.write(journal, "warning", "the " + set.id + " session starter switch wasn't saved: "
                          + usage.troubleText(failure));
                if (settled) {
                    usage.switchRefused(settled, set.on, usage.failureText(failure));
                }
            } else if (!report?.providers) {
                usage.noteTrouble(usage.troubleText(failure));
                usage.helperError = usage.failureText(failure);
                // A provider still loading that this run polled fails with
                // the rest; one that only another run polls waits for it.
                const polled = usage.polledIds(source);
                const balances = Object.assign({}, usage.credits);
                polled.filter(id => usage.ids.includes(id) && balances[id]?.balance).forEach(id => {
                    balances[id] = Object.assign({}, balances[id], { status: "error", reason: "helper" });
                });
                usage.credits = balances;
                const first = usage.ids.filter(id => polled.includes(id) && usage.loading(id));
                const loaded = Object.assign({}, usage.entries);
                first.forEach(id => { loaded[id] = { status: "error" }; });
                usage.entries = Report.markFailed(loaded, usage.helperError, usage.nowSeconds(), Report.failureReason(failure));
                usage.answered = usage.answered.concat(first);
                usage.writeStatus();
            } else {
                if (usage.helperTrouble !== "") {
                    Log.write(journal, "info", "the usage helper reports again, after: " + usage.helperTrouble);
                    usage.helperTrouble = "";
                }
                usage.helperError = "";
                usage.merge(report);
                const reason = failure.detail;
                if (started.length > 0) {
                    usage.startLeftDue(started, reason);
                }
            }
            if (settled && failure.detail !== "" && written && usage.onText(written) !== set.on) {
                usage.switchRefused(settled, set.on, failure.detail);
            }
            if (disabling) {
                const failed = !report?.providers || failure.detail !== ""
                    || usage.onText(report.providers[disabling]?.starter) !== "";
                if (failed) {
                    const error = report?.providers && failure.detail === ""
                        ? i18nc("@info", "The automatic-start switch could not be turned off.")
                        : usage.failureText(failure);
                    usage.starterDisableFailed(disabling, error);
                } else {
                    usage.starterDisableSucceeded(disabling);
                }
            }
            if (settled) {
                const wanted = Object.assign({}, usage.starterWanted);
                delete wanted[settled];
                usage.starterWanted = wanted;
                const generations = Object.assign({}, usage.starterWantedGeneration);
                delete generations[settled];
                usage.starterWantedGeneration = generations;
            }
            if (writeGeneration !== undefined) {
                const writes = Object.assign({}, usage.starterWrites);
                delete writes[source];
                usage.starterWrites = writes;
            }
            if (set) {
                usage.writeStarter();
                usage.startDue();
            } else if (!obsolete && report?.providers && usage.routeRevision > 0 && Object.keys(usage.starterWanted).length > 0) {
                usage.writeStarter();
            }
        }
    }

    Timer {
        id: poller
        interval: usage.refreshMinutes * 60000
        running: usage.command !== ""
        repeat: true
        triggeredOnStart: true
        onTriggered: {
            usage.lastRun = usage.nowSeconds();
            usage.refresh();
        }
        onIntervalChanged: usage.lastRun = usage.nowSeconds()
    }

    // The poller counts time the machine is awake, so after a suspend its
    // tick is late by the wall clock that nextCheck() and canRetry() go by,
    // and the next check they give would lie in the past. While a check has
    // failed, and they are shown, a tick over a minute overdue runs at once
    // and the interval counts from there. It is the check that came due
    // during the suspend, so nothing is asked sooner than the interval
    // allows.
    Timer {
        interval: 60000
        running: usage.ids.some(id => usage.degraded(id))
        repeat: true
        onTriggered: {
            if (usage.nowSeconds() - usage.lastRun > usage.refreshMinutes * 60 + 60) {
                poller.restart();
            }
        }
    }

    Timer {
        objectName: "starterDisableTimer"
        interval: 30000
        running: Items.USAGE.some(id => usage.starterDisablePending[id] === true)
        repeat: true
        onTriggered: Items.USAGE.forEach(id => usage.disableStarters(id))
    }

    // Due times are compared with the wall clock, so after a suspend the
    // next tick, at most 30 s after waking, starts what came due meanwhile.
    Timer {
        objectName: "starterTimer"
        interval: 30000
        running: usage.ids.some(id => usage.starterEnabled(id) && !usage.starterPaused(id)
            && usage.starters[id]?.enabled === true && Number.isFinite(usage.starters[id].next))
        repeat: true
        onTriggered: usage.startDue()
    }
}
