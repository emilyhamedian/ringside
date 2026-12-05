// SPDX-FileCopyrightText: 2026 Emily Hamedian <me@emily.dev>
// SPDX-License-Identifier: GPL-3.0-or-later

import QtCore
import QtQuick
import QtQuick.Layouts
import QtTest
import org.kde.kirigami as Kirigami
import "../../package/contents/ui"
import "../../package/contents/ui/popups"
import "../../package/contents/ui/code/format.js" as Format
import "../../package/contents/ui/code/credits.js" as Credits
import "../../package/contents/ui/code/drain.js" as Drain
import "../../package/contents/ui/code/report.js" as Report
import "../../package/contents/ui/code/shell.js" as Shell
import "../../package/contents/ui/code/style.js" as Style
import "starterstates.js" as StarterStates
import "journal.js" as Journal
import "poolstates.js" as PoolStates

// The Claude and Codex items. UsageData runs the stub scenarios in data/
// (fake-usage-*.py) in place of usage.py, so no credentials are read and no
// service is called. The cell, the popup and the week graph read FakeUsage
// through FakeMonitor. SpanDigits is here too, as this suite runs in German
// and Egyptian Arabic and, unlike tst_cells, loads the popups' controls.
TestRoot {
    id: root
    width: 800
    height: 900

    // Whether an epoch falls on the day of nowMs, where the words for a
    // time leave the date out.
    function sameDay(epoch, nowMs) {
        return new Date(epoch * 1000).toDateString() === new Date(nowMs).toDateString();
    }

    // A C-locale expectation in the digits and decimal mark Format uses
    // for the test's locale: "52%" is "٥٢%" under Arabic.
    function localized(text) {
        return text.replace(/\d+(?:\.(\d+))?/g, (m, decimals) => Format.fixed(Number(m), decimals ? decimals.length : 0));
    }

    function stub(scenario) {
        return decodeURIComponent(Qt.resolvedUrl("data/fake-usage-" + scenario + ".py").toString().replace(/^file:\/\//, ""));
    }

    // The width of a space in a text's font.
    TextMetrics {
        id: spaceProbe
        text: " "
    }

    Component {
        id: configComponent
        FakeConfig {
            property int knownLimitsWrites: 0
            property int usageStatusWrites: 0
            onKnownLimitsChanged: ++knownLimitsWrites
            onUsageStatusChanged: ++usageStatusWrites
        }
    }

    Component {
        id: usageComponent
        UsageData {}
    }

    Component {
        id: spyComponent
        SignalSpy {}
    }

    Component {
        id: monitorComponent
        FakeMonitor {}
    }

    Component {
        id: fakeUsageComponent
        FakeUsage {}
    }

    Component {
        id: cellComponent
        UsageCellContent {
            item: "claude"
            ring: 34
            textShown: true
            twoLines: true
        }
    }

    Component {
        id: graphComponent
        WeekGraph {
            width: 700
            height: 100
        }
    }

    Component {
        id: host
        Loader {}
    }

    Component {
        id: creditStripComponent
        Strip { items: ["claude", "codex"]; vertical: false; thickness: 46; ringsOnly: [] }
    }

    TestCase {
        name: "Credits"

        function test_recentSpending_data() {
            return [
                { tag: "weekly", active: true }, { tag: "session", window: "session", active: true },
                { tag: "scoped", window: "scoped", active: true }, { tag: "rounded99.5", exact: false, active: false },
                { tag: "missing exact flag", exact: null, active: false }, { tag: "expired", left: 0, active: false },
                { tag: "missing reset", left: null, active: false }, { tag: "no decrease", spent: false, active: false },
                { tag: "error", status: "error", active: false }, { tag: "disabled", status: "disabled", active: false },
                { tag: "unavailable", status: "unavailable", active: false }, { tag: "absent", absent: true, active: false },
                { tag: "zero", amount: 0, active: false }, { tag: "negative", amount: -1, active: false },
                { tag: "malformed amount", amount: "18.42", active: false },
                { tag: "weekly error", entryStatus: "error", active: false },
                { tag: "weekly last error", failed: true, active: false },
                { tag: "no week", noWeek: true, active: false },
                { tag: "stale week", weekAge: 601, active: false }, { tag: "stale balance", creditAge: 601, active: false },
                { tag: "future week", weekAge: -1, active: false }, { tag: "future balance", creditAge: -1, active: false },
                { tag: "two intervals", weekAge: 600, creditAge: 600, active: true },
                { tag: "longer refresh", minutes: 15, weekAge: 1799, creditAge: 1799, active: true },
                { tag: "five minute floor", minutes: 1, weekAge: 599, creditAge: 599, active: true }
            ];
        }

        function test_recentSpending(data) {
            const now = 100000;
            const exhausted = { percent: 100, exhausted: data.exact === null ? undefined : data.exact ?? true,
                                resetsAt: data.left === null ? null : now + (data.left ?? 300) };
            const entry = { status: data.entryStatus ?? "ok", fetchedAt: now - (data.weekAge ?? 0),
                            weekly: { percent: 52, exhausted: false, resetsAt: now + 86400 }, scoped: [] };
            if (data.window === "session") {
                entry.session = exhausted;
            } else if (data.window === "scoped") {
                entry.scoped = [exhausted];
            } else {
                entry.weekly = exhausted;
            }
            if (data.failed) entry.lastError = "failed";
            if (data.noWeek) delete entry.weekly;
            const credit = { status: data.status ?? "ok", spent: data.spent ?? true,
                             fetchedAt: now - (data.creditAge ?? 0), balance: { amount: data.amount ?? 18.42 } };
            compare(Credits.used(entry, data.absent ? null : credit, data.minutes ?? 5, now * 1000), data.active);
        }
    }

    TestCase {
        name: "Drain"

        // Two checks five minutes apart of a week at 94 % with 18.42 USD
        // left, the second changed as `data` says, and what it finds
        // draining. Percentages are whole, so only a higher one counts.
        function test_step_data() {
            return [
                { tag: "first check", first: true, percent: 95, amount: 17 },
                { tag: "climbed", percent: 95, weekly: true },
                { tag: "unchanged", percent: 94 },
                { tag: "fell", percent: 93 },
                { tag: "week reset", percent: 3, moved: 7 * 86400 },
                { tag: "early reset in place", percent: 0 },
                { tag: "new window, higher", percent: 96, moved: 3601 },
                { tag: "reset jitter", percent: 95, moved: 2, weekly: true },
                { tag: "previous check failed", beforeFailed: true, percent: 95 },
                { tag: "this check failed", afterFailed: true, percent: 95 },
                { tag: "signed out", afterStatus: "signed_out", percent: 95 },
                { tag: "a minute late", ago: 360, percent: 95, amount: 17, weekly: true, credit: true },
                { tag: "after a suspend", ago: 361, percent: 95, amount: 17 },
                { tag: "clock stepped back", ago: -1, percent: 95, amount: 17 },
                { tag: "cached reading keeps a climb", same: true, lastWeekly: true, weekly: true },
                { tag: "cached reading keeps none", same: true, percent: 95 },
                { tag: "spent", amount: 18.4, credit: true },
                { tag: "top-up", amount: 25 },
                { tag: "balance unchanged", amount: 18.42 },
                { tag: "currency changed", amount: 17, currency: "EUR" },
                { tag: "scale changed", amount: 17, precision: 0 },
                { tag: "balance failed before", creditBefore: "error", amount: 17 },
                { tag: "balance failed now", creditAfter: "error", amount: 17 },
                { tag: "balance gone", amount: null },
                { tag: "weekly failed, balance read", beforeFailed: true, amount: 17, credit: true },
                { tag: "cached balance keeps use", sameCredit: true, lastCredit: true, credit: true },
                { tag: "cached balance keeps none", sameCredit: true, amount: 17 }
            ];
        }

        function test_step(data) {
            const now = 100000;
            const resetsAt = now + 86400;
            const before = { status: "ok", fetchedAt: now - 300, weekly: { percent: 94, resetsAt: resetsAt } };
            const after = { status: data.afterStatus ?? "ok", fetchedAt: data.same ? before.fetchedAt : now,
                            weekly: { percent: data.percent ?? 94, resetsAt: resetsAt + (data.moved ?? 0) } };
            if (data.beforeFailed) before.lastError = "offline";
            if (data.afterFailed) after.lastError = "offline";
            const creditBefore = { status: data.creditBefore ?? "ok", fetchedAt: now - 300,
                                   balance: { amount: 18.42, currency: "USD", precision: 2 } };
            const creditAfter = { status: data.creditAfter ?? "ok", fetchedAt: data.sameCredit ? creditBefore.fetchedAt : now,
                                  balance: data.amount === null ? null
                                         : { amount: data.amount ?? 18.42, currency: data.currency ?? "USD", precision: data.precision ?? 2 } };
            const last = data.first ? undefined
                       : { at: now - (data.ago ?? 300), weekly: data.lastWeekly ?? false, credit: data.lastCredit ?? false };
            compare(Drain.step(last, before, after, creditBefore, creditAfter, 5, now),
                    { at: now, weekly: data.weekly ?? false, credit: data.credit ?? false });
        }

        // A check's finding stands until the next check is over a minute late.
        function test_active_data() {
            return [
                { tag: "just found", ago: 0, active: true }, { tag: "next check due", ago: 300, active: true },
                { tag: "a minute late", ago: 360, active: true }, { tag: "over a minute late", ago: 361, active: false },
                { tag: "longer interval", minutes: 60, ago: 3660, active: true },
                { tag: "from the future", ago: -1, active: false }, { tag: "nothing found", ago: 0, found: false, active: false },
                { tag: "the other kind", ago: 0, kind: "credit", active: false }, { tag: "no check yet", absent: true, active: false }
            ];
        }

        function test_active(data) {
            const now = 100000;
            const drain = data.absent ? undefined : { at: now - data.ago, weekly: data.found ?? true, credit: false };
            compare(Drain.active(drain, data.kind ?? "weekly", data.minutes ?? 5, now), data.active);
        }
    }

    TestCase {
        name: "Report"

        function test_helperFailure_data() {
            return [
                { tag: "no python3", data: { "exit code": 127, "exit status": 0, stderr: "sh: 1: python3: not found\n" },
                  failure: { reason: "missing", code: 127, detail: "" } },
                { tag: "crash", data: { "exit code": 11, "exit status": 1, stderr: "" },
                  failure: { reason: "crashed", code: 11, detail: "" } },
                { tag: "unreadable output", data: { "exit code": 0, "exit status": 0, stderr: "" },
                  failure: { reason: "unreadable", code: 0, detail: "" } },
                { tag: "traceback", data: { "exit code": 1, "exit status": 0,
                                            stderr: "Traceback (most recent call last):\n  File \"x\"\nKeyError: 'weekly'\n\n" },
                  failure: { reason: "exited", code: 1, detail: "KeyError: 'weekly'" } }
            ];
        }

        function test_helperFailure(data) {
            compare(Report.helperFailure(data.data), data.failure);
        }

        // A provider's earlier failure gives way to the helper's own, host
        // and all, and "Try again" waits five minutes.
        function test_markFailedMarksOnlyShownEntries() {
            const before = { claude: { status: "ok", weekly: { percent: 40 }, lastError: "x", reason: "offline", host: "a.test" },
                             codex: { status: "signed_out" } };
            const after = Report.markFailed(before, "boom", 1000, "files");
            compare(after.claude.weekly.percent, 40);
            compare([after.claude.lastError, after.claude.lastErrorAt, after.claude.reason, after.claude.host, after.claude.retryAt],
                    ["boom", 1000, "files", "", 1300]);
            compare(after.codex, before.codex);
            compare(before.claude.lastError, "x", "the input is not modified");
        }

        // A hold the provider's last report gave that ends later than five
        // minutes, as a rate limit's, still holds: the helper keeps it.
        function test_markFailedKeepsALongerHold() {
            const before = { claude: { status: "ok", lastError: "x", reason: "rate-limited", retryAt: 4600 },
                             codex: { status: "ok", lastError: "x", reason: "offline", retryAt: 1100 } };
            const after = Report.markFailed(before, "boom", 1000, "helper");
            compare([after.claude.reason, after.claude.retryAt], ["helper", 4600]);
            compare([after.codex.reason, after.codex.retryAt], ["helper", 1300]);
        }

        function test_markFailedAddsNoEntry() {
            compare(Object.keys(Report.markFailed({}, "boom", 1000, "helper")).length, 0);
            compare(Object.keys(Report.markFailed({ codex: { status: "ok" } }, "boom", 1000, "helper")), ["codex"]);
        }

        // An error on the helper's own files would only happen again.
        function test_failureReason_data() {
            return [
                { tag: "permission", detail: "PermissionError: [Errno 13] Permission denied: '/x/usage.json'", reason: "files" },
                { tag: "disk full", detail: "OSError: [Errno 28] No space left on device", reason: "files" },
                { tag: "not a folder", detail: "NotADirectoryError: [Errno 20] Not a directory: '/x'", reason: "files" },
                { tag: "missing", detail: "FileNotFoundError: [Errno 2] No such file or directory: '/x'", reason: "files" },
                { tag: "key error", detail: "KeyError: 'weekly'", reason: "helper" },
                { tag: "named in passing", detail: "RuntimeError: not an OSError", reason: "helper" },
                { tag: "no detail", detail: "", reason: "helper" },
                { tag: "no python3", failure: { reason: "missing", code: 127, detail: "" }, reason: "missing" }
            ];
        }

        function test_failureReason(data) {
            compare(Report.failureReason(data.failure ?? { reason: "exited", code: 1, detail: data.detail }), data.reason);
        }
    }

    TestCase {
        id: data
        name: "UsageData"
        when: windowShown

        property var config: null
        property var usage: null

        function init() {
            failOnWarning(/TypeError|ReferenceError|SyntaxError|is not a function|Unable to assign|Cannot assign|Binding loop/);
        }

        // Created with the stub in place, so the first poll never runs usage.py.
        function make(scenario, providers) {
            config = createTemporaryObject(configComponent, data);
            usage = createTemporaryObject(usageComponent, data,
                                          { config: config, helperPath: root.stub(scenario), providers: providers });
            return usage;
        }

        function spy(signalName) {
            return createTemporaryObject(spyComponent, data, { target: usage, signalName: signalName });
        }

        // Runs a scenario, or the same one again, and waits for its report.
        function poll(scenario) {
            const landed = spy("entriesChanged");
            if (usage.helperPath === root.stub(scenario)) {
                usage.refresh();
            } else {
                usage.helperPath = root.stub(scenario);
            }
            landed.wait(10000);
        }

        function start(scenario, providers) {
            make(scenario, providers ?? ["claude", "codex"]);
            spy("entriesChanged").wait(10000);
        }

        function timers() {
            return usage.resources.filter(r => r.triggeredOnStart !== undefined);
        }

        function test_creditsDefaultOnAndIndependentOfWeeklyFailure() {
            start("ok");
            const balance = { status: "ok", balance: { amount: 18.42, currency: "USD", precision: 2 },
                              fetchedAt: usage.nowSeconds(), retryAt: null, reason: null };
            usage.merge({ providers: { claude: { status: "error", message: "weekly failed", credits: balance } } });
            compare(usage.entry("claude").weekly.percent, 52);
            verify(config.showCredits);
            compare(usage.credit("claude"), balance);
            wait(0);
            tryCompare(usage, "checking", false, 5000);
            poll("traceback");
            compare(usage.credit("claude").status, "error");
            compare(usage.credit("claude").balance, balance.balance, "a helper failure keeps the balance as cached");
            const unavailable = Object.assign({}, balance, { status: "error", reason: "offline" });
            usage.merge({ providers: { claude: { status: "error", credits: unavailable } } });
            compare(usage.credit("claude"), unavailable);
            usage.credits = Object.assign({}, usage.credits, { codex: balance });
            config.showCredits = false;
            compare(usage.credit("claude"), null, "opting out immediately hides shared cached data");
            compare(usage.credit("codex"), null);
            usage.providers = ["codex"];
            compare(usage.credits.claude, undefined);
            wait(0);
            tryCompare(usage, "checking", false, 5000);
        }

        function test_creditCommandAndPopupDoNotChangePollSchedule() {
            start("ok");
            tryCompare(usage, "checking", false, 5000);
            wait(0);
            const runs = commands();
            const changes = spy("commandChanged");
            const lastRun = usage.lastRun;
            const poller = timers().find(t => t.triggeredOnStart);
            const command = usage.command;
            verify(command.includes(" --credits-providers claude,codex --providers claude,codex"));
            usage.openPopup = "claude";
            compare(usage.lastRun, lastRun);
            verify(poller.running);
            usage.openPopup = "codex";
            usage.openPopup = "";
            wait(0);
            compare(runs.count, 0, "opening and closing start no helper");
            compare(changes.count, 0, "the command binding ignores popup state");
            compare(usage.command, command);
            compare(usage.lastRun, lastRun);
            usage.refresh();
            tryCompare(runs, "count", 1);
            compare(runs.signalArguments[0][0], command, "the normal poll requests credit balances with both popups closed");
            tryCompare(usage, "checking", false, 5000);
        }

        function test_creditVisibilityKeepsAutomaticChecksAndLatestCachedBalance() {
            start("ok");
            const runs = commands();
            const changes = spy("commandChanged");
            const command = usage.command;
            config.showCredits = false;
            const at = usage.nowSeconds();
            const record = amount => ({ status: "ok", balance: { amount: amount, currency: "", precision: 2 }, fetchedAt: at });
            const claude = record(18.42);
            const codex = record(1250.5);
            usage.merge({ providers: { claude: { status: "error", credits: claude }, codex: { status: "error", credits: codex } } });
            compare(usage.credit("claude"), null);
            compare(usage.credit("codex"), null);
            compare(usage.credits.codex, codex, "hidden readings still update");
            config.showCredits = true;
            compare(usage.credit("claude"), claude);
            compare(usage.credit("codex"), codex, "showing again uses the latest cached record immediately");
            wait(0);
            compare(usage.command, command);
            compare(changes.count, 0);
            compare(runs.count, 0, "changing visibility starts no helper");
            config.showCredits = false;
            usage.openPopup = "codex";
            usage.openPopup = "";
            wait(0);
            compare(runs.count, 0, "a hidden balance's popup also starts no helper");
            usage.refresh();
            tryCompare(runs, "count", 1);
            compare(runs.signalArguments[0][0], command, "hidden balances are collected by the ordinary poll");
            tryCompare(usage, "checking", false, 5000);
        }

        function test_creditPopupsAndVisibilityQueueNothingDuringPoll() {
            start("slow");
            usage.refresh();
            tryCompare(usage, "checking", true);
            const runs = commands();
            usage.openPopup = "claude";
            config.showCredits = false;
            usage.openPopup = "codex";
            usage.openPopup = "";
            config.showCredits = true;
            tryCompare(usage, "checking", false, 5000);
            wait(0);
            compare(runs.count, 0, "the in-flight check is the only helper run");
        }

        function test_creditModeSuppressesResetEventsOnEntryAndExit() {
            start("ok");
            const events = spy("resetsDetected");
            const at = usage.nowSeconds();
            const credit = { status: "ok", spent: true, balance: { amount: 18.42 }, fetchedAt: at };
            const initial = { status: "ok", fetchedAt: at, scoped: [],
                              weekly: { percent: 52, exhausted: false, resetsAt: at + 100, windowSeconds: 7 * 86400 },
                              session: { percent: 100, exhausted: true, resetsAt: at + 1000 } };
            usage.entries = { claude: initial };
            const reset = percent => Object.assign({}, initial, { weekly: { percent: percent, exhausted: false,
                resetsAt: at + 7 * 86400, windowSeconds: 7 * 86400 } });
            usage.merge({ fetchedAt: at, providers: { claude: Object.assign(reset(2), { credits: credit }) } });
            verify(usage.creditUsed("claude", at * 1000));
            compare(events.count, 0, "entering blue suppresses a real weekly reset");
            usage.entries = { claude: Object.assign({}, initial, { weekly: Object.assign({}, initial.weekly, { percent: 80 }) }) };
            usage.merge({ fetchedAt: at, providers: { claude: Object.assign(reset(1), { credits: Object.assign({}, credit, { spent: false }) }) } });
            verify(!usage.creditUsed("claude", at * 1000));
            compare(events.count, 0, "leaving blue does not reset a full indicator as a weekly percentage");
            usage.entries = { claude: initial };
            usage.merge({ fetchedAt: at, providers: { claude: reset(3) } });
            compare(events.count, 1, "ordinary weekly resets still reach the ring");
        }

        // A popup that closes having shown an early reset remembers the
        // newest one, there or under another limit, so it shows once; one
        // that showed none writes nothing. A later reset shows again.
        function test_earlyResetSeenOnClose() {
            start("ok");
            const now = Math.floor(Date.now() / 1000);
            usage.openPopup = "claude";
            usage.openPopup = "";
            compare(config.seenResets, "");
            const early = at => ({ at: at, from: 62, until: at + 86400 });
            const resetAt = at => {
                const claude = usage.entries.claude;
                usage.entries = Object.assign({}, usage.entries, { claude: Object.assign({}, claude, {
                    weekly: Object.assign({}, claude.weekly, { earlyReset: early(at) }),
                    scoped: claude.scoped.map(s => Object.assign({}, s, { earlyReset: early(at + 5) })) }) });
            };
            resetAt(now - 600);
            verify(usage.earlyReset("claude", Date.now()) === usage.entries.claude.weekly);
            compare(usage.earlyReset("claude", (now - 595 + 86400) * 1000), null, "over after a day");
            usage.openPopup = "claude";
            verify(usage.earlyReset("claude", Date.now()) !== null, "shown while the popup is open");
            usage.openPopup = "codex";
            compare(JSON.parse(config.seenResets), { claude: now - 595 });
            compare(usage.earlyReset("claude", Date.now()), null);
            usage.openPopup = "";
            compare(JSON.parse(config.seenResets), { claude: now - 595 });
            resetAt(now - 60);
            verify(usage.earlyReset("claude", Date.now()) !== null);
            // Beside a failed check it isn't shown, so closing doesn't see it.
            const claude = usage.entries.claude;
            usage.entries = Object.assign({}, usage.entries, { claude: Object.assign({}, claude, {
                lastError: "can't reach api.anthropic.com", lastErrorAt: now, reason: "offline", host: "", retryAt: now }) });
            compare(usage.earlyReset("claude", Date.now()), null);
            usage.openPopup = "claude";
            usage.openPopup = "";
            compare(JSON.parse(config.seenResets), { claude: now - 595 });
            config.seenResets = "{not json";
            usage.entries = Object.assign({}, usage.entries, { claude: claude });
            verify(usage.earlyReset("claude", Date.now()) !== null, "an unreadable record counts as none seen");
        }

        function test_okReport() {
            start("ok");
            compare(usage.entry("claude").weekly.percent, 52);
            compare(usage.entry("codex").weekly.percent, 24);
            verify(usage.claudePresent && usage.codexPresent);
            verify(!usage.degraded("claude") && !usage.degraded("codex"));
            compare(usage.inner("claude").id, "Fable");
            compare(usage.inner("codex"), null);
            compare(usage.helperError, "");
            compare(JSON.parse(config.knownLimits),
                    { claude: [{ id: "Fable", label: "Fable", reported: true }], codex: [], kimi: [], opencode: [], antigravity: [] });
            const found = name => ({ path: "/usr/bin/" + name, chosen: false, problem: "" });
            compare(JSON.parse(config.usageStatus), { claude: { status: "ok", message: "", program: found("claude"), starter: false,
                                                                windows: ["session"] },
                                                      codex: { status: "ok", message: "", program: found("codex"), starter: false,
                                                               windows: ["week"] },
                                                      helperError: "" });
        }

        function test_innerFollowsTheChoice() {
            start("ok");
            config.claudeInnerLimit = "none";
            compare(usage.inner("claude"), null);
            config.claudeInnerLimit = "Fable";
            compare(usage.inner("claude").percent, 78);
            config.claudeInnerLimit = "Sonnet";
            compare(usage.inner("claude"), null, "a picked limit that isn't reported shows none");
        }

        function test_failedPollKeepsTheLastReading() {
            start("ok");
            poll("failed");
            compare(usage.entry("claude").weekly.percent, 52);
            compare(usage.entry("claude").lastError, "rate limited, retrying in 3600 s");
            verify(Math.abs(usage.entry("claude").lastErrorAt - Date.now() / 1000) < 60);
            compare(usage.entry("codex").lastError, "no answer from codex app-server in 20 s");
            // The helper's reason, host and end of its hold come through.
            const claude = usage.entry("claude");
            compare([claude.reason, claude.host], ["rate-limited", "api.anthropic.com"]);
            verify(Math.abs(claude.retryAt - (Date.now() / 1000 + 3600)) < 60, claude.retryAt);
            compare([usage.entry("codex").reason, usage.entry("codex").host], ["timeout", ""]);
            verify(Math.abs(usage.entry("codex").retryAt - (Date.now() / 1000 + 300)) < 60);
            verify(usage.degraded("claude") && usage.degraded("codex"));
            verify(usage.claudePresent && usage.codexPresent, "a failed poll keeps the items");
            // The helper holds a refused provider back itself; the widget
            // never polls sooner than its interval, and watches for a tick a
            // suspend has made late.
            compare(timers().filter(t => t.running).map(t => t.interval), [5 * 60000, 60000]);
            // A failed check can't tell what the plan lets Ringside start,
            // so what the last one said stands.
            compare(JSON.parse(config.usageStatus).claude,
                    { status: "rate_limited", message: "rate limited, retrying in 3600 s",
                      program: { path: "/usr/bin/claude", chosen: false, problem: "" }, starter: false, windows: ["session"] });
            compare(JSON.parse(config.usageStatus).codex.status, "error");
            compare(usage.starter("codex").windows, ["week"]);
            compare(usage.startable("codex"), ["week"]);

            poll("ok");
            verify(!usage.degraded("claude") && !usage.degraded("codex"));
            compare(usage.entry("claude").reason, undefined, "recovery leaves nothing of the failure");
        }

        // Signed out replaces the reading and hides the item. A tool whose
        // first check fails keeps its item, struck, with the failure and no
        // readings, and the settings page learns why.
        function test_signedOutAndMissing() {
            start("signed-out");
            compare(usage.entry("claude").status, "signed_out");
            verify(!usage.claudePresent);
            const codex = usage.entry("codex");
            compare([codex.status, codex.lastError, codex.reason, codex.weekly], ["error", "codex CLI not found", "not-installed", undefined]);
            verify(usage.codexPresent && usage.degraded("codex"));
            compare(JSON.parse(config.usageStatus).codex, { status: "error", message: "codex CLI not found",
                                                            program: { path: "", chosen: false, problem: "" }, starter: false,
                                                            windows: null });

            poll("ok");
            verify(usage.claudePresent && usage.codexPresent);
            poll("signed-out");
            verify(!usage.claudePresent, "signing out hides Claude");
            verify(usage.codexPresent && usage.degraded("codex"), "an error keeps Codex's last reading");
        }

        // Polled with no report yet: shown and loading, with no entry, until
        // the first report, which ends it whatever it says.
        // FakeUsage, told the ids polled with no report yet as `pending`,
        // agrees with this UsageData on what is loading and present.
        function checkTheStandIn(pending) {
            const fake = createTemporaryObject(fakeUsageComponent, root, { pending: pending, entries: usage.entries });
            for (const id of ["claude", "codex"]) {
                compare([fake.loading(id), fake.present(id)], [usage.loading(id), usage.present(id)], id + ": the tests' stand-in agrees");
            }
        }

        function test_loadingUntilTheFirstReport() {
            make("slow", ["claude", "codex"]);
            verify(usage.loading("claude") && usage.loading("codex"));
            verify(usage.claudePresent && usage.codexPresent, "shown while loading");
            compare(usage.entry("claude"), null);
            verify(!usage.degraded("claude"));
            checkTheStandIn(["claude", "codex"]);
            spy("entriesChanged").wait(10000);
            verify(!usage.loading("claude") && !usage.loading("codex"));
            checkTheStandIn(["claude", "codex"]);
            compare(usage.entry("claude").weekly.percent, 52);
            poll("failed");
            verify(!usage.loading("claude") && usage.degraded("claude"), "a later failure doesn't load again");
        }

        function test_initialPollCommandIsRecognized() {
            make("ok", []);
            const initial = usage.helperCommand(["claude", "codex"], "", ["claude", "codex"]);
            compare(initial, "python3 -B " + Shell.quoted(usage.helperPath)
                             + " --proxy-auto --initial-providers claude,codex --credits-providers claude,codex --providers claude,codex");
            compare(usage.polledIds(initial), ["claude", "codex"]);
            compare(usage.startedIds(initial), []);
            compare(usage.starterSet(initial), null);
        }

        function test_refreshDeduplicatesTheInitialPoll() {
            make("slow", []);
            const runs = commands();
            usage.providers = ["claude", "codex"];
            tryCompare(runs, "count", 1, 1000);
            verify(runs.signalArguments[0][0].includes(" --initial-providers claude,codex"));
            usage.refresh();
            compare(runs.count, 1, "the actual startup source is already running");
            tryCompare(usage, "checking", false, 10000);
        }

        function test_firstReportDoesNotStartAnotherPoll() {
            make("slow", []);
            const runs = commands();
            const changes = spy("commandChanged");
            const landed = spy("entriesChanged");
            usage.providers = ["claude", "codex"];
            const command = usage.command;
            changes.clear();
            landed.wait(10000);
            // Let callbacks queued by the report run before counting invocations.
            let settled = false;
            Qt.callLater(() => { settled = true; });
            tryVerify(() => settled);
            compare(usage.command, command);
            compare(changes.count, 0, "answering leaves the command binding stable");
            compare(runs.count, 1, "the final report doesn't start another poll");
        }

        function test_refreshDeduplicatesALaterPoll() {
            start("slow");
            const runs = commands();
            usage.refresh();
            usage.refresh();
            compare(runs.count, 1, "a later poll is also deduplicated");
            compare(runs.signalArguments[0][0], usage.command, "later polls have no startup option");
            tryCompare(usage, "checking", false, 10000);
        }

        function test_onlyNewlyEnabledProvidersGetStartupGrace() {
            start("slow", ["claude"]);
            const runs = commands();
            usage.providers = ["claude", "codex"];
            verify(!usage.loading("claude") && usage.loading("codex"));
            tryCompare(runs, "count", 1, 1000);
            const initial = "python3 -B " + Shell.quoted(usage.helperPath)
                            + " --proxy-auto --initial-providers codex --credits-providers claude,codex --providers claude,codex";
            compare(runs.signalArguments[0][0], initial);
            usage.refresh();
            compare(runs.count, 1);
            tryVerify(() => !usage.checking, 10000);
            compare(usage.answered, ["claude", "codex"]);
            usage.providers = ["claude"];
            compare(usage.answered, ["claude"]);
            usage.providers = ["claude", "codex"];
            verify(usage.loading("codex"));
            tryCompare(runs, "count", 2, 1000);
            compare(runs.signalArguments[1][0], initial, "enabling again starts a new first check");
            tryVerify(() => !usage.checking, 10000);
        }

        function test_startupOptionNeverReachesStarterCommands() {
            make("slow", []);
            const runs = commands();
            usage.providers = ["claude", "codex"];
            tryCompare(runs, "count", 1, 1000);
            verify(usage.loading("claude"));
            usage.setStarter("claude", "session", true);
            compare(runs.count, 2);
            verify(runs.signalArguments[1][0].endsWith(" --providers claude,codex --starter-set claude=session"));
            verify(!runs.signalArguments[1][0].includes("--initial-providers"));
            tryVerify(() => ran(runs, " --start").length === 1, 10000);
            verify(!ran(runs, " --start")[0].includes("--initial-providers"));
            tryVerify(() => runner().connectedSources.length === 0, 10000);
        }

        // A first check that fails keeps the item, with the failure and no
        // readings, as any failed check that can't keep a reading. The
        // next good check fills it in.
        function test_firstCheckFails() {
            start("failed");
            const claude = usage.entry("claude");
            compare([claude.status, claude.lastError, claude.reason, claude.host, claude.weekly],
                    ["rate_limited", "rate limited, retrying in 3600 s", "rate-limited", "api.anthropic.com", undefined]);
            verify(Math.abs(claude.retryAt - (Date.now() / 1000 + 3600)) < 60, claude.retryAt);
            compare([usage.entry("codex").status, usage.entry("codex").reason], ["error", "timeout"]);
            for (const id of ["claude", "codex"]) {
                verify(!usage.loading(id) && usage.present(id) && usage.degraded(id), id);
            }
            compare(JSON.parse(config.usageStatus).codex, { status: "error", message: "no answer from codex app-server in 20 s",
                                                            program: { path: "/usr/bin/codex", chosen: false, problem: "" },
                                                            starter: false, windows: null });
            compare(usage.startable("codex"), ["session", "week"], "not known yet, so as assumed");

            poll("ok");
            compare(usage.entry("claude").weekly.percent, 52);
            compare(usage.entry("claude").lastError, undefined);
            verify(!usage.degraded("claude") && !usage.degraded("codex"));
        }

        // A provider stored as signed out skips the loading look, and a
        // failed check adds nothing for it, so it stays hidden. One that
        // reports signed out goes.
        function test_storedSignedOutSkipsLoading() {
            config = createTemporaryObject(configComponent, data, {
                usageStatus: JSON.stringify({ claude: { status: "signed_out", message: "" }, helperError: "" }) });
            usage = createTemporaryObject(usageComponent, data,
                                          { config: config, helperPath: root.stub("failed"), providers: ["claude", "codex"] });
            verify(!usage.loading("claude") && !usage.claudePresent);
            verify(usage.loading("codex") && usage.codexPresent);
            checkTheStandIn(["codex"]);
            spy("entriesChanged").wait(10000);
            compare(usage.entry("claude"), null);
            verify(!usage.claudePresent && !usage.loading("claude"));
            verify(usage.codexPresent && usage.degraded("codex"));

            usage.providers = ["codex"];
            checkTheStandIn(["codex"]);
            usage.providers = ["claude", "codex"];
            verify(usage.loading("claude"), "turned off and on again, it loads");
            spy("entriesChanged").wait(10000);
            poll("signed-out");
            verify(!usage.claudePresent && !usage.loading("claude"));
            checkTheStandIn(["claude", "codex"]);
        }

        // The helper itself failing on the first check strikes every
        // provider still loading, with its message.
        function test_helperFailureEndsLoading() {
            start("no-python");
            for (const id of ["claude", "codex"]) {
                const e = usage.entry(id);
                verify(!usage.loading(id) && usage.present(id) && usage.degraded(id), id);
                compare([e.lastError, e.reason, e.weekly], ["python3 was not found on the Plasma session's PATH.", "missing", undefined]);
            }
            poll("ok");
            compare(usage.helperError, "");
            verify(!usage.degraded("claude"));
        }

        // A helper run that fails ends the loading of the providers it
        // polled only: Codex, turned on while Claude's run was going, waits
        // for its own.
        function test_helperFailureEndsOnlyItsOwnLoading() {
            make("split", ["claude"]);
            tryCompare(usage, "checking", true, 1000, "Claude's run has started");
            usage.providers = ["claude", "codex"];
            verify(usage.loading("codex"));
            spy("entriesChanged").wait(10000);
            verify(!usage.loading("claude") && usage.degraded("claude"));
            compare(usage.entry("claude").lastError, "The usage helper exited with code 3: boom");
            verify(usage.loading("codex") && usage.codexPresent, "still loading");
            compare(usage.entry("codex"), null);
            spy("entriesChanged").wait(10000);
            verify(!usage.loading("codex") && !usage.degraded("codex"));
            compare(usage.entry("codex").weekly.percent, 24);
        }

        function test_failingHelperKeepsTheReading_data() {
            return [
                { tag: "no python3", scenario: "no-python", message: "python3 was not found on the Plasma session's PATH.",
                  reason: "missing" },
                { tag: "traceback", scenario: "traceback", message: "The usage helper exited with code 1: KeyError: 'weekly'",
                  reason: "helper" },
                { tag: "files", scenario: "files", reason: "files",
                  message: "The usage helper exited with code 1: PermissionError: [Errno 13] Permission denied: '/home/user/.cache/ringside/usage.json'" }
            ];
        }

        function test_failingHelperKeepsTheReading(data) {
            start("ok");
            poll(data.scenario);
            compare(usage.helperError, data.message);
            compare(usage.entry("claude").lastError, data.message);
            const claude = usage.entry("claude");
            compare([claude.reason, claude.host, claude.retryAt], [data.reason, "", claude.lastErrorAt + 300]);
            compare(usage.entry("claude").weekly.percent, 52, "the last reading stays");
            verify(usage.degraded("codex"));
            compare(JSON.parse(config.usageStatus).helperError, data.message);
            compare(JSON.parse(config.usageStatus).claude.status, "ok", "the providers keep their last status");

            poll("ok");
            compare(usage.helperError, "");
            verify(!usage.degraded("claude"));
        }

        function test_failureText_data() {
            return [
                { tag: "crashed", failure: { reason: "crashed", code: 11, detail: "" },
                  message: "The usage helper stopped unexpectedly." },
                { tag: "unreadable", failure: { reason: "unreadable", code: 0, detail: "" },
                  message: "The usage helper's output couldn't be read." },
                { tag: "exited", failure: { reason: "exited", code: 2, detail: "" },
                  message: "The usage helper exited with code 2." }
            ];
        }

        function test_failureText(data) {
            make("ok", []);
            compare(usage.failureText(data.failure), data.message);
        }

        // A check runs from the tick to its report, and the tick is when
        // the next interval counts from.
        function test_checkingWhileTheHelperRuns() {
            const before = Date.now() / 1000;
            make("slow", ["claude", "codex"]);
            const landed = spy("entriesChanged");
            tryVerify(() => usage.checking, 900, "the first check runs");
            verify(usage.lastRun >= before - 1 && usage.lastRun <= Date.now() / 1000, usage.lastRun);
            landed.wait(10000);
            verify(!usage.checking);
        }

        // "Try again" checks at once and counts the next interval from then,
        // so the next tick doesn't follow straight after.
        function test_checkNowRestartsTheInterval() {
            start("ok");
            // As if the last tick ran a minute ago, so the restart shows in
            // lastRun's whole seconds without waiting one out.
            const first = usage.lastRun - 60;
            usage.lastRun = first;
            const landed = spy("entriesChanged");
            usage.checkNow();
            tryVerify(() => usage.lastRun > first, 2000, "the interval starts over");
            landed.wait(10000);
            verify(!usage.checking);
            compare(timers().filter(t => t.running).map(t => t.interval), [5 * 60000]);
        }

        // "Try again" after a connection failure, once the internet has
        // answered since, asks the helper to skip its hold for that provider
        // alone; a second click while it runs adds no check, and the ticks
        // after it ask for no skip.
        function test_checkNowAfterTheInternetIsBack() {
            start("slow");
            const runs = commands();
            const now = usage.nowSeconds();
            usage.lastRun = now - 60;
            usage.entries = {
                claude: Object.assign({}, usage.entry("claude"), { lastError: "x", lastErrorAt: now - 60, reason: "offline",
                                                                  host: "api.anthropic.com", retryAt: now + 240 }),
                codex: Object.assign({}, usage.entry("codex"), { fetchedAt: now - 90 })
            };
            verify(!usage.canRetry("claude", now * 1000), "held, with nothing to show the internet is back");
            usage.answeredAt = now - 30;
            verify(usage.canRetry("claude", now * 1000));
            verify(!usage.backOnline("codex"), "a provider that didn't fail isn't retried");
            usage.checkNow("claude");
            usage.checkNow("claude");
            tryCompare(runs, "count", 1, 2000);
            const retried = runs.signalArguments[0][0];
            verify(retried.endsWith(" --retry-providers claude --credits-providers claude,codex --providers claude,codex"), retried);
            compare(usage.polledIds(retried), ["claude", "codex"]);
            tryCompare(usage, "checking", false, 10000);
            compare(runs.count, 1, "one click, one check");
            usage.refresh();
            tryCompare(runs, "count", 2, 2000);
            compare(runs.signalArguments[1][0], usage.command, "a tick asks for no skip");
            tryCompare(usage, "checking", false, 10000);
        }

        // A click once the hold is over asks for no skip, whatever the
        // internet has done since.
        function test_checkNowAfterTheHoldAsksForNoSkip() {
            start("ok");
            const runs = commands();
            const now = usage.nowSeconds();
            usage.entries = Object.assign({}, usage.entries, {
                claude: Object.assign({}, usage.entry("claude"), { lastError: "x", lastErrorAt: now - 400, reason: "offline",
                                                                  host: "api.anthropic.com", retryAt: now - 100 })
            });
            verify(usage.backOnline("claude"), "Codex has read since");
            usage.checkNow("claude");
            tryCompare(runs, "count", 1, 2000);
            compare(runs.signalArguments[0][0], usage.command);
            tryCompare(usage, "checking", false, 10000);
        }

        // After a suspend the poller's tick is late by the wall clock. While
        // a check has failed, a tick over a minute overdue runs at once, and
        // one that isn't waits.
        function test_overdueTickRunsAfterASuspend() {
            start("ok");
            verify(!timers().some(t => t.interval === 60000 && t.running), "not watched while the checks succeed");
            poll("failed");
            const watch = timers().find(t => t.interval === 60000 && t.running);
            verify(watch !== undefined, "watched while a check has failed");
            const onTime = Date.now() / 1000 - 330;
            usage.lastRun = onTime;
            watch.triggered();
            wait(100);
            compare(usage.lastRun, onTime, "a tick less than a minute late is left alone");
            const landed = spy("entriesChanged");
            usage.lastRun = Date.now() / 1000 - 400;
            watch.triggered();
            tryVerify(() => Math.abs(usage.lastRun - Date.now() / 1000) < 2, 2000, "the overdue tick runs");
            landed.wait(10000);
            poll("ok");
            verify(!watch.running, "not watched once the checks succeed");
        }

        // A new interval starts counting when it is set.
        function test_newIntervalCountsFromNow() {
            start("ok");
            usage.lastRun = 1000;
            config.usageRefreshMinutes = 15;
            verify(Math.abs(usage.lastRun - Date.now() / 1000) < 2, usage.lastRun);
            compare(timers().filter(t => t.running).map(t => t.interval), [15 * 60000]);
        }

        // The first tick once the helper's hold is over; a hold set by the
        // check a tick ran is over by the tick one interval on.
        function test_nextCheck_data() {
            return [
                { tag: "no hold", minutes: 5, retryAt: undefined, next: 300 },
                { tag: "the tick's own hold", minutes: 5, retryAt: 302, next: 300 },
                { tag: "a hold ending 9 s past the tick", minutes: 5, retryAt: 309, next: 300 },
                { tag: "a hold ending 11 s past the tick", minutes: 5, retryAt: 311, next: 600 },
                { tag: "on a tick", minutes: 5, retryAt: 3000, next: 3000 },
                { tag: "between ticks", minutes: 5, retryAt: 3100, next: 3300 },
                { tag: "longer interval", minutes: 15, retryAt: 302, next: 900 },
                { tag: "rate limit past a long tick", minutes: 15, retryAt: 1000, next: 1800 },
                { tag: "hold long over", minutes: 15, retryAt: -5000, next: 900 }
            ];
        }

        function test_nextCheck(data) {
            make("ok", []);
            config.usageRefreshMinutes = data.minutes;
            usage.lastRun = 10000;
            usage.entries = { claude: { status: "ok", lastError: "x", lastErrorAt: 10000,
                                        retryAt: data.retryAt === undefined ? undefined : 10000 + data.retryAt } };
            compare(usage.nextCheck("claude"), 10000 + data.next);
            const fake = createTemporaryObject(fakeUsageComponent, root, { refreshMinutes: data.minutes, lastRun: 10000,
                                                                          entries: usage.entries });
            compare(fake.nextCheck("claude"), 10000 + data.next, "the tests' stand-in agrees");
        }

        // Only when a check would really ask: the hold is over, none runs,
        // the next tick is over a minute away, and the helper can read its
        // files. At the default five minutes the hold ends with the tick.
        function test_canRetry_data() {
            return [
                { tag: "hold over", ran: 400, retryAt: -100, can: true },
                { tag: "held", ran: 400, retryAt: 100, can: false },
                { tag: "rate limited", ran: 400, retryAt: 3000, reason: "rate-limited", can: false },
                { tag: "files", ran: 400, retryAt: -100, reason: "files", can: false },
                { tag: "no python3", ran: 400, retryAt: -100, reason: "missing", can: false },
                { tag: "lock busy", ran: 400, retryAt: -100, reason: "busy", can: false },
                { tag: "not installed", ran: 400, retryAt: -100, reason: "not-installed", can: false },
                { tag: "chosen program can't run", ran: 400, retryAt: -100, reason: "program", can: false },
                { tag: "hold ends now", ran: 400, retryAt: 0, can: true },
                { tag: "tick exactly a minute away", ran: 840, retryAt: -100, can: false },
                { tag: "helper", ran: 400, retryAt: -100, reason: "helper", can: true },
                { tag: "checking", ran: 400, retryAt: -100, checking: true, can: false },
                { tag: "tick within a minute", ran: 850, retryAt: -100, can: false },
                { tag: "tick a minute and more away", ran: 830, retryAt: -100, can: true },
                { tag: "not failed", ran: 400, retryAt: -100, ok: true, can: false },
                { tag: "five minutes", minutes: 5, ran: 60, retryAt: 240, can: false },
                // A connection failure once the internet has answered since
                // skips the helper's own hold, and nothing else does.
                { tag: "offline, Codex read since", minutes: 5, ran: 60, retryAt: 240, codexAt: -30, can: true },
                { tag: "offline, address found since", minutes: 5, ran: 60, retryAt: 240, answered: -30, can: true },
                { tag: "timeout, Codex read since", minutes: 5, ran: 60, retryAt: 240, reason: "timeout", codexAt: -30, can: true },
                { tag: "Codex read in the same second", minutes: 5, ran: 60, retryAt: 240, codexAt: -60, can: false },
                { tag: "Codex read before the failure", minutes: 5, ran: 60, retryAt: 240, codexAt: -90, can: false },
                { tag: "Codex failed since", minutes: 5, ran: 60, retryAt: 240, codexAt: -30, codexFailed: true, can: false },
                { tag: "address found before the failure", minutes: 5, ran: 60, retryAt: 240, answered: -90, can: false },
                { tag: "rate limited, internet back", ran: 400, retryAt: 3000, reason: "rate-limited", codexAt: -30, can: false },
                { tag: "server error, internet back", minutes: 5, ran: 60, retryAt: 240, reason: "server", codexAt: -30, can: false },
                { tag: "helper, internet back", minutes: 5, ran: 60, retryAt: 240, reason: "helper", answered: -30, can: false },
                { tag: "not installed, internet back", ran: 400, retryAt: 100, reason: "not-installed", codexAt: -30, can: false },
                { tag: "lock busy, internet back", ran: 400, retryAt: 100, reason: "busy", codexAt: -30, can: false },
                { tag: "internet back, checking", minutes: 5, ran: 60, retryAt: 240, codexAt: -30, checking: true, can: false },
                { tag: "internet back, tick within a minute", minutes: 5, ran: 250, retryAt: 50, codexAt: -30, can: false },
                { tag: "first check failed, internet back", minutes: 5, ran: 60, retryAt: 240, codexAt: -30, noReading: true, can: true }
            ];
        }

        function test_canRetry(data) {
            make("ok", []);
            // Whole seconds, so the edges compare exactly.
            const now = Math.floor(Date.now() / 1000);
            config.usageRefreshMinutes = data.minutes ?? 15;
            usage.lastRun = now - data.ran;
            usage.checking = data.checking ?? false;
            usage.answeredAt = data.answered === undefined ? NaN : now + data.answered;
            const entry = { status: data.noReading ? "error" : "ok", retryAt: now + data.retryAt, reason: data.reason ?? "offline" };
            const entries = { claude: data.ok ? entry : Object.assign(entry, { lastError: "x", lastErrorAt: now - data.ran }) };
            if (data.codexAt !== undefined) {
                entries.codex = { status: "ok", fetchedAt: now + data.codexAt };
                if (data.codexFailed) {
                    Object.assign(entries.codex, { lastError: "y", lastErrorAt: now - 10, reason: "offline", retryAt: now + 290 });
                }
            }
            usage.entries = entries;
            compare(usage.canRetry("claude", now * 1000), data.can);
            if (data.codexAt === undefined) {
                compare(usage.canRetry("codex", now * 1000), false, "no entry, nothing to retry");
            }
            const fake = createTemporaryObject(fakeUsageComponent, root, { refreshMinutes: config.usageRefreshMinutes,
                                                                          lastRun: usage.lastRun, checking: usage.checking,
                                                                          entries: usage.entries, answeredAt: usage.answeredAt });
            compare(fake.canRetry("claude", now * 1000), data.can, "the tests' stand-in agrees");
        }

        // A failed check's reading is kept, in grey, while it is under two
        // check intervals old and its week runs; then it is struck, as is
        // a first check that failed with no reading. Nothing that hasn't
        // failed is struck.
        function test_struck_data() {
            return [
                { tag: "first failure", age: 60, minutes: 5, struck: false },
                { tag: "under two intervals", age: 599, minutes: 5, struck: false },
                { tag: "two intervals", age: 600, minutes: 5, struck: true },
                { tag: "under two longer intervals", age: 7199, minutes: 60, struck: false },
                { tag: "two longer intervals", age: 7200, minutes: 60, struck: true },
                { tag: "the week has reset", age: 60, minutes: 5, reset: true, struck: true },
                { tag: "no reading", minutes: 5, struck: true },
                { tag: "not failed", age: 3600, minutes: 5, ok: true, struck: false }
            ];
        }

        function test_struck(data) {
            make("ok", []);
            const now = Math.floor(Date.now() / 1000);
            config.usageRefreshMinutes = data.minutes;
            const entry = { status: data.age === undefined ? "error" : "ok" };
            if (data.age !== undefined) {
                Object.assign(entry, { fetchedAt: now - data.age, scoped: [],
                                       weekly: { percent: 52, resetsAt: now + (data.reset ? -60 : 86400), windowSeconds: 7 * 86400 } });
            }
            if (!data.ok) {
                Object.assign(entry, { lastError: "x", lastErrorAt: now, reason: "offline", retryAt: now + 300 });
            }
            usage.entries = { claude: entry };
            compare(usage.struck("claude", now * 1000), data.struck);
            compare(usage.struck("codex", now * 1000), false, "no entry, nothing struck");
            const fake = createTemporaryObject(fakeUsageComponent, root, { refreshMinutes: data.minutes, entries: usage.entries });
            compare(fake.struck("claude", now * 1000), data.struck, "the tests' stand-in agrees");
        }

        // Shown from the start, while loading, so the first report changes
        // nothing.
        function test_presentNotifiesOnlyWhenItFlips() {
            make("ok", ["claude", "codex"]);
            verify(usage.claudePresent && usage.codexPresent);
            const claude = spy("claudePresentChanged");
            const codex = spy("codexPresentChanged");
            spy("entriesChanged").wait(10000);
            poll("ok");
            poll("failed");
            poll("ok");
            compare(claude.count, 0, "polls that keep Claude shown don't notify");
            compare(codex.count, 0);
            poll("signed-out");
            compare(claude.count, 1);
            compare(codex.count, 0, "Codex keeps its reading");
        }

        function test_configWrittenOnlyOnChange() {
            start("ok");
            compare(config.knownLimitsWrites, 1);
            compare(config.usageStatusWrites, 1);
            poll("ok");
            compare(config.knownLimitsWrites, 1);
            compare(config.usageStatusWrites, 1);

            // A picked limit that isn't reported stays on offer, marked.
            config.claudeInnerLimit = "Haiku";
            compare(config.knownLimitsWrites, 2);
            compare(JSON.parse(config.knownLimits).claude[1], { id: "Haiku", label: "Haiku", reported: false });
            config.claudeInnerLimit = "";
            compare(config.knownLimitsWrites, 3);
            config.codexInnerLimit = "none";
            compare(config.knownLimitsWrites, 3, "no change to what is on offer");

            poll("failed");
            compare(config.usageStatusWrites, 2);
            poll("failed");
            compare(config.usageStatusWrites, 2);
            compare(config.knownLimitsWrites, 3, "a failed poll keeps the limits on offer");

            poll("reset");
            compare(config.knownLimitsWrites, 4);
            compare(JSON.parse(config.knownLimits).claude.map(l => l.id), ["Fable", "Sonnet"]);
        }

        function test_resetsArriveBeforeTheReadings() {
            start("ok");
            const seen = [];
            const listener = events => seen.push({ events: events, percent: usage.entry("claude").weekly.percent });
            usage.resetsDetected.connect(listener);
            poll("reset");
            usage.resetsDetected.disconnect(listener);
            compare(seen.length, 1);
            compare(seen[0].percent, 52, "sent while the old reading is still there");
            compare(seen[0].events, { "claude.weekly": { from: 52, early: true },
                                      "claude.scoped.Fable": { from: 78, early: true } });
            compare(usage.entry("claude").weekly.percent, 3);
        }

        function test_noProvidersPollsNothing() {
            make("ok", []);
            verify(timers().every(t => !t.running));
            compare(usage.command, "");
            const runs = commands();
            wait(0);
            compare(runs.count, 0, "no helper is queued without providers");
            compare(usage.entries, {});
            compare(config.knownLimitsWrites + config.usageStatusWrites, 0);

            const landed = spy("entriesChanged");
            usage.providers = ["codex"];
            verify(usage.loading("codex") && usage.codexPresent, "loading once turned on");
            verify(!usage.loading("claude"), "not polled, not loading");
            landed.wait(10000);
            verify(!usage.loading("codex"));
            compare(Object.keys(usage.entries), ["codex"]);
            verify(!usage.claudePresent && usage.codexPresent);
        }

        function test_droppedProvidersGoAtOnce() {
            start("ok");
            usage.providers = ["claude"];
            compare(Object.keys(usage.entries), ["claude"]);
            verify(!usage.codexPresent);
            compare(Object.keys(JSON.parse(config.usageStatus)), ["claude", "helperError"]);
            spy("entriesChanged").wait(10000);
            compare(Object.keys(usage.entries), ["claude"], "the next report adds nothing unasked");
        }

        function test_commandQuotesThePathAndKnownIds() {
            make("ok", []);
            usage.helperPath = "/nonexistent/it's/usage.py";
            compare(usage.command, "");
            usage.providers = ["codex", "cpu", "claude", "bogus"];
            compare(usage.command, "python3 -B '/nonexistent/it'\\''s/usage.py' --proxy-auto --credits-providers claude,codex --providers claude,codex");
            // python3 can't open it; the helper failure says so.
            tryVerify(() => usage.helperError.startsWith("The usage helper exited with code 2"), 10000, usage.helperError);
        }

        function test_poolChangesClearOldReadingsWithoutResetOrStart() {
            start("ok", ["claude", "codex"]);
            const now = usage.nowSeconds();
            const pooled = PoolStates.example(now);
            pooled.starter = { enabled: true, on: ["session"], state: "waiting", next: now, windows: ["session"] };
            const resets = spy("resetsDetected");
            usage.merge({ providers: { claude: pooled } });
            compare(usage.entry("claude").weekly.percent, 58.5);
            compare(usage.starter("claude").next, null);
            verify(!starterTick().running);
            verify(!usage.draining("claude", "weekly", now * 1000));
            compare(usage.earlyReset("claude", now * 1000), null);

            const replacement = { source: "cliproxyapi", pool: "replacement", status: "error", accounts: [{ state: "unavailable" }] };
            usage.merge({ providers: { claude: replacement } });
            compare(usage.entry("claude").weekly, undefined, "roster failure cannot retain the previous pool");
            compare(resets.count, 0);

            config.proxyUrl = "http://127.0.0.1:8320";
            config.proxyKeyFile = "/tmp/a hub key";
            config.proxyKimiRegion = "china";
            config.claudeUsageSource = "direct";
            compare(usage.entry("claude"), null, "a choice clears the last account source before the helper answers");
            verify(!usage.starterPaused("claude"), "the previous pool no longer supplies the starter");
            const command = usage.helperCommand(["codex", "claude"], " --start");
            verify(command.includes(" --proxy-auto --proxy-url 'http://127.0.0.1:8320'"));
            verify(command.includes(" --proxy-key-file '/tmp/a hub key' --direct-providers claude --proxy-kimi-region 'china'"));
            compare(usage.startedIds(command), ["codex", "claude"]);
            tryVerify(() => usage.entry("claude")?.weekly?.percent === 52);
        }

        function test_proxyConfigurationDiscardsInflightPoolReport() {
            make("proxy-route", []);
            const runs = commands();
            usage.providers = ["claude"];
            tryCompare(runs, "count", 1);
            config.claudeUsageSource = "direct";
            tryVerify(() => usage.entry("claude")?.weekly?.percent === 23);
            tryCompare(usage, "checking", false);
            compare(runs.count, 2);
            compare(usage.entry("claude").status, "ok");
            compare(usage.entry("claude").source, undefined);
            compare(usage.entry("claude").weekly.percent, 23);
        }

        function test_poolRouteKeepsQueuedStarterOff() {
            start("starter-slow-set");
            const run = commands();
            usage.setStarter("codex", "week", true);
            usage.setStarter("claude", "session", false);
            compare(usage.starterWanted.claude, "");
            compare(ran(run, " --starter-set claude=off"), []);
            config.proxyUrl = "http://127.0.0.1:8320";

            tryVerify(() => usage.entry("claude")?.source === "cliproxyapi");
            tryVerify(() => ran(run, " --starter-switch-only --starter-set claude=off").length === 1);
            tryVerify(() => usage.starterWanted.claude === undefined && runner().connectedSources.length === 0);
            verify(!usage.starterOn("claude", "session"));
            verify(usage.starterPaused("claude"));
            compare(usage.entry("claude").source, "cliproxyapi", "a switch-only report keeps pooled usage intact");
        }

        function test_poolRouteQueuesStarterReductionUntilDirect() {
            start("starter-slow-set");
            const run = commands();
            usage.starters = Object.assign({}, usage.starters, { codex: {
                enabled: true, on: ["session", "week"], windows: ["session", "week"],
                state: "waiting", next: usage.nowSeconds()
            } });
            usage.setStarter("claude", "session", false);
            usage.setStarter("codex", "week", false);
            config.proxyUrl = "http://127.0.0.1:8320";
            tryVerify(() => usage.entry("codex")?.source === "cliproxyapi" && runner().connectedSources.length === 0);
            compare(usage.starterWanted.codex, "session");
            compare(ran(run, " --starter-set codex=session"), []);
            compare(ran(run, " --start"), []);

            config.codexUsageSource = "direct";
            tryVerify(() => ran(run, " --starter-set codex=session").length === 1);
            compare(ran(run, " --start"), []);
            tryVerify(() => usage.starterWanted.codex === undefined && runner().connectedSources.length === 0);
            const order = run.signalArguments.map(args => args[0]);
            verify(order.findIndex(command => command.endsWith(" --starter-set codex=session"))
                < order.findIndex(command => command.endsWith(" --providers codex --start")));
        }

        // Paths a shell would take apart or run: spaces, both quotes, $,
        // backticks, a command substitution, a glob, a newline, and words
        // that look like the helper's own flags and the ends the widget
        // reads a run's ids and mode from. A shell that ran the command
        // substitution would write the canary file.
        readonly property string canary: decodeURIComponent(StandardPaths.writableLocation(StandardPaths.TempLocation).toString()
                                                            .replace(/^file:\/\//, "")) + "/ringside-pwned-" + Date.now()
        readonly property var nastyPaths: [
            "/opt/my tools/codex",
            "/tmp/it's here/codex",
            "/tmp/\"quoted\"/$HOME/`id`/$(echo pwned > " + canary + ")/codex",
            "/tmp/a;b&&c|d>e<f*?[x]~/{1,2}/codex\\",
            "/tmp/line\nbreak/codex",
            "/tmp/' --starter-set claude=session --providers claude,codex --start '/codex"
        ]

        // Every run passes each chosen program as one quoted word before
        // --providers, so a path never reads as the run's ids or mode.
        function test_commandPassesTheChosenPrograms() {
            make("ok", []);
            usage.helperPath = "/x/usage.py";
            config.codexProgram = "~/bin/codex";
            usage.providers = ["claude", "codex"];
            compare(usage.command, "python3 -B '/x/usage.py' --program 'codex=~/bin/codex' --proxy-auto --credits-providers claude,codex --providers claude,codex");
            config.claudeProgram = "/opt/it's/claude";
            compare(usage.helperCommand(["claude"], " --start"),
                    "python3 -B '/x/usage.py' --program 'claude=/opt/it'\\''s/claude' --proxy-auto --providers claude --start");
            compare(usage.helperCommand(usage.ids, " --starter-set codex=week"),
                    "python3 -B '/x/usage.py' --program 'claude=/opt/it'\\''s/claude' --program 'codex=~/bin/codex'"
                    + " --proxy-auto --providers claude,codex --starter-set codex=week");
            // Only the providers a run is for.
            compare(usage.helperCommand(["codex"], ""), "python3 -B '/x/usage.py' --program 'codex=~/bin/codex' --proxy-auto --credits-providers codex --providers codex");
            config.codexProgram = "";
            compare(usage.helperCommand(["codex"], ""), "python3 -B '/x/usage.py' --proxy-auto --credits-providers codex --providers codex");
        }

        // Each path reaches the helper exactly as chosen, through whatever
        // the executable engine hands the line to: the stub reports back
        // what it was given, and a shell that read any of it would have
        // changed it. A new path also checks at once, as Apply does.
        function test_nastyProgramPathsReachTheHelperIntact() {
            start("ok");
            const runs = commands();
            for (const path of nastyPaths) {
                const landed = spy("statusesChanged");
                config.codexProgram = path;
                landed.wait(10000);
                compare(usage.statuses.codex.program, { path: path, chosen: true, problem: "" }, path);
                compare(usage.statuses.claude.program.chosen, false, "claude's program, unchosen, isn't passed");
                compare(JSON.parse(config.usageStatus).codex.program.path, path);
            }
            compare(runs.count, nastyPaths.length, "one check per change, none waiting for the timer");
            compare(runs.signalArguments.map(a => a[0]), nastyPaths.map(path => "python3 -B " + Shell.quoted(usage.helperPath)
                + " --program '" + ("codex=" + path).replace(/'/g, "'\\''") + "' --proxy-auto --credits-providers claude,codex --providers claude,codex"));
            // A starter run passes them too, and is still read as one.
            const polled = spy("statusesChanged");
            config.claudeProgram = nastyPaths[5];
            polled.wait(10000);
            const landed = spy("startersChanged");
            runner().connectSource(usage.helperCommand(["claude"], " --start"));
            landed.wait(10000);
            compare(usage.starters.claude.state, "confirming");
            compare(usage.statuses.claude.program.path, nastyPaths[5]);
            const read = path => {
                const request = new XMLHttpRequest();
                request.open("GET", "file://" + encodeURI(path), false);
                request.send();
                return request.responseText;
            };
            verify(read(root.stub("ok")) !== "", "a file read; set QML_XHR_ALLOW_FILE_READ=1");
            compare(read(canary), "", "no shell ran the command substitution");
        }

        // What the settings page reads of each provider: its program as the
        // helper reported it, and whether its starter is on.
        function test_statusCarriesProgramAndStarter() {
            start("starter");
            const status = JSON.parse(config.usageStatus);
            compare(status.claude.starter, true);
            compare(status.codex.starter, false);
            compare(status.claude.program, { path: "/usr/bin/claude", chosen: false, problem: "" });
        }

        function runner() {
            return usage.resources.find(r => r.engine === "executable");
        }

        // The helper commands run from now on, in order.
        function commands() {
            return createTemporaryObject(spyComponent, data, { target: runner(), signalName: "sourceConnected" });
        }

        function ran(spy, suffix) {
            return spy.signalArguments.map(a => a[0]).filter(c => c.endsWith(suffix));
        }

        function starterTick() {
            return timers().find(t => t.objectName === "starterTimer");
        }

        // Move the reported deadline to now instead of waiting for real seconds.
        function makeDue(id) {
            const next = usage.nowSeconds();
            usage.starters = Object.assign({}, usage.starters, { [id]: Object.assign({}, usage.starters[id], { next: next }) });
            return usage.starter(id).next;
        }

        function test_startersFromEveryReport() {
            start("starter");
            compare(usage.starter("claude").state, "waiting");
            verify(usage.starterOn("claude", "session"));
            compare(usage.starter("codex"), { enabled: false, on: [], windows: ["week"], state: "off", at: null, next: null, reason: null });
            verify(!usage.starterOn("codex", "week"));
            // A failed or rate-limited check keeps the last reading but
            // still takes the starter it reports.
            usage.starters = Object.assign({}, usage.starters, { codex: { enabled: true, on: ["week"], state: "started", at: null, next: null, reason: null } });
            poll("failed");
            compare(usage.starter("claude").state, "off");
            verify(usage.degraded("claude"));
            compare(usage.entry("codex").status, "ok", "the reading before the failure");
            compare(usage.starter("codex").state, "off");
        }

        function test_starterTickOnlyWhileOneIsOn() {
            start("ok");
            verify(!starterTick().running, "every starter is off");
            poll("starter");
            verify(starterTick().running);
        }

        function test_providerStarterSwitchDisablesOnlyThatProvider() {
            start("starter", ["claude"]);
            const run = commands();
            config.codexSessionStarter = false;
            verify(!usage.starterEnabled("codex"));
            verify(usage.starterEnabled("claude"), "Claude's setting is independent");
            compare(usage.starterWanted, {}, "the provider off doesn't queue another write");
            const off = " --starter-set codex=off";
            compare(ran(run, off), [usage.helperCommand(["codex"], " --starter-switch-only" + off)],
                    "one run turns off Codex, hidden in this widget, without touching Claude");
            verify(starterTick().running, "Claude's starter timer is untouched");
            starterTick().triggered();
            compare(ran(run, " --start"), [], "no start is due");
            tryVerify(() => usage.starterDisableRunning.codex === false, 10000);
            compare(run.count, 1, "no second provider write follows");
            compare(usage.starter("claude").state, "waiting", "Claude's starter stays on");
            usage.setStarter("codex", "week", true);
            compare(run.count, 1, "Codex can't be switched on while its setting is disabled");
        }

        function test_providerStarterSwitchLeavesTheOtherProviderAvailable() {
            start("starter");
            const run = commands();
            config.claudeSessionStarter = false;
            tryVerify(() => usage.starter("claude").state === "off", 10000);
            verify(usage.starterEnabled("codex"));
            usage.setStarter("codex", "week", true);
            compare(ran(run, " --starter-set codex=week"), [usage.helperCommand(["claude", "codex"], " --starter-set codex=week")],
                    "OpenAI can still opt in after Claude is disabled");
            tryVerify(() => usage.starter("codex").enabled, 10000);
        }

        function test_providerStarterSwitchesBothCompleteOnce() {
            start("starter-slow-set");
            const run = commands();
            usage.starters = Object.assign({}, usage.starters, {
                codex: { enabled: true, on: ["week"], state: "waiting", at: null, next: usage.nowSeconds() + 3600, reason: null }
            });
            config.claudeSessionStarter = false;
            config.codexSessionStarter = false;
            const claude = " --starter-set claude=off";
            const codex = " --starter-set codex=off";
            tryVerify(() => ran(run, claude).length === 1 && ran(run, codex).length === 1, 20000);
            tryVerify(() => usage.starterDisableRunning.claude === false && usage.starterDisableRunning.codex === false, 10000);
            const retry = timers().find(t => t.objectName === "starterDisableTimer");
            retry.triggered();
            retry.triggered();
            compare(ran(run, claude).length, 1, "Claude's completed off isn't repeated");
            compare(ran(run, codex).length, 1, "Codex's off isn't starved");
        }

        function test_providerStarterSwitchOtherProviderOptInFollowsOff() {
            start("starter-slow-set");
            const run = commands();
            config.claudeSessionStarter = false;
            usage.setStarter("codex", "week", true);
            tryVerify(() => ran(run, " --starter-set codex=week").length === 1, 10000);
            tryVerify(() => usage.starter("codex").enabled, 10000);
        }

        function test_providerStarterSwitchFailureDoesNotBlockOtherProvider() {
            start("starter-stuck");
            const run = commands();
            config.claudeSessionStarter = false;
            tryVerify(() => usage.starterDisablePending.claude === true, 10000);
            usage.setStarter("codex", "week", true);
            compare(ran(run, " --starter-set codex=week").length, 1,
                    "OpenAI can opt in while Claude's off is waiting to retry");
            tryVerify(() => Object.keys(usage.starterWanted).length === 0, 10000);
            compare(usage.starter("codex").reason, "switch");
            verify(usage.starterDisablePending.claude === true);
        }

        function test_providerStarterSwitchWaitsForEarlierWrite() {
            start("starter-slow-set");
            const run = commands();
            const off = " --starter-set codex=off";
            usage.setStarter("codex", "week", true);
            config.codexSessionStarter = false;
            compare(ran(run, off), [], "the earlier on keeps its place before the provider off");
            tryVerify(() => ran(run, off).length === 1, 10000);
            tryVerify(() => usage.starter("codex").state === "off", 10000);
            compare(ran(run, off).length, 1, "no later on overwrites the provider off");
        }

        function test_providerStarterSwitchReenabledOffCompletesBeforeNewOn() {
            start("starter-slow-set");
            const run = commands();
            const off = " --starter-set codex=off";
            const on = " --starter-set codex=week";
            config.codexSessionStarter = false;
            config.codexSessionStarter = true;
            usage.setStarter("codex", "week", true);
            compare(ran(run, on), [], "the new opt-in waits for the provider off");
            tryVerify(() => ran(run, on).length === 1, 10000);
            compare(ran(run, off).length, 1);
            const commandsInOrder = run.signalArguments.map(a => a[0]);
            verify(commandsInOrder.findIndex(c => c.endsWith(off)) < commandsInOrder.findIndex(c => c.endsWith(on)));
            tryVerify(() => usage.starter("codex").enabled, 10000);
        }

        function test_providerStarterSwitchReenableDoesNotCancelPendingOff() {
            start("starter-slow-set");
            const run = commands();
            const off = " --starter-set codex=off";
            const on = " --starter-set codex=week";
            usage.setStarter("codex", "week", true);
            config.codexSessionStarter = false;
            config.codexSessionStarter = true;
            tryVerify(() => ran(run, off).length === 1, 10000);
            tryVerify(() => usage.starter("codex").state === "off", 10000);
            compare(ran(run, on).length, 1, "only the earlier on ran; re-enabling didn't cancel the provider off");
        }

        function test_providerStarterSwitchNewOnSurvivesEarlierSameProviderOn() {
            start("starter-slow-set");
            const run = commands();
            const off = " --starter-set codex=off";
            const on = " --starter-set codex=week";
            usage.setStarter("codex", "week", true);
            config.codexSessionStarter = false;
            config.codexSessionStarter = true;
            usage.setStarter("codex", "week", true);
            tryVerify(() => ran(run, off).length === 1, 10000);
            tryVerify(() => ran(run, on).length === 2, 10000);
            const commandsInOrder = run.signalArguments.map(a => a[0]);
            const firstOn = commandsInOrder.findIndex(c => c.endsWith(on));
            const sharedOff = commandsInOrder.findIndex(c => c.endsWith(off));
            const secondOn = commandsInOrder.findIndex((c, index) => c.endsWith(on) && index > firstOn);
            verify(firstOn < sharedOff && sharedOff < secondOn, "the newer opt-in runs after the provider off");
            tryVerify(() => usage.starter("codex").enabled, 10000);
            compare(usage.starterWanted, {});
        }

        function test_providerStarterSwitchFailureIsShownAndRetried() {
            start("starter-stuck");
            const run = commands();
            const off = " --starter-set claude=off";
            config.claudeSessionStarter = false;
            tryVerify(() => usage.starter("claude").reason === "switch", 10000);
            verify(usage.starter("claude").error !== "");
            verify(usage.starterDisablePending.claude === true);
            verify(usage.starterDisableRetryAt.claude > usage.nowSeconds());
            compare(ran(run, off).length, 1, "a failed write doesn't retry immediately");
            usage.starterDisableRetryAt = Object.assign({}, usage.starterDisableRetryAt, { claude: usage.nowSeconds() });
            usage.disableStarters("claude");
            compare(ran(run, off).length, 2, "the failed provider off is retried");
            tryVerify(() => usage.starterDisableRunning.claude === false, 10000);
        }

        // --start runs once the starter's time has come, not before, and
        // never twice at once.
        function test_startRunsOnceWhenDue() {
            start("starter");
            const run = commands();
            starterTick().triggered();
            compare(ran(run, " --start"), [], "not due yet");
            const due = makeDue("claude");
            tryVerify(() => Date.now() / 1000 >= due, 5000);
            starterTick().triggered();
            // Codex comes due too while Claude's start runs: it waits for
            // the next tick rather than starting beside it.
            usage.starters = Object.assign({}, usage.starters, { codex: { enabled: true, on: ["week"], state: "waiting", at: null, next: due, reason: null } });
            starterTick().triggered();
            compare(ran(run, " --start"), [usage.helperCommand(["claude"], " --start")]);
            tryVerify(() => usage.starter("claude").state === "confirming", 10000);
            starterTick().triggered();
            compare(ran(run, " --start"), [usage.helperCommand(["claude"], " --start"), usage.helperCommand(["codex"], " --start")],
                    "Claude's confirmation isn't due yet; Codex is");
            tryVerify(() => runner().connectedSources.length === 0, 10000);
        }

        // A switch turned off while its starter is due starts nothing, even
        // before the helper has written the change.
        function test_switchedOffStartsNothing() {
            start("starter-slow-set");
            const run = commands();
            const due = makeDue("claude");
            tryVerify(() => Date.now() / 1000 >= due, 5000);
            usage.setStarter("claude", "session", false);
            starterTick().triggered();
            compare(ran(run, " --start"), [], "the switch is off");
            tryVerify(() => Object.keys(usage.starterWanted).length === 0, 10000);
            starterTick().triggered();
            compare(ran(run, " --start"), [], "the helper reports it off");
        }

        // A due start waits for a switch change being written, so the two
        // never run at once, and runs as soon as it lands, with the starter
        // just switched on, which is due at once.
        function test_startWaitsForASwitchChange() {
            start("starter-slow-set");
            const run = commands();
            const due = makeDue("claude");
            tryVerify(() => Date.now() / 1000 >= due, 5000);
            usage.setStarter("codex", "week", true);
            starterTick().triggered();
            compare(ran(run, " --start"), [], "a switch change is being written");
            tryVerify(() => ran(run, " --start").length === 1, 10000);
            compare(ran(run, " --start"), [usage.helperCommand(["claude", "codex"], " --start")]);
            verify(!runner().connectedSources.some(c => c.includes("--starter-set")));
            tryVerify(() => runner().connectedSources.length === 0, 10000);
        }

        // A --start that fails leaves the readings alone and says so only in
        // the starter's status. It runs again five minutes later, then ten,
        // twenty and so on up to five hours, not on every tick, and a report
        // that moves the starter on ends it.
        function test_failedStartBacksOff() {
            start("starter-start-fails");
            const run = commands();
            const due = makeDue("claude");
            tryVerify(() => Date.now() / 1000 >= due, 5000);
            starterTick().triggered();
            compare(ran(run, " --start").length, 1);
            tryVerify(() => usage.starter("claude").state === "failed", 10000);
            const failed = usage.starter("claude");
            compare(failed.reason, "helper");
            compare(failed.error, "The usage helper exited with code 1: RuntimeError: boom");
            compare(failed.next - failed.at, 300);
            verify(!usage.degraded("claude") && !usage.degraded("codex"), "the readings carry no failure");
            compare(usage.helperError, "");
            compare(usage.starter("codex").state, "off");
            starterTick().triggered();
            compare(ran(run, " --start").length, 1, "not before the retry");

            const retry = count => {
                const before = count ?? usage.startFailures.claude.count;
                usage.startFailures = { claude: Object.assign({}, usage.startFailures.claude,
                                                              { retryAt: Date.now() / 1000 - 1, count: before }) };
                const runs = ran(run, " --start").length;
                starterTick().triggered();
                compare(ran(run, " --start").length, runs + 1, "the retry is due");
                tryVerify(() => usage.startFailures.claude.count === before + 1, 10000);
                return usage.starter("claude").next - usage.starter("claude").at;
            };
            compare(retry(), 600);
            compare(retry(), 1200);
            compare(retry(6), 5 * 3600);
            compare(retry(), 5 * 3600);

            poll("starter");
            compare(usage.starter("claude").reason, "helper", "still waiting, before the retry");
            usage.startFailures = { claude: Object.assign({}, usage.startFailures.claude, { retryAt: Date.now() / 1000 - 1 }) };
            starterTick().triggered();
            tryVerify(() => usage.starter("claude").state === "confirming", 10000);
            compare(usage.startFailures, {});
        }

        // A --start that reports but leaves the starter due, or leaves it
        // out, backs off as a failed one does rather than running on every
        // tick. The readings it brings are taken.
        function test_startLeftDueBacksOff() {
            start("starter");
            const due = makeDue("claude");
            tryVerify(() => Date.now() / 1000 >= due, 5000);
            const command = usage.helperCommand(["claude"], " --start");
            const answer = providers => runner().newData(command, { "exit code": 0, "exit status": 0, stderr: "",
                                                                    stdout: JSON.stringify({ fetchedAt: due, providers: providers }) });
            const stuck = { enabled: true, on: ["session"], state: "waiting", at: null, next: due, reason: null };
            answer({ claude: Object.assign({}, usage.entry("claude"), { starter: stuck }) });
            const failed = usage.starter("claude");
            compare([failed.state, failed.reason, failed.error], ["failed", "helper", ""]);
            compare(failed.next - failed.at, 300);
            verify(!usage.degraded("claude"));
            compare(usage.helperError, "");
            const run = commands();
            starterTick().triggered();
            compare(ran(run, " --start"), [], "not before the retry");

            answer({});
            compare(usage.starter("claude").next - usage.starter("claude").at, 600, "left out, it backs off further");
            answer({ claude: Object.assign({}, usage.entry("claude"), {
                starter: { enabled: true, on: ["session"], state: "confirming", at: due, next: due + 300, reason: null } }) });
            compare(usage.starter("claude").state, "confirming", "a report that moves it on ends the back-off");
        }

        // A --start that dies after the helper claimed the step leaves the
        // starter in its state with next five minutes on. The polls that
        // report that claim keep the back-off, which still doubles; one
        // that reports a new state, or a next past the retry, ends it.
        function test_startBackOffOutlastsTheHelpersClaim() {
            start("starter");
            const due = makeDue("claude");
            tryVerify(() => Date.now() / 1000 >= due, 5000);
            const crash = () => runner().newData(usage.helperCommand(["claude"], " --start"), {
                "exit code": 1, "exit status": 0, stdout: "", stderr: "Traceback (most recent call last):\nOSError: boom\n" });
            const poll = (state, next) => {
                const starter = { enabled: true, on: ["session"], state: state, at: null, next: next, reason: null };
                runner().newData(usage.command, { "exit code": 0, "exit status": 0, stderr: "", stdout: JSON.stringify({
                    fetchedAt: due, providers: { claude: Object.assign({}, usage.entry("claude"), { starter: starter }) } }) });
            };
            const claimed = Math.floor(Date.now() / 1000) + 300;
            crash();
            poll("waiting", claimed);
            const failed = usage.starter("claude");
            compare([failed.state, failed.reason, failed.error], ["failed", "helper", "The usage helper exited with code 1: OSError: boom"]);
            compare(failed.next - failed.at, 300);
            usage.startFailures = { claude: Object.assign({}, usage.startFailures.claude, { retryAt: Date.now() / 1000 - 1 }) };
            crash();
            compare(usage.starter("claude").next - usage.starter("claude").at, 600, "the next crash doubles it");
            poll("waiting", claimed);
            compare(usage.startFailures.claude.count, 2);

            poll("confirming", claimed);
            compare(usage.startFailures, {}, "a new state ends it");
            crash();
            poll("confirming", usage.startFailures.claude.retryAt + 1);
            compare(usage.startFailures, {}, "so does a next past the retry");
        }

        // A helper that can't save its state reports a switched-on starter
        // due at once, on every poll as after every --start. Those polls
        // keep the back-off, which doubles with each --start, and the
        // status gives the reason the helper printed.
        function test_startBackOffOutlastsPollsThatSayDue() {
            start("starter");
            const due = makeDue("claude");
            tryVerify(() => Date.now() / 1000 >= due, 5000);
            const answer = (command, stderr) => {
                const now = Math.floor(Date.now() / 1000);
                const stuck = { enabled: true, on: ["session"], state: "waiting", at: null, next: now, reason: null };
                runner().newData(command, { "exit code": 0, "exit status": 0, stderr: stderr, stdout: JSON.stringify({
                    fetchedAt: now, providers: { claude: Object.assign({}, usage.entry("claude"), { starter: stuck }) } }) });
            };
            const run = commands();
            for (const delay of [300, 600, 1200]) {
                answer(usage.helperCommand(["claude"], " --start"), "[Errno 28] No space left on device\n");
                const failed = usage.starter("claude");
                compare([failed.state, failed.reason, failed.error], ["failed", "helper", "[Errno 28] No space left on device"]);
                compare(failed.next - failed.at, delay);
                // The poll says due at a later second than the failure.
                tryVerify(() => usage.nowSeconds() > failed.at, 2000);
                answer(usage.command, "");
                compare(usage.starter("claude").reason, "helper", "a poll that says due keeps it");
                starterTick().triggered();
                compare(ran(run, " --start"), [], "not before the retry");
            }
        }

        function test_setStarterRunsTheHelper() {
            start("starter");
            const run = commands();
            const landed = spy("startersChanged");
            usage.setStarter("codex", "week", true);
            verify(usage.starterOn("codex", "week"), "the switch shows the change at once");
            compare(ran(run, "=week"), [usage.helperCommand(["claude", "codex"], " --starter-set codex=week")]);
            landed.wait(10000);
            verify(usage.starter("codex").enabled);
            verify(usage.starterOn("codex", "week"));
            compare(usage.starterWanted, {});
        }

        // A change the helper couldn't write comes back in a report that
        // shows the switch unchanged, with the reason on stderr. The switch
        // snaps back and says why under it, and one the user turned off
        // starts nothing until it is turned again.
        function test_refusedChangeSnapsBack() {
            start("starter-stuck");
            const status = config.usageStatus;
            const refused = "[Errno 13] Permission denied: '/home/user/.config/ringside/.starter.kvt5gezx.tmp'";
            const landed = spy("startersChanged");
            usage.setStarter("codex", "week", true);
            verify(usage.starterOn("codex", "week"));
            landed.wait(10000);
            verify(!usage.starterOn("codex", "week"), "the helper kept it off");
            compare(usage.starterWanted, {});
            compare(usage.starter("codex"), { enabled: false, on: [], windows: ["week"], state: "failed", reason: "switch", at: null, next: null, error: refused });
            verify(!usage.degraded("claude") && !usage.degraded("codex"), "the readings carry no failure");
            compare(usage.helperError, "");
            compare(config.usageStatus, status);
            tryVerify(() => runner().connectedSources.length === 0, 10000);

            const run = commands();
            usage.setStarter("claude", "session", false);
            tryVerify(() => Object.keys(usage.starterWanted).length === 0, 10000);
            verify(usage.starterOn("claude", "session"), "the helper kept it on");
            compare([usage.starter("claude").reason, usage.starter("claude").error], ["switch", refused]);
            const due = makeDue("claude");
            tryVerify(() => Date.now() / 1000 >= due, 5000);
            starterTick().triggered();
            compare(ran(run, " --start"), [], "the user turned it off");

            usage.setStarter("claude", "session", true);
            tryVerify(() => Object.keys(usage.starterWanted).length === 0, 10000);
            verify(usage.starter("claude").reason !== "switch", "turned again, the failure is gone");
            const next = makeDue("claude");
            tryVerify(() => Date.now() / 1000 >= next, 5000);
            starterTick().triggered();
            compare(ran(run, " --start").length, 1);
            tryVerify(() => runner().connectedSources.length === 0, 10000);
        }

        // Only the change last asked for can fail, and a report that shows
        // another widget's change, with no reason on stderr, is no failure.
        function test_refusedChangeOnlyWhenAskedAndSaid() {
            start("starter");
            const command = usage.helperCommand(usage.ids, " --starter-set codex=week");
            const answer = stderr => runner().newData(command, { "exit code": 0, "exit status": 0, stderr: stderr,
                                                                 stdout: JSON.stringify({ fetchedAt: usage.entry("codex").fetchedAt,
                                                                                          providers: { codex: usage.entry("codex") } }) });
            usage.starterWanted = { codex: "week" };
            answer("");
            compare(usage.switchFailures, {}, "another widget's change");
            usage.starterWanted = { codex: "" };
            answer("[Errno 13] Permission denied\n");
            compare(usage.switchFailures, {}, "turned again since");
            verify(usage.starter("codex").reason !== "switch");
            compare(usage.starterWanted, { codex: "" }, "the newer change still runs");
            tryVerify(() => runner().connectedSources.length === 0, 10000);
            compare(usage.switchFailures, {});
        }

        // A switch change that gives no report leaves the readings and the
        // settings page alone. The switch snaps back and says why under it
        // until it is turned again.
        function test_unwrittenChangeSaysSoUnderTheSwitch() {
            start("starter");
            const status = config.usageStatus;
            usage.starterWanted = { codex: "week" };
            runner().newData(usage.helperCommand(usage.ids, " --starter-set codex=week"),
                             { "exit code": 1, "exit status": 0, stdout: "",
                               stderr: "Traceback (most recent call last):\nPermissionError: [Errno 13] Permission denied: 'starter.json'\n" });
            verify(!usage.starterOn("codex", "week"), "snapped back");
            compare(usage.starterWanted, {});
            verify(!usage.degraded("claude") && !usage.degraded("codex"), "the readings carry no failure");
            compare(usage.helperError, "");
            compare(config.usageStatus, status);
            compare(usage.starter("codex"), { enabled: false, on: [], windows: ["week"], state: "failed", reason: "switch", at: null, next: null,
                                              error: "The usage helper exited with code 1: PermissionError: [Errno 13] Permission denied: 'starter.json'" });
            compare(usage.starter("claude").state, "waiting", "the other switch is untouched");
            // Another widget's change, once reported, ends it.
            const reported = usage.starters;
            usage.starters = Object.assign({}, reported, { codex: { enabled: true, on: ["week"], state: "started", at: null, next: null, reason: null } });
            compare(usage.starter("codex").state, "started");
            usage.starters = reported;
            compare(usage.starter("codex").reason, "switch");

            usage.setStarter("codex", "week", true);
            compare(usage.starter("codex").state, "off", "turned again, the failure is gone");
            tryVerify(() => usage.starter("codex").enabled, 10000);
            verify(usage.starter("codex").reason !== "switch");
            tryVerify(() => runner().connectedSources.length === 0, 10000);

            // A change that fails after the switch was turned again is no
            // longer the one asked for, so it records nothing.
            usage.starterWanted = { codex: "" };
            runner().newData(usage.helperCommand(usage.ids, " --starter-set codex=week"),
                             { "exit code": 1, "exit status": 0, stdout: "", stderr: "PermissionError: [Errno 13] Permission denied\n" });
            compare(usage.switchFailures, {});
            tryVerify(() => runner().connectedSources.length === 0, 10000);
            compare(usage.switchFailures, {});
            verify(usage.starter("codex").reason !== "switch");
            verify(!usage.starterOn("codex", "week"));

            // The same from a helper that fails as it runs.
            poll("traceback");
            usage.setStarter("codex", "week", true);
            verify(usage.starterOn("codex", "week"));
            tryVerify(() => !usage.starterOn("codex", "week"), 10000);
            compare([usage.starter("codex").enabled, usage.starter("codex").reason], [false, "switch"]);
        }

        // A quick on and off run one after the other, so the last one wins.
        function test_changesRunInOrder() {
            start("starter");
            const run = commands();
            usage.setStarter("codex", "week", true);
            usage.setStarter("codex", "week", false);
            verify(!usage.starterOn("codex", "week"));
            compare(runner().connectedSources.filter(c => c.includes("--starter-set")).length, 1);
            tryVerify(() => Object.keys(usage.starterWanted).length === 0, 10000);
            compare(ran(run, "=week").length + ran(run, "=off").length, 2);
            verify(run.signalArguments.findIndex(a => a[0].endsWith("=week")) < run.signalArguments.findIndex(a => a[0].endsWith("=off")));
            compare(usage.starter("codex").state, "off");
        }

        // Turning one window's switch writes the provider's whole set, in
        // order, of the windows its plan can start; a window it can't is
        // never switched on, and one it no longer has goes with the change.
        function test_setStarterWritesTheWholeSet() {
            start("starter");
            const run = commands();
            const plan = (windows, on) => {
                usage.starters = Object.assign({}, usage.starters, {
                    codex: { enabled: on.length > 0, on: on, windows: windows, state: on.length > 0 ? "waiting" : "off",
                             at: null, next: null, reason: null } });
            };
            plan(["session", "week"], ["week"]);
            usage.setStarter("codex", "session", true);
            compare(usage.starterWanted.codex, "session,week");
            verify(usage.starterOn("codex", "session") && usage.starterOn("codex", "week"));
            compare(ran(run, " --starter-set codex=session,week"), [usage.helperCommand(["claude", "codex"], " --starter-set codex=session,week")]);
            tryVerify(() => Object.keys(usage.starterWanted).length === 0, 10000);

            plan(["session", "week"], ["session", "week"]);
            usage.setStarter("codex", "session", false);
            compare(usage.starterWanted.codex, "week");
            tryVerify(() => Object.keys(usage.starterWanted).length === 0, 10000);
            plan(["week"], ["session", "week"]);
            usage.setStarter("codex", "week", false);
            compare(usage.starterWanted.codex, "", "the session the plan lost goes too");
            tryVerify(() => ran(run, " --starter-set codex=off").length === 1, 10000);
            tryVerify(() => Object.keys(usage.starterWanted).length === 0, 10000);

            plan(["week"], []);
            usage.setStarter("codex", "session", true);
            compare(usage.starterWanted, {}, "the plan has no session to start");
            usage.setStarter("claude", "week", true);
            compare(usage.starterWanted, {}, "Claude's week starts on its own");
            usage.starters = Object.assign({}, usage.starters, {
                claude: { enabled: false, on: [], windows: [], state: "off", at: null, next: null, reason: null } });
            usage.setStarter("claude", "session", true);
            compare(usage.starterWanted, {}, "a plan with no five-hour limit has nothing to start");
            tryVerify(() => runner().connectedSources.length === 0, 10000);
        }

        // Before any report, the plan is as the settings page last stored
        // it, or else as assumed.
        function test_startableBeforeAReport() {
            make("slow", []);
            compare(usage.startable("claude"), ["session"]);
            compare(usage.startable("codex"), ["session", "week"]);
            config.usageStatus = JSON.stringify({ claude: { windows: [] }, codex: { windows: ["week"] } });
            compare(usage.startable("claude"), []);
            compare(usage.startable("codex"), ["week"]);
        }

        // A provider's setting turned off covers a switch its plan can't
        // use, such as Claude's session on a plan with no five-hour limit,
        // which would start sessions again should the plan change.
        function test_providerOffCoversASwitchThePlanCantUse() {
            start("starter");
            config.claudeSessionStarter = false;
            tryVerify(() => usage.starterDisableRunning.claude === false, 10000);
            compare(usage.starterDisablePending.claude, false);
            const unusable = { enabled: false, on: ["session"], windows: [], state: "off", at: null, next: null, reason: null };
            usage.merge({ fetchedAt: usage.nowSeconds(),
                          providers: { claude: Object.assign({}, usage.entry("claude"), { starter: unusable }) } });
            verify(usage.starterDisablePending.claude === true, "another widget's switch is turned off again");
            const run = commands();
            usage.disableStarters("claude");
            compare(ran(run, " --starter-set claude=off"), [usage.helperCommand(["claude"], " --starter-set claude=off")]);
            tryVerify(() => usage.starterDisableRunning.claude === false, 10000);
            compare(usage.starterDisablePending.claude, false);
        }

        // Its failures go too, so none shows again should it come back.
        function test_droppedProviderDropsItsStarter() {
            start("starter");
            usage.setStarter("codex", "week", true);
            usage.startFailures = { codex: { count: 1, at: 0, retryAt: 300, error: "boom", state: "waiting" } };
            usage.switchFailures = { codex: { on: "week", error: "boom" } };
            usage.providers = ["claude"];
            compare(Object.keys(usage.starters), ["claude"]);
            compare(usage.starterWanted, {});
            compare(usage.startFailures, {});
            compare(usage.switchFailures, {});
            usage.setStarter("codex", "week", true);
            compare(usage.starterWanted, {}, "an unpolled provider has no switch");
            tryVerify(() => runner().connectedSources.length === 0, 10000);
        }

        // ---- The journal ----

        property var logged: []
        property var listener: null

        // What is written to the journal from here on, as "category level text".
        function journal() {
            logged = [];
            listener = (category, level, text) => { logged = logged.concat([category + " " + level + " " + text]); };
            Journal.listen(listener);
        }

        function cleanup() {
            Journal.unlisten();
        }

        function test_writesTheHelpersLines() {
            journal();
            start("events");
            compare(logged, ["ringside.usage debug Claude: checked in 412 ms",
                             "ringside.usage info Codex: checked in 90 ms, working again after: the Codex CLI didn't answer in 20 s",
                             "ringside.usage warning Claude: check failed after 3 ms: can't reach api.anthropic.com"]);
        }

        function test_aQuietPollWritesNothingAtInfo() {
            journal();
            start("quiet");
            poll("quiet");
            poll("ok");
            compare(logged.filter(line => !/^ringside\.usage debug /.test(line)), []);
            compare(logged.length, 4, "each of the helper's debug lines");
        }

        // The helper failing on every check is written once, its repeats as
        // debug, and its end once; only the error's name goes in, never what
        // the traceback says of it.
        function test_aFailingHelperIsWrittenOnce() {
            start("ok");
            journal();
            poll("traceback");
            poll("traceback");
            poll("files");
            poll("ok");
            poll("ok");
            compare(logged, ["ringside.usage warning the usage helper exited with code 1 (KeyError)",
                             "ringside.usage debug the usage helper exited with code 1 (KeyError)",
                             "ringside.usage warning the usage helper exited with code 1 (PermissionError)",
                             "ringside.usage info the usage helper reports again, after: the usage helper exited with code 1 (PermissionError)"]);
            verify(logged.every(line => !line.includes("weekly") && !line.includes("/home/")), logged);
        }

        function test_aFailedStartIsWritten() {
            start("starter-start-fails");
            journal();
            const due = makeDue("claude");
            tryVerify(() => Date.now() / 1000 >= due, 5000);
            starterTick().triggered();
            tryVerify(() => usage.starter("claude").state === "failed", 10000);
            compare(logged, ["ringside.usage warning the session starter run for claude failed: "
                             + "the usage helper exited with code 1 (RuntimeError)"]);
        }

        // Each check that reports on a provider compares its readings with
        // the check before's: a climb, or a fall in the balance, drains until
        // the next check, and a reading back from the helper's cache keeps
        // what was found. A first check, a failed one, the check after it
        // and one after a suspend have nothing to compare with.
        function test_drainsBetweenChecks() {
            start("ok", ["claude"]);
            const draining = kind => usage.draining("claude", kind, Date.now());
            verify(!draining("weekly") && !draining("credit"), "the first check");
            const resetsAt = usage.entries.claude.weekly.resetsAt;
            let at = usage.entries.claude.fetchedAt;
            const reading = (percent, fetchedAt) => ({ status: "ok", fetchedAt: fetchedAt, scoped: [],
                weekly: { percent: percent, exhausted: false, resetsAt: resetsAt, windowSeconds: 7 * 86400 } });
            const check = claude => usage.merge({ providers: { claude: claude } });

            check(reading(90, ++at));
            verify(draining("weekly"), "52 % to 90 %");
            check(reading(90, at));
            verify(draining("weekly"), "the same reading, from the helper's cache");
            check(reading(90, ++at));
            verify(!draining("weekly"), "90 % again");
            check(reading(91, ++at));
            verify(draining("weekly"));
            check({ status: "error", message: "offline", reason: "offline" });
            verify(!draining("weekly"), "a failed check");
            check(reading(92, ++at));
            verify(!draining("weekly"), "the check after a failed one");
            check(reading(93, ++at));
            verify(draining("weekly"));
            poll("traceback");
            verify(!draining("weekly"), "a helper run that gave no report");
            check(reading(94, ++at));
            verify(!draining("weekly"), "the check after it");
            check(reading(95, ++at));
            verify(draining("weekly"));
            usage.drains = { claude: Object.assign({}, usage.drains.claude, { at: usage.drains.claude.at - 361 }) };
            verify(!draining("weekly"), "the next check is over a minute late, as after a suspend");
            check(reading(96, ++at));
            verify(!draining("weekly"), "the check after a suspend");

            const balance = (amount, status) => ({ status: status ?? "ok", spent: false, fetchedAt: ++at,
                                                   balance: { amount: amount, currency: "USD", precision: 2 } });
            const credits = credit => check(Object.assign(reading(96, at), { credits: credit }));
            credits(balance(20));
            verify(!draining("credit"), "the first balance");
            credits(balance(19.5));
            verify(draining("credit"), "20 to 19.50");
            check(reading(96, at));
            verify(draining("credit"), "a check that left the balance as it was read");
            credits(balance(19.5));
            verify(!draining("credit"), "19.50 again");
            credits(balance(25));
            verify(!draining("credit"), "a top-up");
            credits(balance(24));
            verify(draining("credit"));
            credits(balance(23, "error"));
            verify(!draining("credit"), "a failed balance read");
            credits(balance(22));
            verify(!draining("credit"), "the read after it");
            verify(!draining("weekly"), "the week stayed at 96 %");
        }
    }

    TestCase {
        id: cells
        name: "UsageCell"
        when: windowShown

        property var monitor: null
        property var made: []

        function init() {
            failOnWarning(/TypeError|ReferenceError|SyntaxError|is not a function|Unable to assign|Cannot assign|Binding loop/);
            monitor = monitorComponent.createObject(cells);
        }

        // The cells go first, so their bindings never see the monitor gone.
        function cleanup() {
            made.forEach(c => c.destroy());
            made = [];
            wait(0);
            monitor.destroy();
        }

        function cell(item, properties) {
            const c = cellComponent.createObject(root, Object.assign({ monitor: monitor, item: item }, properties));
            made.push(c);
            waitForRendering(c);
            return c;
        }

        // A line of the readout beside the ring: "first", the weekly
        // percentage, or "second", the time to the reset.
        function line(cell, name) {
            return root.find(cell, i => i.objectName === name);
        }

        // The Claude or Codex mark inside the ring.
        function mark(cell) {
            return root.find(cell.children[0], i => i.art !== undefined && i.unit !== undefined);
        }

        // Claude at `percent` with no model limit, resetting in `left` seconds.
        function claudeAt(percent, left) {
            const usage = monitor.usage;
            usage.entries = { claude: { status: "ok", fetchedAt: usage.createdAt,
                                        weekly: usage.window(percent, left ?? 2 * usage.day, []), scoped: [] } };
        }

        // Five hours before the reset, where every reading under 100 % lasts
        // the week, so only the percentage sets the level.
        readonly property int lastHours: 5 * 3600

        function test_countdownStaysDim_data() {
            return [{ tag: "52", percent: 52, left: 2 * 86400, shows: "2d" },
                    { tag: "83", percent: 83, left: 14 * 3600, shows: "14h" },
                    { tag: "99", percent: 99, left: 2 * 86400, shows: "2d" },
                    { tag: "100", percent: 100, left: 2 * 86400, shows: "2d" },
                    { tag: "100 last minutes", percent: 100, left: 10 * 60, shows: "10m" },
                    { tag: "100 reset passed", percent: 100, left: -600, shows: "–" }];
        }

        // The countdown stays dim at every level, at the limit too: the ring
        // and the percentage carry the level. On one line the dot between
        // them stays dim.
        function test_countdownStaysDim(data) {
            claudeAt(data.percent, data.left);
            const dim = String(Style.dim(Kirigami.Theme.textColor));
            for (const twoLines of [true, false]) {
                const c = cell("claude", { twoLines: twoLines });
                compare(line(c, "second").text, root.localized(data.shows));
                compare(String(line(c, "second").color), dim);
                compare(line(c, "first").color, outerArc(c).color, "the percentage follows the ring");
                const dot = root.find(c, i => i.visible && i.text === "·");
                compare(dot ? String(dot.color) : dim, dim, "the dot");
            }
        }

        function test_pulse_data() {
            return [{ tag: "89", percent: 89, pulsing: false }, { tag: "90", percent: 90, pulsing: true },
                    { tag: "99", percent: 99, pulsing: true }, { tag: "100", percent: 100, pulsing: false }];
        }

        function test_pulse(data) {
            claudeAt(data.percent, lastHours);
            drain("claude", { weekly: true });
            compare(cell("claude").children[0].pulsing, data.pulsing);
        }

        function test_creditRing_data() {
            return [{ tag: "Claude", item: "claude" }, { tag: "Codex", item: "codex" },
                    { tag: "hidden rows", item: "claude", hidden: true }, { tag: "instant", item: "codex", instant: true }];
        }

        function test_creditRing(data) {
            const usage = monitor.usage;
            const now = usage.createdAt;
            const entry = { status: "ok", fetchedAt: now, weekly: usage.window(92, lastHours, []),
                            session: Object.assign(usage.window(100, 3600, []), { exhausted: true }),
                            scoped: [Object.assign(usage.window(78, lastHours, []), { id: "Fable", label: "Fable" })] };
            usage.entries = { [data.item]: entry };
            usage.credits = { [data.item]: { status: "ok", spent: true, balance: { amount: 18.42 }, fetchedAt: now } };
            drain(data.item, { credit: true });
            usage.showCredits = !data.hidden;
            const c = cell(data.item);
            const gauge = c.children[0];
            if (data.instant) gauge.settle = 0;
            verify(c.creditUsed);
            compare(gauge.value, 100);
            compare(gauge.inner, false);
            compare(gauge.levelColors, false);
            verify(gauge.color.b > gauge.color.r && gauge.color.b > gauge.color.g, "credit use stays blue with a custom accent");
            compare(outerArc(c).color, gauge.color);
            compare(line(c, "first").text, root.localized("92%"));
            compare(line(c, "first").color, Kirigami.Theme.textColor);
            compare(String(line(c, "second").color), String(Style.dim(Kirigami.Theme.textColor)));
            verify(gauge.pulsing);
            if (data.instant) verify(!gauge.breathing);
            verify(c.accessibleDescription.includes("Credits used since the previous check."));
            const opacity = middle(c).opacity;
            gauge.breath = 0.5;
            compare(middle(c).opacity, opacity, "the provider mark stays steady while the blue ring breathes");
            usage.resetsDetected({ [data.item + ".weekly"]: { from: 100, early: false } });
            verify(!outerArc(c).animating, "the credit indicator does not replay a weekly reset");
            usage.credits = { [data.item]: Object.assign({}, usage.credits[data.item], { spent: false }) };
            verify(!c.creditUsed);
            compare(gauge.value, 92);
            compare(gauge.inner, true);
            compare(gauge.levelColors, true);
            compare(line(c, "first").color, Kirigami.Theme.negativeTextColor);
            verify(!c.accessibleDescription.includes("Credits used since the previous check."));
        }

        function test_creditModeInterruptsAnEarlierReset() {
            const usage = monitor.usage;
            claudeAt(52, lastHours);
            setEntry("claude", Object.assign({}, usage.entries.claude, {
                session: Object.assign(usage.window(100, 3600, []), { exhausted: true }) }));
            const c = cell("claude");
            monitor.usage.resetsDetected({ "claude.weekly": { from: 100, early: false } });
            verify(outerArc(c).animating);
            usage.credits = { claude: { status: "ok", spent: true, balance: { amount: 18.42 }, fetchedAt: usage.createdAt } };
            verify(c.creditUsed);
            verify(!outerArc(c).animating);
            tryVerify(() => c.children[0].still, 2000);
            compare(outerArc(c).head, 100);
        }

        function test_creditRingHasATooltipWithVisibleReadings() {
            const usage = monitor.usage;
            setEntry("claude", Object.assign({}, usage.entries.claude, {
                session: Object.assign(usage.window(100, 3600, []), { exhausted: true }) }));
            usage.credits = { claude: { status: "ok", spent: true, balance: { amount: 1 }, fetchedAt: usage.createdAt } };
            const strip = creditStripComponent.createObject(root, { monitor: monitor });
            made.push(strip);
            verify(strip.cellAt(0).parent.active);
            verify(strip.cellAt(0).description.includes("Credits used since the previous check."));
            strip.openItem = "claude";
            verify(!strip.cellAt(0).parent.active);
        }

        // Weekly and model readings as [percent, seconds to the reset],
        // read `polledAgo` seconds before now, and the tones they give the
        // ring, the inner ring and the percentage. Only the reading sets the
        // tone, amber from 75 % and red from 90 %, whatever the pace: a limit
        // on course to run out early says so in the popup's pace line alone.
        // The time to the reset stays dim.
        function test_paceNeverRaisesTheLevel_data() {
            const day = 86400;
            return [
                { tag: "74", weekly: [74, lastHours], outer: "text" },
                { tag: "75", weekly: [75, lastHours], outer: "neutral" },
                { tag: "89", weekly: [89, lastHours], outer: "neutral" },
                { tag: "90", weekly: [90, lastHours], outer: "negative" },
                { tag: "lasts", weekly: [52, 2 * day + 21 * 3600], outer: "text" },
                { tag: "runs out", weekly: [70, 3 * day], outer: "text" },
                { tag: "runs out at 39", weekly: [39, 5 * day], outer: "text" },
                { tag: "amber runs out", weekly: [80, 2 * day], outer: "neutral" },
                { tag: "amber lasts", weekly: [80, 5 * 3600], outer: "neutral" },
                { tag: "red from 90", weekly: [92, 2 * day + 21 * 3600], outer: "negative" },
                { tag: "runaway first day", weekly: [70, 7 * day - 18 * 3600], outer: "text" },
                { tag: "quiet first day", weekly: [5, 7 * day - 3 * 3600], outer: "text" },
                { tag: "reset passed", weekly: [70, -600], outer: "text" },
                { tag: "used up", weekly: [100, 2 * day], outer: "negative" },
                { tag: "from its poll", weekly: [50, 3 * day], polledAgo: day, outer: "text" },
                { tag: "model runs out", weekly: [52, 2 * day + 21 * 3600], inner: [78, 2 * day + 21 * 3600],
                  outer: "text", innerTone: "neutral" },
                { tag: "model lasts", weekly: [52, 5 * 3600], inner: [78, 5 * 3600], outer: "text", innerTone: "neutral" },
                { tag: "model quiet", weekly: [70, 3 * day], inner: [30, 2 * day + 21 * 3600],
                  outer: "text", innerTone: "text" },
                { tag: "model red from 90", weekly: [52, 2 * day + 21 * 3600], inner: [95, 2 * day + 21 * 3600],
                  outer: "text", innerTone: "negative" }
            ];
        }

        function test_paceNeverRaisesTheLevel(data) {
            const usage = monitor.usage;
            const scoped = data.inner ? [Object.assign({ id: "Fable", label: "Fable" }, usage.window(data.inner[0], data.inner[1], []))] : [];
            usage.entries = { claude: { status: "ok", fetchedAt: usage.createdAt - (data.polledAgo ?? 0),
                                        weekly: usage.window(data.weekly[0], data.weekly[1], []), scoped: scoped } };
            const tone = name => name === "negative" ? Kirigami.Theme.negativeTextColor
                               : name === "neutral" ? Kirigami.Theme.neutralTextColor : Kirigami.Theme.textColor;
            const c = cell("claude");
            const gauge = c.children[0];
            compare(outerArc(c).color, tone(data.outer), "the ring as drawn");
            compare(line(c, "first").color, tone(data.outer), "the percentage follows the ring");
            if (data.weekly[0] < 100) {
                compare(String(line(c, "second").color), String(Style.dim(Kirigami.Theme.textColor)), "the time stays dim");
            }
            compare(gauge.inner, data.inner !== undefined);
            if (data.inner) {
                compare(innerArc(c).color, Qt.alpha(tone(data.innerTone), 0.55 * Kirigami.Theme.textColor.a), "the inner ring as drawn");
            }
            compare(outerArc(cell("claude", { textShown: false })).color, tone(data.outer), "the ring alone keeps its level");
        }

        // What merge() adds to an entry whose check failed, with the reading
        // taken `age` seconds before now.
        function failure(age) {
            const now = Date.now() / 1000;
            return { fetchedAt: now - age, lastError: "can't reach api.anthropic.com: Name or service not known",
                     lastErrorAt: Math.floor(now), reason: "offline", host: "api.anthropic.com", retryAt: Math.floor(now) + 300 };
        }

        // Claude near its limit and climbing, with Fable on the inner ring.
        function hotClaude() {
            const usage = monitor.usage;
            setEntry("claude", Object.assign({}, usage.entries.claude, { weekly: usage.window(95, lastHours, []) }));
            drain("claude", { weekly: true });
            return usage.entries.claude;
        }

        // The ring's middle, which holds the mark, and the stroke.
        function middle(cell) {
            const gauge = cell.children[0];
            let item = mark(cell);
            while (item.parent !== gauge) {
                item = item.parent;
            }
            return item;
        }

        function strike(cell) {
            return root.find(cell.children[0], i => i.lineWidth !== undefined);
        }

        function strikePath(cell) {
            return Array.from(strike(cell).data).find(o => o.strokeColor !== undefined);
        }

        function wordsOf(cell) {
            return Array.from(cell.data).find(o => o.failureReason !== undefined);
        }

        // "Next check at …." as the cell's words should give it: the time
        // alone today, the weekday and time on another day.
        function nextCheckAt(cell) {
            const next = monitor.usage.nextCheck(cell.item);
            const w = wordsOf(cell);
            return "Next check at " + (new Date(next * 1000).toDateString() === new Date(cell.nowMs).toDateString()
                                       ? w.timeOfDay(next, cell.nowMs) : w.weekdayTime(next, null)) + ".";
        }

        // The rings of thin panels too: a strip 18 to 24 px thick has rings
        // of 15 to 20 px.
        function test_failedCheckStrikesTheRing_data() {
            return [{ tag: "34", ring: 34 }, { tag: "22", ring: 22 }, { tag: "52", ring: 52 },
                    { tag: "34 mirrored", ring: 34, mirrored: true }, { tag: "15", ring: 15 }, { tag: "16", ring: 16 },
                    { tag: "18", ring: 18 }, { tag: "20", ring: 20 }, { tag: "16 mirrored", ring: 16, mirrored: true }];
        }

        // A reading two check intervals old that couldn't be renewed is
        // gone: the arcs unwind, the inner ring goes, the mark greys, a
        // stroke in the track's own colour crosses the ring from its bottom
        // left to its top right, inside it, in every direction of writing,
        // and the readings go to dim dashes. Nothing breathes. The words say
        // when and why it failed, the last reading and the next check. The
        // next good check puts it all back.
        function test_failedCheckStrikesTheRing(data) {
            const ok = hotClaude();
            const c = cell("claude", { ring: data.ring });
            c.LayoutMirroring.enabled = data.mirrored ?? false;
            c.LayoutMirroring.childrenInherit = true;
            const gauge = c.children[0];
            const arc = outerArc(c);
            const face = arc.parent;
            verify(!strike(c).visible, "no stroke while the checks succeed");
            verify(gauge.pulsing);
            const room = gauge.centreWidth;
            const markWidth = mark(c).width;

            const failed = Object.assign({}, ok, failure(600));
            setEntry("claude", failed);
            tryCompare(gauge, "struck", 1, 3000);
            tryCompare(arc, "percent", 0, 3000);
            tryCompare(gauge, "innerShown", 0, 3000);
            verify(gauge.cancelled && !gauge.stale);
            compare([line(c, "first").text, line(c, "second").text], ["––%", "–d"]);
            const dim = String(Style.dim(Kirigami.Theme.textColor));
            compare([String(line(c, "first").color), String(line(c, "second").color)], [dim, dim]);
            tryVerify(() => Math.abs(middle(c).opacity - 0.15) < 1e-6, 3000, "fainter than the stroke once struck");
            compare([gauge.centreWidth, mark(c).width], [room, markWidth], "the mark keeps its size");

            const s = strike(c);
            const path = strikePath(c);
            verify(s.visible);
            compare(s.opacity, 1);
            compare(path.strokeColor, arc.trackColor, "the track's own colour");
            compare(arc.trackColor, Qt.alpha(Kirigami.Theme.textColor, 0.16 * Kirigami.Theme.textColor.a));
            const end = path.pathElements[0];
            const mid = gauge.width / 2;
            verify(path.startX < mid && path.startY > mid, "from the bottom left");
            fuzzyCompare(end.x, gauge.width - path.startX, 1e-6);
            fuzzyCompare(end.y, gauge.height - path.startY, 1e-6);
            verify(end.x - path.startX >= 2 * s.lineWidth, "long enough to read as a stroke at " + data.ring + " px");
            const tip = Math.hypot(path.startX - mid, path.startY - mid) + s.lineWidth / 2;
            const inside = arc.radius - arc.strokeWidth / 2;
            fuzzyCompare(tip, inside, 1e-6, "its caps end on the track's inner edge");

            // A breath under way ends, and no other starts, whatever the
            // ring's size.
            if (data.ring === 34) {
                tryCompare(face, "opacity", 1, 2500);
                wait(1200);
                compare(face.opacity, 1, "no breathing");
            }
            verify(gauge.Accessible.ignored);
            const w = wordsOf(c);
            compare(c.accessibleDescription.split("\n"), [
                "Last check failed at " + w.timeOfDay(failed.lastErrorAt, c.nowMs) + ". Can't reach api.anthropic.com.",
                "Last reading at " + w.timeOfDay(failed.fetchedAt, c.nowMs) + ": " + root.localized("95%") + " used, Fable "
                    + root.localized("78%") + ", resets in 5 hours.",
                nextCheckAt(c)]);

            setEntry("claude", ok);
            tryCompare(gauge, "struck", 0, 3000);
            tryCompare(arc, "percent", 95, 3000);
            verify(!strike(c).visible);
            compare([line(c, "first").text, line(c, "second").text], ["95%", "5h"].map(root.localized));
            // Once the grey has faded out too.
            tryVerify(() => Math.abs(middle(c).opacity - 1) < 1e-6, 3000, "the mark back in full");
            compare(c.accessibleDescription, root.localized("95%") + " used, Fable " + root.localized("78%") + ", resets in 5 hours");
        }

        // Until the reading is two check intervals old, and while its week
        // runs, a failed check keeps it in grey: the arcs and readings stay
        // where they were, with no amber, red or breathing, and no stroke.
        function test_failedCheckGreysFirst_data() {
            return [{ tag: "first failure", age: 60, interval: 5, grey: true, breath: true },
                    { tag: "two intervals", age: 600, interval: 5, grey: false },
                    { tag: "the week has reset", age: 60, interval: 5, grey: false, reset: true }];
        }

        function test_failedCheckGreysFirst(data) {
            const usage = monitor.usage;
            usage.refreshMinutes = data.interval;
            const ok = hotClaude();
            const c = cell("claude");
            const gauge = c.children[0];
            const arc = outerArc(c);
            compare(arc.gap, 0, "a fresh reading's ring is whole");
            const changes = failure(data.age);
            if (data.reset) {
                changes.weekly = usage.window(95, -600, []);
            }
            setEntry("claude", Object.assign({}, ok, changes));
            compare(gauge.stale, data.grey);
            compare(gauge.cancelled, !data.grey);
            if (!data.grey) {
                tryCompare(gauge, "struck", 1, 3000);
                tryCompare(arc, "gap", 0, 3000, "a struck ring is whole");
                return;
            }
            tryCompare(gauge, "greyed", 1, 3000);
            tryCompare(arc, "gap", 0.2, 3000, "broken into segments");
            compare(innerArc(c).gap, 0.2);
            compare(arc.segments(0, 100).split("M ").length - 1, 8, "eight of them");
            compare(arc.segments(0, 95).split("M ").length - 1, 8, "the last cut short at the reading");
            compare(arc.segments(0, 30).split("M ").length - 1, 3);
            wait(2 * Kirigami.Units.longDuration);
            compare(gauge.struck, 0, "no stroke");
            verify(!strike(c).visible);
            compare(arc.percent, 95, "the arc stays");
            compare(innerArc(c).percent, 78);
            compare([line(c, "first").text, line(c, "second").text], ["95%", "5h"].map(root.localized));
            const dim = String(Style.dim(Kirigami.Theme.textColor));
            compare([String(line(c, "first").color), String(line(c, "second").color)], [dim, dim]);
            compare(arc.color, Qt.alpha(Kirigami.Theme.textColor, 0.42 * Kirigami.Theme.textColor.a), "grey, not red");
            compare(innerArc(c).color, Qt.alpha(Kirigami.Theme.textColor, 0.55 * Kirigami.Theme.textColor.a), "grey, not amber");
            tryVerify(() => Math.abs(middle(c).opacity - 0.4) < 1e-6, 3000, "greyed out");
            if (data.breath) {
                tryCompare(arc.parent, "opacity", 1, 2500);
                wait(1200);
                compare(arc.parent.opacity, 1, "no breathing");
            }
            verify(c.accessibleDescription.startsWith("Last check failed at "), c.accessibleDescription);

            // The check that finds it two intervals old strikes it.
            setEntry("claude", Object.assign({}, ok, failure(2 * data.interval * 60)));
            verify(gauge.cancelled && !gauge.stale);
            tryCompare(gauge, "struck", 1, 3000);
            compare(line(c, "first").text, "––%");
        }

        // The ring's dots and the lit dot that travels round them.
        function dotsOf(cell) {
            return root.find(cell.children[0], i => i.covered !== undefined);
        }

        function beadOf(cell) {
            return root.find(cell.children[0], i => i.turning !== undefined);
        }

        // Claude polled with no report yet.
        function loadingClaude() {
            monitor.usage.entries = {};
            monitor.usage.pending = ["claude"];
        }

        function test_loadingLook_data() {
            return [{ tag: "16", ring: 16 }, { tag: "52", ring: 52 }];
        }

        // While its first check runs the ring is a still ring of dots a
        // stroke across, in a multiple of four, with no track, the mark
        // dimmed, and a dim dash over a dash beside it. The words say it is
        // checking.
        function test_loadingLook(data) {
            loadingClaude();
            const c = cell("claude", { ring: data.ring });
            const gauge = c.children[0];
            const arc = outerArc(c);
            verify(gauge.loading);
            compare([gauge.sweep, gauge.dotsShown, gauge.motion], [0, 1, 0]);
            const dots = dotsOf(c);
            verify(dots.visible);
            verify(dots.count >= 8 && dots.count % 4 === 0, dots.count);
            const path = dots.data[0];
            compare(path.fillColor, Qt.alpha(Kirigami.Theme.textColor, 0.36 * Kirigami.Theme.textColor.a));
            const svg = path.pathElements[0].path;
            compare(svg.split("M ").length - 1, dots.count, "a circle per dot, in one path");
            const r = /^M (\S+) (\S+) A (\S+) /.exec(svg);
            fuzzyCompare(Number(r[3]), gauge.strokeWidth / 2, 1e-6, "a stroke across");
            fuzzyCompare(Number(r[1]) + Number(r[3]), gauge.width / 2, 1e-6, "the first at twelve");
            fuzzyCompare(Number(r[2]), gauge.height / 2 - arc.radius, 1e-6, "on the track's line");
            compare(arc.trackColor.a, 0, "no track under the dots");
            verify(!beadOf(c).visible, "nothing moves yet");
            compare([line(c, "first").text, line(c, "second").text], ["–", "–"]);
            const dim = String(Style.dim(Kirigami.Theme.textColor));
            compare([String(line(c, "first").color), String(line(c, "second").color)], [dim, dim]);
            tryVerify(() => Math.abs(middle(c).opacity - 0.4) < 1e-6, 3000, "greyed out");
            const marked = mark(c).visible;
            verify(!strike(c).visible);
            compare(c.accessibleDescription, "Checking your usage…");
            compare(gauge.Accessible.description, "checking");
            claudeAt(52);
            tryCompare(gauge, "dotsShown", 0, 3000);
            compare(mark(c).visible, marked, "the mark shows as it does with a reading");
        }

        // A first check that fails fades the dots into the track and
        // strikes the ring, with the failed dashes and the failure in words,
        // as a failed check with no reading to keep.
        function test_failedFirstCheckStrikes() {
            loadingClaude();
            const c = cell("claude");
            const gauge = c.children[0];
            const arc = outerArc(c);
            const now = Date.now() / 1000;
            const failed = { status: "error", lastError: "can't reach api.anthropic.com: Name or service not known",
                             lastErrorAt: Math.floor(now), reason: "offline", host: "api.anthropic.com", retryAt: Math.floor(now) + 300 };
            setEntry("claude", failed);
            verify(!gauge.loading && gauge.cancelled);
            tryCompare(gauge, "struck", 1, 3000);
            compare([gauge.sweep, gauge.dotsShown], [1, 0]);
            verify(!dotsOf(c).visible);
            compare(arc.trackColor, Qt.alpha(Kirigami.Theme.textColor, 0.16 * Kirigami.Theme.textColor.a));
            compare(strikePath(c).strokeColor, arc.trackColor, "struck in the track's grey");
            compare(arc.percent, 0);
            compare([line(c, "first").text, line(c, "second").text], ["––%", "–d"]);
            tryVerify(() => Math.abs(middle(c).opacity - 0.15) < 1e-6, 3000, "fainter than the stroke once struck");
            compare(c.accessibleDescription.split("\n"), [
                "Last check failed at " + wordsOf(c).timeOfDay(failed.lastErrorAt, c.nowMs) + ". Can't reach api.anthropic.com.",
                nextCheckAt(c)]);
        }

        // The next check, or that one is running; a check on another day
        // has its weekday. A week that has reset says when, as the popup's
        // tile does.
        function test_failedWordsNameTheNextCheck() {
            const usage = monitor.usage;
            const ok = hotClaude();
            const c = cell("claude");
            setEntry("claude", Object.assign({}, ok, failure(60)));
            const w = wordsOf(c);
            const next = usage.nextCheck("claude");
            verify(c.accessibleDescription.endsWith("\n" + nextCheckAt(c)), c.accessibleDescription);
            verify(next !== usage.lastRun && nextCheckAt(c).includes(root.sameDay(next, c.nowMs) ? w.timeOfDay(next, c.nowMs)
                                                                                         : w.weekdayTime(next, null)));
            usage.lastRun = c.nowMs / 1000 + 86400 - 300;
            const tomorrow = usage.nextCheck("claude");
            verify(c.accessibleDescription.endsWith("\nNext check at " + w.weekdayTime(tomorrow, null) + "."), c.accessibleDescription);
            verify(new Date(tomorrow * 1000).toDateString() !== new Date(c.nowMs).toDateString());
            usage.checking = true;
            verify(c.accessibleDescription.endsWith("\nChecking now."), c.accessibleDescription);
            const weekly = usage.window(95, -600, []);
            setEntry("claude", Object.assign({}, ok, failure(60), { weekly: weekly }));
            verify(c.accessibleDescription.includes("\nThe week reset at " + w.resetDate(weekly) + ", with no reading since.\n"),
                   c.accessibleDescription);
        }

        // The percentages in the locale's digits; the stand-in i18ncp
        // leaves the days and hours as they are given.
        function test_descriptions() {
            const p = root.localized;
            compare(cell("claude").accessibleDescription, p("52%") + " used, Fable " + p("78%") + ", resets in 2 days 21 hours");
            compare(cell("codex").accessibleDescription, p("24%") + " used, resets in 5 days 4 hours");
            monitor.usage.innerChoices = { claude: "none", codex: "" };
            compare(cell("claude").accessibleDescription, p("52%") + " used, resets in 2 days 21 hours");
            claudeAt(40, 3600);
            compare(cell("claude").accessibleDescription, p("40%") + " used, resets in 1 hour");
            monitor.usage.entries = { claude: { status: "signed_out" } };
            compare(cell("claude").accessibleDescription, "Signed out");
        }

        function arcs(cell) {
            const found = [];
            const collect = i => {
                if (i.animating !== undefined) {
                    found.push(i);
                }
                i.children.forEach(collect);
            };
            collect(cell.children[0]);
            return found;
        }

        function setEntry(id, entry) {
            const entries = Object.assign({}, monitor.usage.entries);
            entries[id] = entry;
            monitor.usage.entries = entries;
        }

        // The weekly arc is the outer of the two, the chosen limit's the inner.
        function outerArc(cell) {
            return arcs(cell).reduce((a, b) => a.radius > b.radius ? a : b);
        }

        function innerArc(cell) {
            return arcs(cell).reduce((a, b) => a.radius < b.radius ? a : b);
        }

        // The inner ring follows the chosen limit; the readout beside it keeps
        // the weekly share and the time to its reset whichever limit shows.
        function test_innerLimitFollowsSettings() {
            const claude = cell("claude");
            const codex = cell("codex");
            compare(claude.innerLimit.id, "Fable", "The only limit shows by default");
            compare(claude.children[0].inner, true);
            compare(claude.children[0].innerValue, 78);
            compare(root.texts(claude), ["52%", "2d"].map(root.localized));
            compare(codex.innerLimit, null, "No scoped limit, no inner ring");
            compare(codex.children[0].inner, false);
            compare(root.texts(codex), ["24%", "5d"].map(root.localized));

            setEntry("codex", { status: "ok", weekly: { percent: 24 },
                                scoped: [{ id: "codex_spark", label: "GPT-5.3-Codex-Spark", percent: 5 }] });
            compare(codex.innerLimit.id, "codex_spark", "A new limit is picked up");
            compare(codex.children[0].inner, true);
            compare(codex.children[0].innerValue, 5);
            compare(root.texts(codex), ["24%", "–"].map(root.localized));

            const fable = { id: "Fable", label: "Fable", percent: 78 };
            const sonnet = { id: "Sonnet", label: "Sonnet", percent: 9 };
            setEntry("claude", { status: "ok", weekly: { percent: 62 }, scoped: [fable, sonnet] });
            compare(claude.innerLimit, null, "Several and none picked: all models only");
            compare(claude.children[0].inner, false);
            compare(root.texts(claude), ["62%", "–"].map(root.localized));
            monitor.usage.innerChoices = { claude: "Sonnet", codex: "" };
            compare(claude.innerLimit.id, "Sonnet");
            compare(claude.children[0].inner, true);
            compare(claude.children[0].innerValue, 9);
            compare(root.texts(claude), ["62%", "–"].map(root.localized));
            monitor.usage.innerChoices = { claude: "none", codex: "" };
            compare(claude.innerLimit, null);
            compare(claude.children[0].inner, false);
            compare(root.texts(claude), ["62%", "–"].map(root.localized));
            monitor.usage.innerChoices = { claude: "Sonnet", codex: "" };
            setEntry("claude", { status: "ok", weekly: { percent: 62 }, scoped: [fable] });
            compare(claude.innerLimit, null, "A picked limit that goes away leaves one circle");
            compare(claude.children[0].inner, false);

            // A reading without a weekly window yet, after a failed first poll.
            setEntry("codex", { status: "error", lastError: "timed out", lastErrorAt: 1 });
            compare(root.texts(codex), ["–", "–"]);
            verify(!Number.isFinite(codex.children[0].value));
        }

        function test_resetsReachOnlyTheShownLimit() {
            const fable = { id: "Fable", label: "Fable", percent: 78 };
            const sonnet = { id: "Sonnet", label: "Sonnet", percent: 9 };
            setEntry("claude", { status: "ok", weekly: { percent: 62 }, scoped: [fable, sonnet] });
            monitor.usage.innerChoices = { claude: "Fable", codex: "" };
            const claude = cell("claude");
            const codex = cell("codex");
            const inner = innerArc(claude);
            monitor.usage.resetsDetected({ "claude.scoped.Sonnet": { from: 92, early: true } });
            compare(inner.animating, false, "A limit that is not shown plays nothing");
            monitor.usage.resetsDetected({ "claude.scoped.Fable": { from: 92, early: true } });
            verify(inner.animating, "The shown limit plays its reset");
            tryCompare(inner, "animating", false);
            // Events are handed over once, so changing the pick replays nothing.
            monitor.usage.innerChoices = { claude: "Sonnet", codex: "" };
            monitor.usage.innerChoices = { claude: "Fable", codex: "" };
            compare(inner.animating, false);
            compare(inner.head, 78);
            monitor.usage.innerChoices = { claude: "none", codex: "" };
            monitor.usage.resetsDetected({ "claude.scoped.Fable": { from: 92, early: true } });
            compare(inner.animating, false, "No reset plays on a hidden arc");
            // The weekly arc plays its own, and only on its own item.
            monitor.usage.resetsDetected({ "codex.weekly": { from: 97, early: false } });
            verify(outerArc(codex).animating);
            compare(outerArc(claude).animating, false);
            tryCompare(outerArc(codex), "animating", false, 5000);
        }

        // Gives `item` what its last check found draining, `ago` seconds
        // before the fake's readings were taken.
        function drain(item, found, ago) {
            const usage = monitor.usage;
            usage.drains = Object.assign({}, usage.drains, { [item]: { at: usage.createdAt - (ago ?? 0),
                                                                       weekly: found.weekly === true,
                                                                       credit: found.credit === true } });
        }

        // From 90 % the ring breathes only while its last check found the
        // percentage climbing, and stops once the next check is over a
        // minute late. A falling balance alone doesn't make it breathe. At
        // Instant it doesn't breathe at all.
        function test_redPulseNeedsAClimb() {
            claudeAt(95, lastHours);
            const c = cell("claude");
            const gauge = c.children[0];
            verify(!gauge.pulsing, "95 % that didn't climb");
            drain("claude", { credit: true });
            verify(!gauge.pulsing, "a falling balance alone");
            drain("claude", { weekly: true });
            verify(gauge.pulsing);
            verify(gauge.breathing);
            c.nowMs = (monitor.usage.createdAt + 361) * 1000;
            verify(!gauge.pulsing, "the next check is over a minute late");
            c.nowMs = (monitor.usage.createdAt + 360) * 1000;
            verify(gauge.pulsing, "a minute late");
            gauge.settle = 0;
            verify(!gauge.breathing, "at Instant");
        }

        // The blue ring breathes only while its last check found the balance
        // falling. A climbing week alone doesn't make it breathe, and a ring
        // that stops breathing stays blue while credit use is fresh.
        function test_bluePulseNeedsAFallingBalance() {
            const usage = monitor.usage;
            claudeAt(95, lastHours);
            setEntry("claude", Object.assign({}, usage.entries.claude, {
                session: Object.assign(usage.window(100, 3600, []), { exhausted: true }) }));
            usage.credits = { claude: { status: "ok", spent: true, balance: { amount: 18.42 }, fetchedAt: usage.createdAt } };
            drain("claude", { weekly: true });
            const c = cell("claude");
            const gauge = c.children[0];
            verify(c.creditUsed);
            compare(gauge.color, c.creditColor);
            verify(!gauge.pulsing, "a climbing week alone");
            drain("claude", { credit: true });
            verify(gauge.pulsing);
            drain("claude", { credit: true }, 361);
            verify(!gauge.pulsing, "the next check is over a minute late");
            verify(c.creditUsed, "still blue");
        }
    }

    TestCase {
        id: popups
        name: "UsagePopup"
        when: windowShown

        property var monitor: null
        property var loaders: []

        Component {
            id: mirroredHost
            Loader {
                LayoutMirroring.enabled: true
                LayoutMirroring.childrenInherit: true
            }
        }

        function init() {
            failOnWarning(/TypeError|ReferenceError|SyntaxError|is not a function|Unable to assign|Cannot assign|Binding loop/);
            monitor = monitorComponent.createObject(popups);
        }

        function cleanup() {
            loaders.forEach(l => l.destroy());
            loaders = [];
            wait(0);
            monitor.destroy();
        }

        function load(item, mirrored) {
            const loader = (mirrored ? mirroredHost : host).createObject(root) as Loader;
            loaders.push(loader);
            loader.setSource(Qt.resolvedUrl("../../package/contents/ui/popups/UsagePopup.qml"), { monitor: monitor, item: item });
            compare(loader.status, Loader.Ready);
            const page = loader.item as Item;
            waitForRendering(page);
            verify(page.implicitWidth > 0 && page.implicitHeight > 0);
            return page;
        }

        function graph(popup) {
            return root.find(popup, i => i.mainPoints !== undefined && i.rolling === popup.pooled);
        }

        function test_poolSnapshotMatchesPanelAndHonorsScopedChoice() {
            const usage = monitor.usage;
            const entry = PoolStates.example(usage.createdAt);
            const expired = usage.createdAt - 60;
            const zeroReset = usage.createdAt + 26 * 3600;
            entry.weekly.resetTimes.unshift(expired, zeroReset);
            entry.accounts[1].weekly.percent = 100;
            entry.accounts.push({ state: "ok", weekly: { percent: 0, period: "week", resetsAt: zeroReset }, scoped: [] });
            entry.scoped.push({ id: "Sonnet", label: "Sonnet", percent: 41, accountAverage: true, resetTimes: [zeroReset] });
            usage.entries = { claude: entry };
            const popup = load("claude");
            const cell = cellComponent.createObject(loaders[0], { monitor: monitor });
            const gauge = findChild(popup, "gauge");
            const panelGauge = findChild(cell, "gauge");
            compare(gauge.value, 58.5);
            compare(panelGauge.value, gauge.value);
            compare(gauge.innerValue, 79);
            compare(panelGauge.innerValue, gauge.innerValue);
            compare(popup.nextReset, zeroReset);
            compare(cell.lines.second, root.localized("1d"));
            verify(graph(popup) && graph(popup).visible);
            verify(!popup.starterShown);
            compare(root.all(popup, child => child.visible && child.text === "CLIProxyAPI").length, 1);
            verify(root.find(popup, child => child.visible && child.text === "Session affinity"));
            const accounts = root.all(popup, child => child.objectName === "pooledAccount");
            compare(accounts.map(child => child.name), [1, 2, 3].map(index => "Account " + Format.whole(index)));
            verify(!findChild(popup, "poolAccountReady"));
            verify(!root.find(popup, child => child.visible && ["Session limit reached", "Limit reached"].includes(child.text)));
            const pooledModel = label => root.find(popup, child => child.objectName === "poolLimit" && child.label === label);
            compare(pooledModel("Fable").resetText, "");
            verify(header(popup).partsShown);
            const pooledSession = pooledModel(root.localized("5-hour session"));
            compare(pooledSession.window.percent, 50);
            compare(pooledSession.resetText, "");
            tryVerify(() => pooledSession.y < pooledModel("Fable").y);
            const session = root.find(accounts[0], child => child.objectName === "poolLimit" && child.label === root.localized("5-hour session"));
            verify(session.resetText !== "");
            verify(root.find(session, child => child.visible && child.text === "· " + session.resetText));
            verify(!root.find(pooledSession, child => child.visible && child.text?.startsWith("·")));
            verify(!root.find(accounts[1], child => child.objectName === "poolLimit" && child.label === root.localized("5-hour session")));
            const accountModel = root.find(accounts[0], child => child.objectName === "poolLimit" && child.label === "Weekly · Fable");
            verify(accountModel.resetText !== "");
            usage.innerChoices = { claude: "Sonnet" };
            compare(gauge.innerValue, 41);
            compare(panelGauge.innerValue, 41);
            compare(pooledModel("Sonnet").resetText, "");
            usage.innerChoices = { claude: "none" };
            verify(!gauge.inner && !panelGauge.inner);
            const lastKnown = Object.assign({}, entry, { accounts: entry.accounts.map(account => Object.assign({}, account, { state: "stale" })) });
            usage.entries = { claude: lastKnown };
            verify(gauge.stale && panelGauge.stale, "a pool with only last known readings is grey in both views");
            compare(gauge.value, 58.5, "a stale pool keeps its reported percentage");
        }

        function test_poolGraphUsesTheLastSevenDaysAndTheSelectedModel() {
            const usage = monitor.usage;
            const entry = PoolStates.example(usage.createdAt);
            usage.entries = { claude: entry };
            const popup = load("claude");
            popup.nowMs = usage.createdAt * 1000;
            const body = findChild(popup, "usagePool");
            const tile = root.find(body, i => i.graphReading !== undefined);
            const plot = graph(popup);
            verify(tile.visible && plot.visible);
            compare(tile.caption, root.localized("Last 7 days"));
            compare(tile.detail, "");
            compare(plot.start, usage.createdAt - 7 * usage.day);
            compare(plot.end, usage.createdAt);
            compare(plot.mainSamples, entry.weekly.history);
            compare(plot.secondAtMain[plot.secondAtMain.length - 1], 79);
            verify(plot.mainSamples[4][1] < plot.mainSamples[3][1]);
            const bar = root.find(body, i => i.objectName === "poolLimit" && i.label === "Fable");
            const account = root.find(body, i => i.objectName === "pooledAccount");
            tryVerify(() => bar.mapToItem(body, 0, bar.height).y < tile.mapToItem(body, 0, 0).y
                            && tile.mapToItem(body, 0, tile.height).y < account.mapToItem(body, 0, 0).y);
            verify(!paceTile(popup).visible);

            usage.innerChoices = { claude: "none" };
            compare(plot.secondPoints.length, 0);
            const moved = Object.assign({}, entry.weekly, { resetsAt: usage.createdAt + 7 * usage.day });
            usage.entries = { claude: Object.assign({}, entry, { weekly: moved }) };
            popup.nowMs = usage.createdAt * 1000;
            compare(plot.mainSamples, entry.weekly.history);
            compare(plot.ghostOpacity, 0);

            delete moved.history;
            usage.entries = { claude: Object.assign({}, entry, { weekly: Object.assign({}, moved) }) };
            verify(!tile.visible, "the graph needs at least one recorded pool reading");
        }

        function test_poolKeepsOtherPeriodsAndMissingRowsSeparate() {
            const usage = monitor.usage;
            const entry = PoolStates.example(usage.createdAt, "codex");
            entry.accounts[0].state = "stale";
            entry.accounts[0].reason = "rate-limited";
            entry.accounts[1].sessionUnknown = true;
            entry.accounts.push({ state: "unavailable", reason: "timeout" });
            entry.partial = true;
            entry.weekly.incomplete = true;
            entry.session = Object.assign({}, entry.accounts[0].session, { incomplete: true });
            entry.week = Object.assign({}, entry.weekly);
            usage.entries = { codex: entry };
            const popup = load("codex", true);
            popup.room = 320;
            const body = findChild(popup, "usagePool");
            tryVerify(() => body.contentHeight > body.height);
            verify(root.find(body, child => child.visible && child.text === "Some readings are incomplete."));
            verify(root.find(body, child => child.visible && child.text === "Last known reading · Rate limited"));
            verify(root.find(body, child => child.visible && child.text === "Unavailable · Check timed out"));
            const months = root.all(body, child => child.objectName === "poolLimit" && child.label === "Monthly");
            compare(months.length, 2);
            verify(months.every(month => month.resetText !== ""));
            const sessions = root.all(body, child => child.objectName === "poolLimit" && child.label === root.localized("5-hour session"));
            compare(sessions.length, 3);
            compare(sessions[0].resetText, "");
            compare(sessions[0].window.percent, 100);
            compare(sessions[2].usageText, "unavailable", "a reported but unreadable session remains visible");
            tryVerify(() => sessions[0].y < months[0].y);
            const account = root.all(body, child => child.objectName === "pooledAccount")[1];
            const week = root.find(account, child => child.objectName === "poolLimit" && child.label === "Weekly · All models");
            tryVerify(() => sessions[2].y < week.y && week.y < months[1].y);
            const unavailable = root.all(body, child => child.objectName === "pooledAccount")[2];
            verify(!root.find(unavailable, child => child.objectName === "poolLimit"));
        }

        function test_poolShowsWhyAllReadingsFailed() {
            monitor.usage.entries = { claude: { source: "cliproxyapi", proxyStatus: "connected", status: "error",
                reason: "proxy-read", lastError: "helper diagnostic",
                accounts: [{ state: "unavailable", reason: "upstream-auth" }] } };
            const popup = load("claude");
            const body = findChild(popup, "usagePool");
            verify(root.find(body, child => child.visible && child.text === "The hub can't read these accounts' usage."));
            verify(root.find(body, child => child.visible && child.text === "Unavailable · Sign in again in CLIProxyAPI"));
            verify(!root.find(body, child => child.visible && child.text === "helper diagnostic"));
        }

        function test_poolShowsBalancesUnderTheirOwnAccount() {
            const usage = monitor.usage;
            const entry = PoolStates.example(usage.createdAt);
            const balance = { amount: 10.5, currency: "EUR", precision: 2 };
            entry.accounts[1].credits = { status: "error", balance: balance, fetchedAt: usage.createdAt - 3600, reason: "offline" };
            entry.accounts.push({ state: "ok", credits: { status: "ok", balance: { amount: 0, currency: "USD", precision: 2 },
                                                        fetchedAt: usage.createdAt } });
            usage.entries = { claude: entry };
            usage.credits = { claude: { status: "ok", balance: balance, fetchedAt: usage.createdAt } };
            const popup = load("claude", true);
            const accounts = root.all(popup, child => child.objectName === "pooledAccount");
            const tickets = accounts.map(account => findChild(account, "resets"));
            const credits = accounts.map(account => root.find(account, child => child.credit !== undefined));
            compare(tickets.map(row => row.visible), [true, false, false]);
            compare(credits.map(row => row.visible), [true, true, false]);
            compare(root.all(popup, child => child.visible && child.credit !== undefined).length, 2);
            verify(tickets[0].plain && !tickets[0].stacked);
            compare(tickets[0].color, Qt.rgba(0, 0, 0, 0));
            compare(tickets[0].reading.value, root.localized("2"));
            compare(tickets[0].expiryDetail.split("\n").length, 2);
            verify(credits[0].y >= tickets[0].y + tickets[0].height);
            verify(credits[0].plain && !credits[0].stacked);
            compare(credits[0].height, Math.ceil(credits[0].reading.implicitHeight));
            compare(credits[0].color, Qt.rgba(0, 0, 0, 0));
            compare(root.find(credits[0], child => child.label === credits[0].label && child !== credits[0]).text, "Credits remaining");
            compare(credits[0].value, root.localized("18.42"));
            compare(credits[0].unit, "USD");
            compare(credits[1].label, "Credits remaining (cached)");
            verify(credits[1].Accessible.description.includes("could not be reached"));
            usage.showCredits = false;
            tryVerify(() => credits.every(row => !row.visible));
            verify(tickets[0].visible);
            usage.showCredits = true;
            tryVerify(() => credits[0].visible && credits[1].visible);
            const expiries = entry.accounts[0].bankedResets.expires;
            popup.nowMs = (expiries[0] + 1) * 1000;
            compare(tickets[0].reading.value, root.localized("1"));
            popup.nowMs = (expiries[1] + 1) * 1000;
            verify(!tickets[0].visible && credits[0].visible, "expired tickets disappear before the next helper report");
        }

        function test_creditRow_data() {
            return [
                { tag: "Claude fresh", item: "claude", amount: 18.42, currency: "EUR", precision: 2, value: "18.42", status: "ok" },
                { tag: "Codex fresh", item: "codex", amount: 1250.5, currency: "", precision: 2, value: "1250.5", status: "ok" },
                { tag: "Codex integer", item: "codex", amount: 1250, currency: "", precision: 2, value: "1250", status: "ok" },
                { tag: "cached", item: "claude", amount: 18.42, currency: "USD", precision: 2, value: "18.42", status: "error" },
                { tag: "small", item: "claude", amount: 0.001, currency: "USD", precision: 2, value: "<0.01", status: "ok" },
                { tag: "whole", item: "claude", amount: 18, currency: "JPY", precision: 0, value: "18", status: "ok", mirrored: true }
            ];
        }

        function test_creditRow(data) {
            const at = monitor.usage.createdAt - 3600;
            monitor.usage.credits = { [data.item]: { status: data.status, balance: { amount: data.amount,
                currency: data.currency, precision: data.precision }, fetchedAt: at, reason: "offline" } };
            const popup = load(data.item, data.mirrored);
            const row = root.find(popup, i => i.credit !== undefined);
            verify(row.visible);
            verify(!row.plain);
            compare(row.value, root.localized(data.value));
            compare(row.unit, data.currency || "credits");
            compare(row.label, data.status === "ok" ? "Credits remaining" : "Credits remaining (cached)");
            const when = new Date(at * 1000).toLocaleString(Qt.locale(), Locale.ShortFormat);
            verify(row.detail.includes(when));
            compare(row.Accessible.description, row.detail);
            verify(row.Accessible.name.includes(row.value) && row.Accessible.name.includes(row.unit));
            const reading = root.find(row, i => i.accessibleIgnored !== undefined);
            compare(reading.LayoutMirroring.enabled, false, "the value and unit keep their order in RTL");
            compare(String(reading.color), String(data.status === "ok" ? Kirigami.Theme.textColor : Style.dim(Kirigami.Theme.textColor)));
            verify(row.mapToItem(popup, 0, 0).y >= graph(popup).mapToItem(popup, 0, graph(popup).height).y);
            // Laid out like the pace line: the caption at the start, the
            // balance at the end, and the same height.
            compare(row.caption, row.label);
            compare(row.reading, reading);
            // A screen reader hears the line's own name, label and balance
            // together, and not the caption again.
            const caption = root.find(row, i => i !== row && i.label !== undefined && i.detail !== undefined);
            verify(caption.Accessible.ignored, "the caption isn't read a second time");
            verify(!root.find(paceTile(popup), i => i.label !== undefined && i.detail !== undefined).Accessible.ignored,
                   "the pace line, which has no name of its own, still reads its caption");
            const pace = paceTile(popup);
            if (pace.visible && !pace.stacked && !row.stacked) {
                compare(row.height, pace.height);
                compare(row.width, pace.width);
            }
            if (data.status !== "ok") {
                verify(row.detail.includes("could not be reached"));
            }
        }

        function test_creditRowHiddenWithoutPositiveEnabledBalance() {
            monitor.usage.showCredits = false;
            const popup = load("claude");
            const row = root.find(popup, i => i.credit !== undefined);
            const height = popup.implicitHeight;
            const positive = { status: "ok", balance: { amount: 18.42, currency: "USD", precision: 2 },
                               fetchedAt: monitor.usage.createdAt };
            monitor.usage.credits = { claude: positive };
            verify(!row.visible, "display off hides cached data");
            monitor.usage.showCredits = true;
            tryVerify(() => row.visible);
            tryVerify(() => popup.implicitHeight > height);
            for (const credit of [null, { status: "disabled", balance: positive.balance, fetchedAt: positive.fetchedAt },
                                  Object.assign({}, positive, { balance: { amount: 0, currency: "USD", precision: 2 } }),
                                  Object.assign({}, positive, { balance: { amount: "18", currency: "USD", precision: 2 } }),
                                  Object.assign({}, positive, { balance: { amount: 1, currency: "usd", precision: 2 } }),
                                  Object.assign({}, positive, { fetchedAt: null })]) {
                monitor.usage.credits = { claude: credit };
                verify(!row.visible);
                tryCompare(popup, "implicitHeight", height);
                compare(row.Accessible.ignored, true);
            }
        }

        function header(popup) {
            return root.find(popup, i => i.partsShown !== undefined);
        }

        function ring(popup) {
            return root.find(popup, i => i.objectName === "gauge");
        }

        // The colour the header ring's outer arc draws in, once at rest.
        function ringColour(popup) {
            const r = ring(popup);
            tryVerify(() => r.still, 2000, "the ring at rest");
            return String(root.all(r, i => i.playReset !== undefined).reduce((a, b) => a.radius > b.radius ? a : b).color);
        }

        // The countdown's visible Readings, in the order of the parts.
        function countdown(popup) {
            const found = [];
            const collect = i => {
                if (i.numberWidth !== undefined) {
                    if (i.visible && i.accessibleIgnored) {
                        found.push(i);
                    }
                    return;
                }
                i.children.forEach(collect);
            };
            collect(header(popup));
            return found;
        }

        function caption(popup) {
            return root.find(header(popup), i => i.text === "until reset");
        }

        // Each limit's row, in order. The ring's own limit has a row, but its
        // bar is hidden.
        function rows(popup) {
            const found = [];
            const collect = i => {
                if (i.resets !== undefined && i.level !== undefined) {
                    found.push(i);
                    return;
                }
                i.children.forEach(collect);
            };
            collect(popup);
            return found;
        }

        // The pace line under the graph.
        function paceTile(popup) {
            return root.find(popup, i => i.objectName === "pace");
        }

        function paceReading(popup) {
            return root.find(paceTile(popup), i => i.unit !== undefined && i.value !== undefined);
        }

        // The pace line's text: its caption followed by its reading, or "" while
        // the line is hidden.
        function paceText(popup) {
            const tile = paceTile(popup);
            const reading = paceReading(popup);
            return tile.visible ? [tile.caption, reading.value, reading.unit].filter(t => t !== "").join(" ") : "";
        }

        // The filled part of a row's bar.
        function fill(row) {
            return root.find(row, i => i.radius !== undefined && i.parent.radius !== undefined);
        }

        function rowText(row, text) {
            return root.find(row, i => i.text === text);
        }

        function setClaude(changes) {
            const entries = monitor.usage.entries;
            monitor.usage.entries = Object.assign({}, entries, { claude: Object.assign({}, entries.claude, changes) });
        }

        // Before the models' bars there is a bar for each limit shorter than
        // the ring's: the five-hour limit, and a weekly limit beside a monthly
        // one. A five-hour window that isn't running shows 0% and no reset
        // time. That covers Claude with no session, Codex or Go when idle
        // (they report a reset one window after the reading), and a window
        // that ended after the reading.
        function test_shorterLimits_data() {
            // A window from FakeUsage `u` that resets `left` seconds after it was made.
            const at = (percent, left, seconds) => u => ({ percent: percent, resetsAt: u.createdAt + left, windowSeconds: seconds });
            const month = u => Object.assign(u.window(55, 13 * u.day, []), { windowSeconds: 31 * u.day });
            const hours = 5 * 3600;
            const week = 7 * 86400;
            return [
                { tag: "Go", item: "opencode", entry: { weekly: month, session: at(12, 7200, hours), week: at(30, 4 * 86400, week) },
                  bars: [["5-hour limit", 12, "2h 0m"], ["Weekly limit", 30, "4d 0h"]] },
                { tag: "Go idle", item: "opencode", entry: { weekly: month, session: at(0, hours, hours), week: at(0, 4 * 86400, week) },
                  bars: [["5-hour limit", 0, ""], ["Weekly limit", 0, "4d 0h"]] },
                { tag: "Kimi", item: "kimi", entry: { weekly: month, session: at(3, 3 * 3600, hours) },
                  bars: [["5-hour limit", 3, "3h 0m"]] },
                { tag: "Claude without a session", item: "claude", entry: { session: u => null },
                  bars: [["5-hour limit", 0, ""]], models: 2 },
                { tag: "Claude's session ended since", item: "claude", entry: { session: at(40, -60, hours) },
                  bars: [["5-hour limit", 0, ""]], models: 2 },
                { tag: "Claude Ultra", item: "claude", entry: {}, bars: [], models: 2 },
                { tag: "Claude garbled", item: "claude", entry: { sessionUnknown: u => true }, bars: [], models: 2 },
                { tag: "Codex in use with no reset", item: "codex",
                  entry: { session: u => ({ percent: 40, resetsAt: null, windowSeconds: hours }) },
                  bars: [["5-hour limit", 40, ""]] },
                { tag: "Codex five hours only", item: "codex",
                  entry: { weekly: u => Object.assign(u.window(24, 3 * 3600, []), { windowSeconds: hours }) }, bars: [] },
                { tag: "Antigravity dual 5-hour", item: "antigravity",
                  entry: {
                      weekly: u => u.window(38, 5 * u.day, []),
                      scoped: u => [Object.assign({ id: "3p-weekly", label: "Claude & GPT" }, u.window(82, 4 * u.day, []))],
                      session: u => ({ label: "Gemini", percent: 14, resetsAt: u.createdAt + 3 * 3600, windowSeconds: hours }),
                      extraSessions: u => [{ id: "3p-5h", label: "Claude & GPT", percent: 44, resetsAt: u.createdAt + 2 * 3600, windowSeconds: hours }]
                  },
                  bars: [["Gemini 5-hour limit", 14, "3h 0m"], ["Claude & GPT 5-hour limit", 44, "2h 0m"]], models: 2 }
            ];
        }
        function test_shorterLimits(data) {
            const u = monitor.usage;
            const changes = {};
            Object.keys(data.entry).forEach(key => changes[key] = data.entry[key](u));
            u.entries = Object.assign({}, u.entries, {
                [data.item]: Object.assign({ status: "ok", fetchedAt: u.createdAt, scoped: [] }, u.entries[data.item] ?? {}, changes) });
            const popup = load(data.item);
            const all = rows(popup);
            compare(all.filter(r => !r.short).length, data.models ?? 1);
            const shorter = all.filter(r => r.short);
            compare(all.slice(1).map(r => r.short), [
                ...data.bars.map(() => true), ...Array((data.models ?? 1) - 1).fill(false)
            ]);
            compare(shorter.map(r => [r.limit.label, r.limit.percent, r.resets]),
                    data.bars.map(([label, percent, resets]) => [label, percent, root.localized(resets)]));
            shorter.forEach(r => {
                verify(r.visible, r.limit.label);
                compare(r.Accessible.name, r.limit.label);
                verify(rowText(r, root.localized(r.limit.percent + "%")), r.limit.label);
            });
        }

        function test_antigravityWithoutGeminiWeek() {
            const usage = monitor.usage;
            const thirdParty = Object.assign({ id: "3p-weekly", label: "Claude & GPT" },
                usage.window(100, 4 * 3600, [[6, 20], [0, 100]]));
            usage.entries = { antigravity: { status: "ok", fetchedAt: usage.createdAt, scoped: [thirdParty] } };
            const popup = load("antigravity");
            const cell = cellComponent.createObject(loaders[0], { monitor: monitor, item: "antigravity" });

            for (const gauge of [ring(popup), findChild(cell, "gauge")]) {
                verify(!Number.isFinite(gauge.value));
                compare(gauge.innerValue, 100);
                tryVerify(() => gauge.innerDrawn);
            }
            compare(cell.lines.first, "–");
            verify(cell.accessibleDescription.includes("Gemini weekly limit unavailable"));
            verify(root.texts(popup).includes("Gemini weekly limit unavailable"));
            const bars = rows(popup);
            compare(bars.length, 1);
            verify(bars[0].visible);
            compare(bars[0].limit.label, "Claude & GPT");
            verify(rowText(bars[0], root.localized("100%")));
            verify(graph(popup).visible);
        }

        // Kimi's limit is a month, and its popup says so throughout.
        function test_kimisMonth() {
            const u = monitor.usage;
            const month = Object.assign(u.window(92, 15 * u.day, [[16, 0], [8, 46], [0, 92]]), { windowSeconds: 31 * u.day });
            u.entries = Object.assign({}, u.entries, { kimi: { status: "ok", fetchedAt: u.createdAt, weekly: month, scoped: [] } });
            const popup = load("kimi");
            const shown = root.texts(popup);
            verify(shown.includes("Kimi") && shown.includes("Monthly limit"), JSON.stringify(shown));
            verify(!shown.includes("Weekly limit"), JSON.stringify(shown));
            verify(root.find(popup, i => i.caption === "This month") !== null, "the graph's tile names the month");
            // A run-out a day away shows its weekday only, as in a weekly popup.
            const said = paceText(popup);
            verify(said.startsWith("Runs out "), said);
            verify(!/[0-9]+\/[0-9]+\//.test(said), said);
            // A first check that failed has no window to say so, and the
            // popup still names the month.
            u.entries = Object.assign({}, u.entries, { kimi: { status: "error", lastError: "can't reach api.kimi.ai",
                                                               lastErrorAt: u.createdAt, reason: "offline", host: "api.kimi.ai",
                                                               retryAt: u.createdAt + 300 } });
            const failed = root.texts(load("kimi"));
            verify(failed.includes("Monthly limit") && !failed.includes("Weekly limit"), JSON.stringify(failed));
        }

        function resetNotice(popup) {
            return root.find(popup, i => i.early !== undefined && i.window !== undefined);
        }

        // Over the week's graph the poll under the pointer is marked and its
        // use, and the model limit's beside it, takes the caption's end with
        // its weekday and time, giving it back as the pointer leaves.
        function test_weekGraphHover() {
            mouseMove(root, root.width - 1, root.height - 1);
            const popup = load("claude");
            const tile = root.find(popup, i => i.graphReading !== undefined && i.caption === "This week");
            verify(tile);
            const hover = root.find(tile, i => i.points !== undefined && i.secondPoints !== undefined && i.index !== undefined);
            verify(hover && hover.points.length > 1);
            verify(!hover.activeFocusOnTab);
            compare(tile.graphReading, "");
            const last = hover.points[hover.points.length - 1];
            mouseMove(hover, last.x, hover.height / 2);
            tryCompare(hover, "index", hover.points.length - 1);
            verify(/^\S+%, Fable \S+% · \S+ \S+/.test(tile.graphReading), tile.graphReading);
            mouseMove(root, root.width - 1, root.height - 1);
            tryCompare(tile, "graphReading", "");
        }

        // A limit that started over early is told under the header, without
        // saying who reset it, while the reading carries it and the popup
        // hasn't shown it before, and never beside a failed check.
        function test_earlyResetNotice() {
            const now = Date.now() / 1000;
            const early = (at, from) => ({ at: Math.floor(at), from: from, until: Math.floor(at) + 86400 });
            const entry = monitor.usage.entries.claude;
            setClaude({ weekly: Object.assign({}, entry.weekly, { earlyReset: early(now - 3 * 3600 - 600, 62) }) });
            const popup = load("claude");
            const notice = resetNotice(popup);
            verify(notice.visible);
            compare(root.texts(notice), ["Weekly limit reset early", root.localized("3h ago"),
                                         root.localized("Your usage went from 62% to 0%.")]);
            const ago = root.find(notice, i => i.text === root.localized("3h ago"));
            verify(/^\S+ hours \S+ minutes ago$/.test(ago.Accessible.name), ago.Accessible.name);
            verify(root.all(notice, i => i.textFormat !== undefined).every(t => t.textFormat === Text.PlainText));
            // The smaller time stands on the headline's baseline.
            const headline = root.find(notice, i => i.text === "Weekly limit reset early");
            const baseline = i => i.mapToItem(notice, 0, i.baselineOffset).y;
            fuzzyCompare(baseline(ago), baseline(headline), 0.5);

            setClaude({ weekly: entry.weekly,
                        scoped: [Object.assign({}, entry.scoped[0], { earlyReset: early(now - 20, 81) })] });
            compare(root.texts(notice), ["Fable limit reset early", "just now",
                                         root.localized("Your usage went from 81% to 0%.")]);
            monitor.usage.seenResets = { claude: Math.floor(now - 20) };
            verify(!notice.visible);
            monitor.usage.seenResets = {};
            verify(notice.visible);
            failClaude(300);
            verify(!notice.visible && checkStatus(popup).visible);
        }

        function test_footerHasNoSystemMonitor_data() {
            return [{ tag: "claude", item: "claude", mirrored: false }, { tag: "codex", item: "codex", mirrored: false },
                    { tag: "claude mirrored", item: "claude", mirrored: true }, { tag: "codex mirrored", item: "codex", mirrored: true }];
        }

        function test_footerHasNoSystemMonitor(data) {
            const popup = load(data.item, data.mirrored);
            const footer = root.all(popup, i => i.systemMonitorShown !== undefined && i.position !== undefined)[0];
            verify(!footer.systemMonitorShown);
            const link = root.all(footer, i => i.text === "System Monitor")[0];
            verify(link && !link.visible);
            compare(root.all(footer, i => i.visible && i.imagePath !== undefined && String(i.imagePath).endsWith("/icons/activity.svg")).length, 0);
            const toggle = starterSwitch(popup);
            const outside = toggle.mapToItem(popup, Qt.point(data.mirrored ? toggle.width : 0, 0)).x;
            fuzzyCompare(data.mirrored ? popup.width - outside : outside, Math.round(Kirigami.Units.largeSpacing * 2), 1,
                         "no room kept for the hidden link or icon");
        }

        function test_innerLimit() {
            const popup = load("claude");
            const shown = root.texts(popup);
            for (const text of ["Claude", "Weekly limits", "until reset", "Fable", root.localized("52%"), root.localized("78%"),
                                "— All models", "- - Fable"]) {
                verify(shown.includes(text), text + " in " + JSON.stringify(shown));
            }
            verify(!shown.includes("All models"), "the header's ring is the shared limit's bar");
            verify(shown.some(t => /^THIS WEEK · resets .+ EDT$/.test(t)), JSON.stringify(shown));
            verify(!shown.some(t => t.startsWith("resets in")), "Fable resets with the week");
            verify(!shown.includes("System Monitor"), "the footer has the gear alone");
            compare(countdown(popup).map(r => [r.value, r.unit]), [[root.localized("2"), "d"], [root.localized("21"), "h"]]);
            compare(graph(popup).pollAt, monitor.usage.createdAt);
        }

        // A limit's percentage is set like the other popups' numbers. The
        // header ring's centre, which says the same, is the panel ring's.
        function test_percentInSans() {
            const found = [];
            const collect = i => {
                if (i.objectName === "gauge") {
                    return;
                }
                if (i.text === root.localized("52%") && i.font !== undefined) {
                    found.push(i);
                }
                i.children.forEach(collect);
            };
            collect(load("claude"));
            compare(found.length, 1);
            const percent = found[0];
            compare(percent.font.family, Kirigami.Theme.defaultFont.family);
            compare(percent.font.features.tnum, 1);
        }

        // The countdown is a Reading per part, stepped in place as time
        // passes; the row is spoken as one, caption included.
        function test_countdownKeepsItsReadings() {
            const popup = load("claude");
            const before = countdown(popup);
            const row = before[0].parent;
            compare(row.Accessible.name, "2 days 21 hours until reset");
            verify(caption(popup).Accessible.ignored);
            verify(before.every(r => r.accessibleIgnored));
            before.forEach(r => {
                const texts = r.children.filter(c => typeof c.text === "string");
                compare(texts.length, 2);
                verify(texts.every(t => t.Accessible.ignored), r.value + r.unit + " is not spoken on its own");
            });
            popup.nowMs += 3600 * 1000;
            const after = countdown(popup);
            compare(after.map(r => r.value + r.unit), ["2d", "20h"].map(root.localized));
            verify(after[0] === before[0] && after[1] === before[1], "the same Readings, not new ones");
            compare(row.Accessible.name, "2 days 20 hours until reset");
            popup.nowMs = (monitor.usage.entries.claude.weekly.resetsAt - 300) * 1000;
            compare(countdown(popup).map(r => r.value + r.unit), [root.localized("5m")]);
            popup.nowMs = (monitor.usage.entries.claude.weekly.resetsAt + 60) * 1000;
            compare(countdown(popup).length, 0);
            verify(root.texts(header(popup)).includes("–"), "a passed reset reads as a dash");
            verify(!root.texts(header(popup)).includes("until reset"));
        }

        // Each unit sits against its number, "5d 18h" and not "5 d 18 h":
        // the gap inside a pair is under half a space at the unit's size,
        // and the pairs stand at least a space apart.
        function test_countdownUnitsAreTight() {
            const usage = monitor.usage;
            setClaude({ weekly: usage.window(30, 5 * usage.day + 18 * 3600 + 30, []) });
            const [days, hours] = countdown(load("claude"));
            compare([days.value + days.unit, hours.value + hours.unit], ["5d", "18h"].map(root.localized));
            for (const r of [days, hours]) {
                const [number, unit] = r.children.filter(c => typeof c.text === "string");
                spaceProbe.font = unit.font;
                const gap = unit.mapToItem(r, Qt.point(0, 0)).x - number.mapToItem(r, Qt.point(number.width, 0)).x;
                verify(gap >= 0 && gap < spaceProbe.advanceWidth / 2, r.value + r.unit + ": " + gap + " px against a space of "
                       + spaceProbe.advanceWidth);
            }
            const between = hours.mapToItem(days.parent, Qt.point(0, 0)).x - days.mapToItem(days.parent, Qt.point(days.width, 0)).x;
            verify(between >= spaceProbe.advanceWidth, "the pairs " + between + " px apart");
        }

        // The pairs follow the popup's direction, the largest unit first in
        // reading order; each number stays before its unit, and the caption
        // lines up with the row's outer edge.
        function test_countdownMirrors_data() {
            return [{ tag: "plain", mirrored: false }, { tag: "mirrored", mirrored: true }];
        }

        function test_countdownMirrors(data) {
            const popup = load("claude", data.mirrored);
            const [days, hours] = countdown(popup);
            const x = r => r.mapToItem(popup, Qt.point(0, 0)).x;
            verify(data.mirrored ? x(days) > x(hours) : x(days) < x(hours), x(days) + " " + x(hours));
            verify(!days.LayoutMirroring.enabled && !hours.LayoutMirroring.enabled);
            const row = days.parent;
            const label = caption(popup);
            const rowLeft = row.mapToItem(popup, Qt.point(0, 0)).x;
            const labelLeft = label.mapToItem(popup, Qt.point(0, 0)).x;
            if (data.mirrored) {
                fuzzyCompare(labelLeft, rowLeft, 1);
            } else {
                fuzzyCompare(labelLeft + label.width, rowLeft + row.width, 1);
            }
        }

        // The ring and the bars carry the level; the countdown stays plain at
        // every level, at the limit too, and after a failed check. Once the
        // reset has passed with the reading still at 100 %, no lock-out is
        // left to count down: the dash stays plain, as in the panel, until
        // the next check brings the new week.
        function test_countdownStaysPlain_data() {
            return [{ tag: "52", percent: 52 }, { tag: "83", percent: 83 }, { tag: "91", percent: 91 },
                    { tag: "100", percent: 100 }, { tag: "100 failed", percent: 100, failed: true },
                    { tag: "100 reset passed", percent: 100, passed: true }];
        }

        function test_countdownStaysPlain(data) {
            const usage = monitor.usage;
            setClaude({ weekly: usage.window(data.percent, data.passed ? -600 : 2 * usage.day + 21 * 3600, []) });
            if (data.failed) {
                failClaude(240);
            }
            const popup = load("claude");
            let readings = countdown(popup);
            if (data.passed) {
                verify(!header(popup).partsShown);
                readings = [root.find(header(popup), i => i.numberWidth !== undefined && i.visible)];
                compare(readings[0].value, "–");
            } else {
                compare(readings.length, 2);
            }
            readings.forEach(r => compare(String(r.color), String(Kirigami.Theme.textColor)));
        }

        // After the reset the dash has no caption, yet sits where the
        // countdown did, level with the title, and the header keeps its
        // height.
        function test_dashSitsWhereTheCountdownDid() {
            const place = () => {
                const h = header(load("claude"));
                const digits = root.find(h, i => i.numberWidth !== undefined && i.visible);
                return { height: h.height, baseline: digits.mapToItem(h, Qt.point(0, digits.baselineOffset)).y };
            };
            const countdown = place();
            setClaude({ weekly: monitor.usage.window(40, -600, []) });
            const dash = place();
            compare(dash.baseline, countdown.baseline, "the headline's baseline");
            compare(dash.height, countdown.height, "the header's height");
        }

        function test_codex() {
            const popup = load("codex");
            const shown = root.texts(popup);
            verify(shown.includes("Codex") && shown.includes("Weekly limit"), JSON.stringify(shown));
            compare(countdown(popup).map(r => r.value + r.unit), ["5d", "4h"].map(root.localized));
            verify(!shown.some(t => t.startsWith("- - ")), "no dashed series without an inner ring");
            monitor.codexMark = "openai";
            try {
                verify(root.texts(popup).includes("ChatGPT"), "named for the OpenAI logo");
                verify(!root.texts(popup).includes("Codex"));
            } finally {
                monitor.codexMark = "codex";
            }
        }

        // One limit has no bars: the header's ring says the same number, and
        // "All models" contrasts with nothing. The subtitle is singular.
        function test_oneLimitHasNoBars() {
            const popup = load("codex");
            const shown = root.texts(popup);
            verify(!shown.includes("All models"), JSON.stringify(shown));
            const only = rows(popup);
            compare(only.length, 1);
            verify(!only[0].visible);
            verify(paceTile(popup).visible, "the pace still has its tile");
            verify(shown.includes("Weekly limit") && !shown.includes("Weekly limits"));
            const claude = root.texts(load("claude"));
            verify(claude.includes("Weekly limits") && !claude.includes("Weekly limit"), JSON.stringify(claude));
        }

        // A tile reads as apart from the last bar: more room under the bars
        // than between them.
        function test_barsBottomMargin() {
            const [all, fable] = rows(load("claude"));
            const column = all.parent;
            const siblings = Array.from(column.parent.children);
            const tiles = siblings.slice(siblings.indexOf(column) + 1).find(i => i.visible);
            const gap = tiles.y - (column.y + column.height);
            verify(gap > fable.y - (all.y + all.height));
        }

        // One limit with nothing to say has no bars, and its tile then sits
        // as far under the ring as the CPU popup's first tile does.
        function test_tileUnderTheHeader() {
            const usage = monitor.usage;
            setClaude({ weekly: usage.window(5, 7 * usage.day - 3 * 3600, [[0.1, 2], [0, 5]]), scoped: [] });
            const popup = load("claude");
            const only = rows(popup);
            compare(only.length, 1);
            verify(!only[0].parent.visible, "no bars");
            const loader = host.createObject(root) as Loader;
            loaders.push(loader);
            loader.setSource(Qt.resolvedUrl("../../package/contents/ui/popups/CpuPopup.qml"), { monitor: monitor });
            compare(loader.status, Loader.Ready);
            const cpu = loader.item as Item;
            waitForRendering(cpu);
            const gap = page => {
                const r = ring(page);
                const tile = root.find(page, i => i.visible && i.graphTop !== undefined);
                return tile.mapToItem(page, Qt.point(0, 0)).y - r.mapToItem(page, Qt.point(0, r.height)).y;
            };
            verify(gap(cpu) > 0);
            compare(gap(popup), gap(cpu));
        }

        // The countdown's caption shares the subtitle's baseline, plain and
        // mirrored, and the graph's tile spans the content's edges.
        function test_captionBaselineAndTileEdges_data() {
            return [{ tag: "plain", mirrored: false }, { tag: "mirrored", mirrored: true }];
        }

        function test_captionBaselineAndTileEdges(data) {
            const popup = load("claude", data.mirrored);
            const h = header(popup);
            const subtitle = root.find(h, i => i.visible && i.text === h.subtitle);
            verify(subtitle);
            const baseline = t => t.mapToItem(popup, Qt.point(0, t.baselineOffset)).y;
            fuzzyCompare(baseline(caption(popup)), baseline(subtitle), 1);
            const edge = Math.round(Kirigami.Units.largeSpacing * 2);
            const tile = root.find(popup, i => i.visible && i.graphTop !== undefined);
            const left = tile.mapToItem(popup, Qt.point(0, 0)).x;
            compare(left, edge);
            compare(left + tile.width, popup.width - edge);
        }

        // "100%" names the week graph's top at the far end of its tile's
        // caption line, over the end of the rule, and nothing is written in
        // the graph above its floor, where a line could run through it.
        // Mirrored, the caption line reads from the right and "100%" ends
        // it at the left.
        function test_scaleOnTheCaptionLine_data() {
            return [{ tag: "claude", popup: "claude", mirrored: false }, { tag: "claude mirrored", popup: "claude", mirrored: true },
                    { tag: "codex", popup: "codex", mirrored: false }, { tag: "codex mirrored", popup: "codex", mirrored: true }];
        }

        function test_scaleOnTheCaptionLine(data) {
            const page = load(data.popup, data.mirrored);
            const rules = root.all(page, i => i.visible && i.lineColor !== undefined && i.limitY !== undefined);
            verify(rules.length > 0, "a percentage graph");
            for (const rule of rules) {
                const g = rule.parent;
                let tile = g;
                while (tile.graphTop === undefined) {
                    tile = tile.parent;
                }
                const left = i => i.mapToItem(page, Qt.point(0, 0)).x;
                const top = i => i.mapToItem(page, Qt.point(0, 0)).y;
                const plotBottom = top(g) + g.plotHeight;
                const written = root.all(g, i => i.visible && i.font !== undefined && typeof i.text === "string" && i.text !== ""
                                                 && top(i) < plotBottom).map(i => i.text);
                compare(written, [], "nothing written in the graph");

                const [caption, scale] = root.all(tile, i => i.label !== undefined && i.detail !== undefined);
                compare(scale.text, root.localized("100%"));
                verify(scale.visible && !scale.truncated);
                verify(top(scale) + scale.height <= top(g), "on the caption line, over the graph");
                verify(caption.visible && caption.text !== "");
                fuzzyCompare(top(scale) + scale.baselineOffset, top(caption) + caption.baselineOffset, 0.5);
                // The text's box at the graph's far end; its ink is right-aligned in it.
                if (data.mirrored) {
                    compare(left(scale), left(g));
                    verify(left(caption) >= left(scale) + scale.width, "the caption after it");
                } else {
                    compare(left(scale) + scale.width, left(g) + g.width);
                    verify(left(caption) + caption.width <= left(scale), "the caption before it");
                }
                compare(left(rule), left(g));
                compare(rule.width, g.width, "the rule spans the graph, under the scale's end");
            }
        }

        // While the desktop clock shows system time the helper gives no
        // clock zone, and the reset reads in system time, naming no zone.
        function test_resetInSystemTime() {
            const config = createTemporaryObject(configComponent, popups);
            const helper = createTemporaryObject(usageComponent, popups, { config: config, helperPath: root.stub("system-time"),
                                                                           providers: ["claude"] });
            tryVerify(() => helper.entry("claude") !== null, 10000);
            const weekly = helper.entry("claude").weekly;
            compare(weekly.clockZone, undefined, "no zone from the helper");
            monitor.usage.entries = { claude: helper.entry("claude") };
            const shown = root.texts(load("claude"));
            const date = new Date(Math.round(weekly.resetsAt / 60) * 60 * 1000);
            const said = "THIS WEEK · resets " + Qt.locale().dayName(date.getDay(), Locale.ShortFormat) + " " + words.shortTime(date);
            verify(shown.includes(said), said + " in " + JSON.stringify(shown));
        }

        // A week the helper gives no reset time draws no rule, so its
        // caption line names no scale.
        function test_noScaleWithoutAReset() {
            setClaude({ weekly: Object.assign(monitor.usage.window(0, 6 * monitor.usage.day, []), { resetsAt: null }) });
            const popup = load("claude");
            const tile = root.find(popup, i => i.visible && i.graphTop !== undefined);
            verify(!graph(popup).placed);
            compare(tile.graphTop, "");
            verify(!root.find(tile, i => i.visible && i.text === root.localized("100%")), "no 100% on the caption line");
        }

        // With a model limit, the week's tile ends on its legend's baseline;
        // otherwise it ends on the graph's floor, with or without a run-out.
        // Either way it sits as far from the tile's bottom as the caption's
        // capitals sit from its top.
        function test_weekTilePadding_data() {
            return [{ tag: "legend", item: "claude", legend: true },
                    { tag: "graph", item: "codex", legend: false },
                    { tag: "runOut", item: "claude", legend: false, runOut: true }];
        }
        function test_weekTilePadding(data) {
            if (data.runOut) {
                const usage = monitor.usage;
                setClaude({ weekly: usage.window(60, 4 * usage.day, [[3, 0], [0, 60]]), scoped: [] });
            }
            const popup = load(data.item);
            const tile = root.find(popup, i => i.visible && i.graphTop !== undefined);
            const week = root.find(tile, i => i.mainPoints !== undefined);
            compare(tile.foot !== null, data.legend);
            if (data.runOut) {
                compare(week.runOutOpacity, 1, "with a run-out drawn");
            }
            compare(week.implicitHeight, week.plotHeight, "no room under the graph for a time");
            const caption = root.find(tile, i => i.label !== undefined && i.detail !== undefined);
            const capTop = caption.mapToItem(tile, Qt.point(0, caption.baselineOffset)).y - tile.capHeight;
            const graph = root.find(tile, i => i.mainPoints !== undefined);
            const foot = tile.foot ? tile.height - tile.foot.mapToItem(tile, Qt.point(0, tile.foot.baselineOffset)).y
                                     : tile.height - graph.mapToItem(tile, Qt.point(0, graph.height)).y;
            fuzzyCompare(foot, capTop, 1, "the foot's ink " + foot + " from the bottom, the capitals " + capTop + " from the top");
        }

        // A new reading keeps the limit's row: its bar moves to the reading
        // and the percentage counts with it, each frame in the colour of
        // the bar as drawn, so Fable turns red as its bar passes 90 %.
        function test_barsFollowTheirReadings() {
            const popup = load("claude");
            const row = rows(popup)[1];
            const bar = fill(row);
            const percent = rowText(row, root.localized("78%"));
            verify(percent, "78% beside Fable's bar");
            compare(bar.width, bar.parent.width * 0.78);
            const seen = [];
            bar.widthChanged.connect(() => seen.push([bar.width / bar.parent.width, row.level]));
            setClaude({ scoped: [Object.assign({}, monitor.usage.entries.claude.scoped[0], { percent: 95 })] });
            compare(rows(popup)[1], row, "the same row");
            compare(bar.width, bar.parent.width * 0.78, "starting from where it was");
            tryCompare(bar, "width", bar.parent.width * 0.95, 2000);
            compare(percent.text, root.localized("95%"));
            compare(String(bar.color), String(Kirigami.Theme.negativeTextColor));
            verify(seen.some(([drawn]) => drawn < 0.89) && seen.some(([drawn]) => drawn > 0.91), JSON.stringify(seen));
            verify(seen.every(([drawn, level]) => drawn < 0.895 ? level === 1 : drawn > 0.905 ? level === 2 : true),
                   "amber below 90 %, red from it, as drawn: " + JSON.stringify(seen));
        }

        // Every model's limit gets a bar, whichever limit the ring shows. The
        // shared limit has no bar, because the ring shows it.
        function test_severalLimits() {
            const usage = monitor.usage;
            setClaude({ scoped: [Object.assign({ id: "Fable", label: "Fable" }, usage.window(78, 2 * usage.day + 21 * 3600, [])),
                                 Object.assign({ id: "Sonnet", label: "Sonnet" }, usage.window(12, 4 * usage.day, []))] });
            const popup = load("claude");
            const shown = root.texts(popup);
            for (const text of ["Fable", "Sonnet", "78%", "12%", "resets in 4d 0h"].map(root.localized)) {
                verify(shown.includes(text), text + " in " + JSON.stringify(shown));
            }
            verify(!shown.includes("All models"), JSON.stringify(shown));
            compare(rows(popup).map(r => r.visible), [false, true, true]);
            verify(!shown.some(t => t.startsWith("- - ")), "two limits and no choice: no inner ring");
        }

        // The pace line says the one thing worth saying about the pace, and
        // always sits under the graph. Its caption names a model when the line
        // is about one, and its reading is in the text colour. Times are
        // rounded the way the line rounds them.
        function test_paceLine_data() {
            const day = 86400;
            const window = (percent, left, points) => ({ percent: percent, left: left, points: points });
            return [
                { tag: "modelOut", expect: u => {
                    // Fable: 78 % four days and three hours in.
                    const w = u.entries.claude.scoped[0];
                    const start = w.resetsAt - w.windowSeconds;
                    return "Fable runs out " + wallClock(u, start + (u.createdAt - start) * 100 / 78, 600);
                } },
                { tag: "allOutFirst",
                  weekly: window(60, 4 * day, [[3, 0], [2, 20], [1, 40], [0, 60]]),
                  scoped: [{ id: "Fable", label: "Fable", w: window(30, 4 * day, [[3, 0], [0, 30]]) }],
                  expect: u => "Runs out " + wallClock(u, u.createdAt + 2 * day, 600) },
                // With both limits on course to run out, the sooner one is said.
                { tag: "bothOutModelSooner",
                  weekly: window(60, 4 * day, [[3, 0], [0, 60]]),
                  scoped: [{ id: "Fable", label: "Fable", w: window(90, 4 * day, [[3, 0], [0, 90]]) }],
                  expect: u => "Fable runs out " + wallClock(u, u.createdAt - 3 * day + 3 * day * 100 / 90, 600) },
                { tag: "bothOutWeekSooner",
                  weekly: window(85, 4 * day, [[3, 0], [0, 85]]),
                  scoped: [{ id: "Fable", label: "Fable", w: window(60, 4 * day, [[3, 0], [0, 60]]) }],
                  expect: u => "Runs out " + wallClock(u, u.createdAt - 3 * day + 3 * day * 100 / 85, 600) },
                // A run-out still ahead outranks a model's limit already reached.
                { tag: "outBeforeModelReached",
                  weekly: window(60, 4 * day, [[3, 0], [0, 60]]),
                  scoped: [{ id: "Fable", label: "Fable", w: window(100, 4 * day, [[3, 0], [1, 100], [0, 100]]) }],
                  expect: u => "Runs out " + wallClock(u, u.createdAt + 2 * day, 600) },
                { tag: "oneLimitOut",
                  weekly: window(60, 4 * day, [[3, 0], [2, 20], [1, 40], [0, 60]]), scoped: [],
                  expect: u => "Runs out " + wallClock(u, u.createdAt + 2 * day, 600) },
                { tag: "lasts",
                  weekly: window(30, 4 * day, [[3, 0], [0, 30]]), scoped: [],
                  expect: u => root.localized("At this pace 70% by the reset") },
                { tag: "everyModelLockedOut",
                  weekly: window(100, 2 * day, [[3, 50], [2, 100], [0, 100]]),
                  expect: u => "Ran out " + wallClock(u, u.createdAt - 2 * day, 60) },
                { tag: "reachedAtAnUnknownTime",
                  weekly: window(100, 2 * day, []), scoped: [],
                  expect: u => "Ran out –" },
                { tag: "modelReached",
                  scoped: [{ id: "Fable", label: "Fable", w: window(100, 2 * day + 21 * 3600, [[1, 90], [0.5, 100], [0, 100]]) }],
                  expect: u => "Fable ran out " + wallClock(u, u.createdAt - day / 2, 60) },
                // A runaway first day already warns.
                { tag: "runawayFirstDay",
                  weekly: window(70, 7 * day - 18 * 3600, [[0.75, 0], [0, 70]]), scoped: [],
                  expect: u => "Runs out "
                      + wallClock(u, u.createdAt - 18 * 3600 + day * 100 / 70, 600) },
                // A quiet one has nothing to say, and never says it is too early.
                { tag: "quietFirstDay",
                  weekly: window(5, 7 * day - 3 * 3600, [[0.1, 2], [0, 5]]), scoped: [], expect: u => "" },
                { tag: "resetPassed",
                  weekly: window(40, -60, [[3, 10], [0, 40]]), scoped: [], expect: u => "" },
                // Projected from a reading an hour and a half old, while
                // checks fail, the run-out has already passed: it may have
                // happened, not still to come. The reading greys with the
                // reading.
                { tag: "staleRunOutPast", ago: 5400,
                  weekly: window(99, 3 * day, [[4, 0], [0.0625, 99]]), scoped: [],
                  expect: u => "May have run out "
                      + wallClock(u, u.createdAt - 4 * day + (4 * day - 5400) * 100 / 99, 600) },
                { tag: "staleModelRunOutPast", ago: 5400,
                  weekly: window(20, 3 * day, [[4, 0], [0.0625, 20]]),
                  scoped: [{ id: "Fable", label: "Fable", w: window(99, 3 * day, [[4, 0], [0.0625, 99]]) }],
                  expect: u => "Fable may have run out "
                      + wallClock(u, u.createdAt - 4 * day + (4 * day - 5400) * 100 / 99, 600) },
                { tag: "staleAllRunOutPast", ago: 5400,
                  weekly: window(99, 3 * day, [[4, 0], [0.0625, 99]]),
                  scoped: [{ id: "Fable", label: "Fable", w: window(20, 3 * day, [[4, 0], [0.0625, 20]]) }],
                  expect: u => "May have run out "
                      + wallClock(u, u.createdAt - 4 * day + (4 * day - 5400) * 100 / 99, 600) },
                // At the longest interval a reading just under two hours
                // old is still grey and says the pace; at two hours it is
                // struck, and nothing of it is shown.
                { tag: "staleTwoHours", ago: 7200,
                  weekly: window(99, 3 * day, [[4, 0], [7200 / day, 99]]), scoped: [], expect: u => "" },
                { tag: "staleUnderTwoHours", ago: 7140,
                  weekly: window(60, 3 * day, [[4, 0], [7140 / day, 60]]), scoped: [],
                  expect: u => "Runs out "
                      + wallClock(u, u.createdAt - 4 * day + (4 * day - 7140) * 100 / 60, 600) }
            ];
        }

        function wallClock(usage, epoch, step) {
            return words.weekdayTime(Math.round(epoch / step) * step, usage.entries.claude.weekly);
        }

        function test_paceLine(data) {
            const usage = monitor.usage;
            const changes = {};
            if (data.weekly) {
                changes.weekly = usage.window(data.weekly.percent, data.weekly.left, data.weekly.points);
            }
            if (data.scoped) {
                changes.scoped = data.scoped.map(s => Object.assign({ id: s.id, label: s.label },
                                                                    usage.window(s.w.percent, s.w.left, s.w.points)));
            }
            if (data.ago !== undefined) {
                // Checks an hour apart keep a reading in grey for two hours.
                usage.refreshMinutes = 60;
                Object.assign(changes, { fetchedAt: usage.createdAt - data.ago, lastError: "HTTP Error 500",
                                         lastErrorAt: usage.createdAt - 600 });
            }
            setClaude(changes);
            const popup = load("claude");
            const expected = data.expect(usage);
            compare(paceText(popup), expected);
            if (expected === "") {
                return;
            }
            const reading = paceReading(popup);
            compare(String(reading.color), String(data.ago === undefined ? Kirigami.Theme.textColor : Style.dim(Kirigami.Theme.textColor)));
            const g = graph(popup);
            verify(paceTile(popup).mapToItem(popup, Qt.point(0, 0)).y >= g.mapToItem(popup, Qt.point(0, g.height)).y,
                   "the line sits under the graph");
        }

        // The caption sits at the start of the row and the reading at the
        // end, on one baseline, mirrored in a right-to-left language. The
        // dashes sit between them, next to the reading.
        function test_paceLineLayout_data() {
            return [{ tag: "left to right", mirrored: false }, { tag: "right to left", mirrored: true }];
        }

        function test_paceLineLayout(data) {
            const popup = load("claude", data.mirrored);
            const line = paceTile(popup);
            verify(line.visible && line.keyed && !line.stacked);
            const caption = root.find(line, i => i.label !== undefined && i.detail !== undefined);
            const reading = paceReading(popup);
            const x = i => i.mapToItem(line, Qt.point(0, 0)).x;
            const baseline = i => i.mapToItem(line, Qt.point(0, i.baselineOffset)).y;
            fuzzyCompare(baseline(caption), baseline(reading), 1);
            const inner = line.width - line.horizontalPadding;
            if (data.mirrored) {
                compare(x(reading), line.horizontalPadding, "the reading at the left");
                fuzzyCompare(x(caption) + caption.width, inner, 1);
                compare(caption.effectiveHorizontalAlignment, Text.AlignRight);
            } else {
                compare(x(reading) + Math.ceil(reading.implicitWidth), inner, "the reading at the right");
                compare(x(caption), line.horizontalPadding);
            }
            const key = root.find(line, i => i.spacing === 2 && i.children.length >= 2);
            verify(key.visible);
            verify(data.mirrored ? x(key) > x(reading) + reading.implicitWidth : x(key) + key.width < x(reading), "beside the reading");
        }

        // When the row is too narrow for both, the reading moves under the
        // caption.
        function test_paceLineStacks() {
            const popup = load("claude");
            const line = paceTile(popup);
            const reading = paceReading(popup);
            const caption = root.find(line, i => i.label !== undefined && i.detail !== undefined);
            const tall = line.implicitHeight;
            line.Layout.maximumWidth = line.horizontalPadding * 2 + reading.implicitWidth + 4;
            tryVerify(() => line.stacked, 1000);
            verify(line.implicitHeight > tall);
            verify(reading.mapToItem(line, Qt.point(0, 0)).y >= caption.mapToItem(line, Qt.point(0, caption.height)).y, "under it");
        }

        function resetsTile(popup) {
            return root.find(popup, i => i.objectName === "resets");
        }

        // An account's banked resets get their own line under the pace line,
        // laid out the same way and as tall. Each reset is a ticket with the
        // time left until it expires, soonest first, in the neutral colour
        // within three days. Past three, there are two tickets and a count of
        // the rest; resets with no expiry are plain tickets. The expiries
        // below are offsets from now. A long caption still leaves the two
        // lines one above the other.
        function test_bankedResets_data() {
            const day = 86400;
            return [
                { tag: "none", slots: null },
                { tag: "one", banked: { count: 1, expires: [19 * day + 3600] }, slots: [["19d", false]] },
                { tag: "three, one expiring", banked: { count: 3, expires: [21 * day + 60, 2 * day + 60, 12 * day + 60] },
                  slots: [["2d", true], ["12d", false], ["21d", false]] },
                { tag: "five", banked: { count: 5, expires: [4, 9, 15, 20, 28].map(d => d * day + 60) },
                  slots: [["4d", false], ["9d", false], ["+3", false]] },
                { tag: "no expiries", banked: { count: 2, expires: [] }, slots: [["", false], ["", false]] },
                { tag: "a wide pace", banked: { count: 1, expires: [19 * day + 3600] }, slots: [["19d", false]],
                  scoped: [{ id: "codex_bengalfox", label: "GPT-5.3-Codex-Spark", percent: 90 }] }
            ];
        }

        function test_bankedResets(data) {
            const usage = monitor.usage;
            const codex = Object.assign({}, usage.entries.codex);
            if (data.banked) {
                codex.bankedResets = { count: data.banked.count, expires: data.banked.expires.map(at => usage.createdAt + at) };
            }
            if (data.scoped) {
                codex.scoped = data.scoped.map(s => Object.assign({ id: s.id, label: s.label },
                                                                  usage.window(s.percent, codex.weekly.resetsAt - usage.createdAt,
                                                                               [[1.8, 0], [0, s.percent]])));
            }
            usage.entries = Object.assign({}, usage.entries, { codex: codex });
            const popup = load("codex");
            const pace = paceTile(popup);
            const tile = resetsTile(popup);
            const graphTile = root.find(popup, i => i.caption === "This week");
            verify(pace.visible, "the pace has its line");
            compare(pace.width, graphTile.width, "the pace takes the whole width");
            if (!data.slots) {
                verify(!tile.visible);
                return;
            }
            verify(tile.visible);
            const tickets = root.find(tile, i => i.slots !== undefined);
            compare(tickets.slots.map(slot => [slot.text, slot.soon]), data.slots.map(([text, soon]) => [root.localized(text), soon]));
            // A screen reader hears the tickets' name, which counts the
            // resets, and not the caption before it.
            verify(/\bbanked resets?\b/.test(tickets.Accessible.name), tickets.Accessible.name);
            verify(root.find(tile, i => i.label !== undefined && i.detail !== undefined).Accessible.ignored,
                   "the caption isn't read a second time");
            const shown = root.texts(tile);
            data.slots.filter(([text]) => text !== "").forEach(([text]) => verify(shown.includes(root.localized(text)), text));
            if (data.scoped) {
                verify(paceText(popup).startsWith("GPT-5.3-Codex-Spark "), paceText(popup));
            }
            // One above the other, equally wide, and equally tall unless one
            // has stacked its reading under its caption.
            compare(tile.width, graphTile.width);
            verify(tile.y >= pace.y + pace.height, "under the pace");
            compare(tile.x, pace.x);
            if (!pace.stacked) {
                compare(tile.height, pace.height);
            }
            // The tickets sit at the end of the row, centred vertically like
            // the pace line's reading.
            compare(tickets.mapToItem(tile, Qt.point(0, 0)).x + Math.ceil(tickets.implicitWidth), tile.width - tile.horizontalPadding);
            fuzzyCompare(tickets.mapToItem(tile, Qt.point(0, 0)).y + tickets.height / 2, tile.height / 2, 1);
        }

        // A struck-out reading shows no tickets. When the pace has nothing to
        // say, the tickets are the only line under the graph.
        function test_bankedResetsAlone() {
            const usage = monitor.usage;
            const banked = { count: 1, expires: [usage.createdAt + 19 * usage.day] };
            setClaude({ weekly: usage.window(5, 7 * usage.day - 3 * 3600, [[0.1, 2], [0, 5]]), scoped: [], bankedResets: banked });
            const popup = load("claude");
            verify(!paceTile(popup).visible, "a quiet first day says nothing of the pace");
            const tile = resetsTile(popup);
            verify(tile.visible);
            compare(tile.width, root.find(popup, i => i.caption === "This week").width);
            const graphTile = root.find(popup, i => i.caption === "This week");
            verify(tile.y >= graphTile.y + graphTile.height, "straight under the graph");

            failClaude(600);
            tryCompare(ring(popup), "struck", 1, 3000);
            verify(!tile.visible, "struck, nothing of the reading shows");
        }

        // A run-out is said to ten minutes, but never at or after the reset
        // it comes before: one that would round up past the reset, or into
        // its last minute, rounds down.
        function test_runOutBeforeTheReset_data() {
            // The reset is `past` seconds after a ten-minute mark two days
            // out, and the week runs out `before` seconds ahead of it.
            return [{ tag: "rounds up past the reset", past: 420, before: 90, said: 0 },
                    { tag: "rounds up into its last minute", past: 30, before: 70, said: -600 },
                    { tag: "rounds down", past: 420, before: 200, said: 0 },
                    { tag: "rounds up", past: 900, before: 590, said: 600 }];
        }

        function test_runOutBeforeTheReset(data) {
            const usage = monitor.usage;
            const mark = Math.ceil(usage.createdAt / 600) * 600 + 2 * usage.day;
            const weekly = Object.assign(usage.window(50, 0, []), { resetsAt: mark + data.past });
            // At 50 %, polled as long after the week began as the run-out
            // falls before its end.
            const start = weekly.resetsAt - weekly.windowSeconds;
            setClaude({ weekly: weekly, scoped: [], fetchedAt: start + (weekly.windowSeconds - data.before) / 2 });
            const popup = load("claude");
            compare(popup.paces[0].state, "out");
            compare(popup.paces[0].runOut, weekly.resetsAt - data.before);
            const said = mark + data.said;
            verify(said <= weekly.resetsAt - 60);
            compare(paceText(popup), "Runs out " + words.weekdayTime(said, weekly));
        }

        // Ten minutes on the clock the time is shown in: in a zone a quarter
        // hour off the hour, such as Nepal's, a run-out on the UTC grid would
        // always read as five past.
        function test_runOutRoundsOnTheWallClock() {
            const usage = monitor.usage;
            const weekly = usage.window(60, 4 * usage.day, [[3, 0], [0, 60]]);
            const systemOffset = -new Date(weekly.resetsAt * 1000).getTimezoneOffset() * 60;
            const offset = systemOffset === 20700 ? 31500 : 20700;
            weekly.clockZone = { offset: offset, abbreviation: "NPT" };
            setClaude({ weekly: weekly, scoped: [] });
            const popup = load("claude");
            const p = popup.paces[0];
            compare(p.state, "out");
            const said = Math.round((p.runOut + offset) / 600) * 600 - offset;
            compare(paceText(popup), "Runs out " + words.weekdayTime(said, weekly));
        }

        // Only a limit's reading sets its colour, amber from 75 % and red from
        // 90 %: a run-out before the reset leaves the row's percentage and
        // bar and the header's ring at their own level, and says so in the
        // pace line alone.
        function test_paceNeverRaisesThePopupsLevel() {
            const red = String(Kirigami.Theme.negativeTextColor);
            const amber = String(Kirigami.Theme.neutralTextColor);
            const plain = String(Kirigami.Theme.textColor);
            let popup = load("claude");
            let [all, fable] = rows(popup);
            compare(popup.paces[1].state, "out", "Fable on course to run out");
            compare(fable.level, 1);
            compare(String(rowText(fable, root.localized("78%")).color), amber);
            compare(String(fill(fable).color), amber);
            compare(all.level, 0);
            compare(String(rowText(all, root.localized("52%")).color), plain);
            compare(String(fill(all).color), plain);
            compare(ringColour(popup), plain);

            const usage = monitor.usage;
            setClaude({ weekly: usage.window(39, 5 * usage.day, [[2, 0], [0, 39]]) });
            popup = load("claude");
            [all, fable] = rows(popup);
            compare(popup.paces[0].state, "out", "the week on course to run out at 39 %");
            compare(all.level, 0);
            compare(String(rowText(all, root.localized("39%")).color), plain);
            compare(ringColour(popup), plain);

            // 91 % is red, whatever the pace.
            setClaude({ weekly: usage.window(91, 3600, [[6.9, 0], [0, 91]]), scoped: [] });
            popup = load("claude");
            compare(ringColour(popup), red);
        }

        // The first switch shown: a session's, or the week's alone.
        function starterSwitch(popup) {
            return root.find(popup, i => i.visualPosition !== undefined && i.visible);
        }

        function starterSwitches(popup) {
            return root.all(popup, i => i.visualPosition !== undefined && i.visible);
        }

        function starterStatus(popup) {
            return root.find(popup, i => i.maximumLineCount === 2 && i.elide === Text.ElideRight);
        }

        // The text beside the track, which turns the switch too.
        function starterLabel(popup) {
            return root.find(popup, i => i.visible && i.text === starterSwitch(popup).text && i.contentWidth !== undefined);
        }

        // A polish or binding loop in the footer, which Qt 6.6 reports where
        // later Qt doesn't.
        function failOnFooterLoops() {
            failOnWarning(/polish loop|Binding loop/);
        }

        function configureButton(popup) {
            return root.find(popup, i => i.objectName === "configureButton");
        }

        // Include the centred 18 px gear's room and its 24 px viewBox's inset.
        readonly property real iconSlack: Kirigami.Units.iconSizes.smallMedium * (2 / 22 + 18 / 22 * 2.04 / 24)

        // A starter for the plan's windows as they stand, unless it gives
        // its own, with each switched on while it is enabled.
        function setStarter(item, starter) {
            const can = starter.windows ?? monitor.usage.startable(item);
            monitor.usage.starters = Object.assign({}, monitor.usage.starters, {
                [item]: Object.assign({ at: null, next: null, reason: null, windows: can, on: starter.enabled ? can : [] }, starter)
            });
        }

        function starterFor(row, item) {
            return StarterStates.starter(row, monitor.usage.createdAt, monitor.usage.startable(item));
        }

        // FakeUsage's Codex plan has only a week to start.
        function test_starterSwitch_data() {
            return [{ tag: "claude", item: "claude", label: "Auto start session" },
                    { tag: "codex", item: "codex", label: "Auto start week" },
                    { tag: "opencode", item: "opencode", label: "Auto start session" }];
        }

        // The switch sits in the footer, left of the configure button, its
        // label the same in every state and its status under it: dim while
        // the starter holds as planned, full when something went wrong.
        function test_starterSwitch(data) {
            failOnFooterLoops();
            const popup = load(data.item);
            const toggle = starterSwitch(popup);
            const status = starterStatus(popup);
            verify(toggle && status);
            const button = configureButton(popup);
            verify(toggle.mapToItem(popup, Qt.point(0, 0)).y > popup.height / 2, "in the footer");
            // The rest of the footer's width, up to a gap before the button.
            const row = toggle.parent;
            fuzzyCompare(row.mapToItem(popup, Qt.point(row.width, 0)).x,
                         button.mapToItem(popup, Qt.point(0, 0)).x - Kirigami.Units.largeSpacing - Kirigami.Units.smallSpacing, 0.5);
            compare(toggle.mapToItem(popup, Qt.point(0, 0)).x, Math.round(Kirigami.Units.largeSpacing * 2), "on the readings' edge");
            fuzzyCompare(button.mapToItem(popup, Qt.point(button.width - button.rightPadding - iconSlack, 0)).x,
                         popup.width - Math.round(Kirigami.Units.largeSpacing * 2), 0.5, "the icon's drawing on the readings' far edge");
            const label = starterLabel(popup);
            verify(status.mapToItem(popup, Qt.point(0, 0)).y >= label.mapToItem(popup, Qt.point(0, label.height)).y, "under the label");
            // The last line's baseline two large spacings above the popup's
            // edge, as the label's capitals are below the footer's rule.
            const lastBaseline = status.mapToItem(popup, Qt.point(0, status.height)).y - (status.height / 2 - status.baselineOffset);
            fuzzyCompare(popup.height - lastBaseline, Math.round(Kirigami.Units.largeSpacing * 2), 1);
            const texts = toggle.parent.texts;
            StarterStates.ROWS.filter(row => (row.only ?? data.item) === data.item).forEach(row => {
                const starter = starterFor(row, data.item);
                setStarter(data.item, starter);
                compare(toggle.text, data.label, row.state);
                compare(toggle.checked, row.enabled, row.state);
                compare(status.text, texts.starterStatus(data.item, starter, popup.nowMs), row.state);
                verify(status.text !== "", row.state);
                compare(String(status.color), String(row.failed ? Kirigami.Theme.textColor : Style.dim(Kirigami.Theme.textColor)), row.state);
                compare(toggle.Accessible.name, data.label, row.state);
                compare(toggle.Accessible.description, status.text, row.state);
                verify(status.Accessible.ignored, "read once, from the switch");
            });
        }

        // A switch for each window the plan lets Ringside start, a session's
        // above a week's, and the status under both; none, and no footer,
        // for a plan with nothing to start.
        function test_starterSwitchesFollowThePlan_data() {
            return [{ tag: "codex session and week", item: "codex", windows: ["session", "week"],
                      labels: ["Auto start session", "Auto start week"],
                      off: "When either ends, Ringside sends Codex a one-word message to start the next one." },
                    { tag: "codex week", item: "codex", windows: ["week"], labels: ["Auto start week"],
                      off: "When a week ends, Ringside sends Codex a one-word message to start the next one." },
                    { tag: "codex session", item: "codex", windows: ["session"], labels: ["Auto start session"],
                      off: "When a session ends, Ringside sends Codex a one-word message to start the next one." },
                    { tag: "claude session", item: "claude", windows: ["session"], labels: ["Auto start session"],
                      off: "When a session ends, Ringside sends Claude a one-word message to start the next one." },
                    { tag: "claude nothing to start", item: "claude", windows: [], labels: [], off: "" }];
        }

        function test_starterSwitchesFollowThePlan(data) {
            failOnFooterLoops();
            setStarter(data.item, { enabled: false, state: "off", windows: data.windows });
            const popup = load(data.item);
            const button = configureButton(popup);
            compare(starterSwitches(popup).map(t => t.text), data.labels);
            compare(button.leadItem !== null, data.labels.length > 0, "the footer holds the switches, or nothing");
            if (data.labels.length === 0) {
                compare(root.all(popup, i => i.visible && i.visualPosition !== undefined).length, 0);
                return;
            }
            const status = starterStatus(popup);
            compare(status.text, data.off);
            const y = i => i.mapToItem(popup, Qt.point(0, 0)).y;
            const middle = i => y(i) + i.height / 2;
            const labels = starterSwitches(popup).map(t => root.find(popup, i => i.visible && i.text === t.text && i.contentWidth !== undefined));
            starterSwitches(popup).forEach((toggle, index) => {
                compare(toggle.Accessible.name, data.labels[index]);
                compare(toggle.Accessible.description, status.text);
                if (data.labels.length > 1) {
                    fuzzyCompare(middle(toggle.indicator), middle(labels[index]), 1, toggle.text + ": level with its label");
                }
            });
            verify(y(status) >= y(labels[labels.length - 1]) + labels[labels.length - 1].height - 0.5, "under the last label");
            if (data.labels.length > 1) {
                const [session, week] = starterSwitches(popup);
                compare(session.nextItemInFocusChain(true), week);
                compare(week.nextItemInFocusChain(true), button);
                fuzzyCompare(middle(button), (y(labels[0]) + y(status) + status.height) / 2, 1, "the icon on the whole block");
                // Each turns its own window, and a report moves each.
                mouseClick(week);
                compare(monitor.usage.starterRequests, [["codex", "week", true]]);
                verify(week.checked && !session.checked);
                monitor.usage.answerStarter();
                setStarter("codex", { enabled: true, on: ["session"], state: "waiting", next: monitor.usage.createdAt + 3600,
                                      windows: data.windows });
                verify(session.checked && !week.checked);
            }
        }

        function test_providerStarterSwitchHidesThePopupControl() {
            const popup = load("codex");
            const toggle = starterSwitch(popup);
            const button = configureButton(popup);
            verify(toggle.visible && button.leadItem !== null);
            monitor.usage.starterOptions = Object.assign({}, monitor.usage.starterOptions, { codex: false });
            verify(!toggle.visible);
            verify(!toggle.parent.parent.visible, "the footer keeps no room for the hidden starter");
            verify(button.leadItem === null);
            compare(root.all(toggle.parent, i => i.visible && i.Accessible && !i.Accessible.ignored).length, 0,
                    "no starter control remains exposed to assistive technology");
            monitor.usage.starterOptions = Object.assign({}, monitor.usage.starterOptions, { codex: true });
            verify(toggle.visible && toggle.parent.parent.visible);
            verify(button.leadItem !== null);
        }

        // With the setting off the switches are hidden, and keep the rows
        // their plan gives them: GridLayout refuses two items in one cell,
        // hidden or not.
        function test_hiddenStarterSwitchesKeepTheirRows() {
            failOnWarning(/already taken/);
            setStarter("codex", { enabled: false, state: "off", windows: ["session", "week"] });
            monitor.usage.starterOptions = Object.assign({}, monitor.usage.starterOptions, { codex: false });
            const popup = load("codex");
            waitForRendering(popup);
            monitor.usage.starterOptions = Object.assign({}, monitor.usage.starterOptions, { codex: true });
            waitForRendering(popup);
            const [session, week] = starterSwitches(popup);
            verify(week.mapToItem(popup, Qt.point(0, 0)).y > session.mapToItem(popup, Qt.point(0, 0)).y,
                   "the week's switch under the session's");
        }

        function test_starterToggle_data() {
            return [{ tag: "sticks", sticks: true }, { tag: "refused", sticks: false }];
        }

        // A click asks the helper for the change and shows it at once; the
        // helper's report then decides, and a refused change snaps back.
        function test_starterToggle(data) {
            const usage = monitor.usage;
            usage.starterSticks = data.sticks;
            const popup = load("codex");
            const toggle = starterSwitch(popup);
            mouseClick(toggle);
            compare(usage.starterRequests, [["codex", "week", true]]);
            verify(toggle.checked, "shown as asked while the helper runs");
            usage.answerStarter();
            compare(toggle.checked, data.sticks);
            compare(usage.starter("codex").enabled, data.sticks);
            // The switch still follows the reports after a click.
            setStarter("codex", { enabled: true, state: "waiting", next: usage.createdAt + 3600 });
            verify(toggle.checked);
            setStarter("codex", { enabled: false, state: "off" });
            verify(!toggle.checked);
            compare(usage.starterRequests.length, 1, "a report runs nothing");
        }

        // Tab reaches the switch, then the configure button; Space and Return
        // turn it.
        function test_starterKeyboard() {
            const popup = load("claude");
            const toggle = starterSwitch(popup);
            const button = configureButton(popup);
            verify(toggle.activeFocusOnTab && button.activeFocusOnTab);
            compare(toggle.nextItemInFocusChain(true), button);
            compare(button.nextItemInFocusChain(false), toggle);
            toggle.forceActiveFocus();
            keyClick(Qt.Key_Space);
            keyClick(Qt.Key_Return);
            compare(monitor.usage.starterRequests, [["claude", "session", true], ["claude", "session", false]]);
        }

        // The track and the label turn the switch, the status under them
        // doesn't: turning it spends usage, so a click that lands on the
        // explanation must not.
        function test_starterTurnsFromTheTrackAndLabelOnly() {
            failOnFooterLoops();
            const usage = monitor.usage;
            const popup = load("claude");
            const toggle = starterSwitch(popup);
            mouseClick(starterStatus(popup));
            compare(usage.starterRequests, [], "the status");
            verify(!toggle.checked);
            mouseClick(starterLabel(popup));
            compare(usage.starterRequests, [["claude", "session", true]], "the label");
            verify(toggle.checked);
            mouseClick(toggle);
            compare(usage.starterRequests, [["claude", "session", true], ["claude", "session", false]], "the track");
            verify(!toggle.checked);
        }

        // The track and the configure icon are centred on the label and the
        // status together, whether the status takes one line, two, or none,
        // and while the switch is struck and disabled; and the room left of
        // the track and right of the icon's drawing is the same, and the
        // readings' margin, in either direction of writing. Returns the
        // lines the status takes.
        function checkFooterIsCentred(popup, mirrored, tag) {
            const toggle = starterSwitch(popup);
            const status = starterStatus(popup);
            const button = configureButton(popup);
            const label = starterLabel(popup);
            const rect = i => ({ left: i.mapToItem(popup, Qt.point(0, 0)).x, right: i.mapToItem(popup, Qt.point(i.width, 0)).x,
                                 top: i.mapToItem(popup, Qt.point(0, 0)).y, bottom: i.mapToItem(popup, Qt.point(0, i.height)).y });
            const margin = Math.round(Kirigami.Units.largeSpacing * 2);
            verify(waitForPolish(popup.Window.window), "the footer is laid out");
            const block = { top: rect(label).top, bottom: rect(status).bottom };
            const middle = (block.top + block.bottom) / 2;
            const track = rect(toggle.indicator);
            const icon = rect(button);
            fuzzyCompare((track.top + track.bottom) / 2, middle, 1, tag + ": the track on the text");
            fuzzyCompare((icon.top + icon.bottom) / 2, middle, 1, tag + ": the icon on the text");
            const drawing = { left: icon.left + button.leftPadding + iconSlack, right: icon.right - button.rightPadding - iconSlack };
            const room = mirrored ? { start: drawing.left, end: popup.width - track.right }
                                  : { start: track.left, end: popup.width - drawing.right };
            fuzzyCompare(room.start, room.end, 1, tag + ": the same room at both sides");
            fuzzyCompare(room.start, margin, 1, tag + ": the readings' margin");
            return status.text === "" ? 0 : status.lineCount;
        }

        // In every state the footer is centred as above, and the status
        // takes the lines it says, with no room kept for a line it doesn't
        // have: its last baseline sits as far from the popup's edge as the
        // switch's label is from the footer's rule, and the label stays
        // where it is.
        function test_starterFooterInEveryState_data() {
            return [{ tag: "claude", item: "claude", mirrored: false }, { tag: "codex", item: "codex", mirrored: false },
                    { tag: "claude right to left", item: "claude", mirrored: true }];
        }

        function test_starterFooterInEveryState(data) {
            failOnFooterLoops();
            const popup = load(data.item, data.mirrored);
            const status = starterStatus(popup);
            const label = starterLabel(popup);
            const labelY = label.mapToItem(popup, Qt.point(0, 0)).y;
            const lines = {};
            const heights = {};
            let lineHeight = NaN;
            // An unknown state says nothing, the shortest status there is.
            StarterStates.ROWS.concat([{ state: "later", enabled: true }]).forEach(row => {
                setStarter(data.item, starterFor(row, data.item));
                const tag = row.state + " " + (row.reason ?? "");
                lines[checkFooterIsCentred(popup, data.mirrored, tag)] = true;
                verify(status.contentHeight <= status.height + 0.5, status.text);
                verify(status.height <= status.contentHeight + 0.5, "no empty line under the status: " + tag);
                lineHeight = status.contentHeight / status.lineCount;
                const lastBaseline = status.mapToItem(popup, Qt.point(0, 0)).y + status.baselineOffset + (status.lineCount - 1) * lineHeight;
                verify(Math.abs(popup.implicitHeight - lastBaseline - Math.round(Kirigami.Units.largeSpacing * 2)) <= 1,
                       tag + ": last baseline " + (popup.implicitHeight - lastBaseline) + " px from the edge");
                compare(label.mapToItem(popup, Qt.point(0, 0)).y, labelY, tag);
                heights[status.lineCount] = popup.implicitHeight;
            });
            verify(lines[0] && lines[2], "statuses of none and of two lines: " + Object.keys(lines));
            verify(heights[1] !== undefined && heights[2] !== undefined, "statuses of one line and of two: " + Object.keys(heights));
            verify(Math.abs(heights[2] - heights[1] - lineHeight) <= 1,
                   "a second line adds one line: " + (heights[2] - heights[1]));
        }

        function test_starterFooterIsCentredWhileStruck_data() {
            return [{ tag: "left to right", mirrored: false }, { tag: "right to left", mirrored: true }];
        }

        // The same while struck, where the switch is disabled, for the
        // status in two lines and in one.
        function test_starterFooterIsCentredWhileStruck(data) {
            failOnFooterLoops();
            setStarter("claude", { enabled: true, state: "waiting", next: monitor.usage.createdAt + 3600 });
            failClaude(600);
            const popup = load("claude", data.mirrored);
            verify(!starterSwitch(popup).enabled);
            compare(checkFooterIsCentred(popup, data.mirrored, "struck"), 2);
            // No status here is short enough for one line at this width, so
            // a translation stands in for one.
            root.translations = { "Can be changed once Ringside can check your usage again.": "Held." };
            try {
                compare(checkFooterIsCentred(popup, data.mirrored, "struck, one line"), 1);
            } finally {
                root.translations = {};
            }
        }

        // A status too long for its two lines, such as one with a long
        // error, reads in full from a tool tip while the pointer is on the
        // status or the switch, or the switch has keyboard focus.
        function test_starterLongStatusHasAToolTip() {
            const popup = load("claude");
            const toggle = starterSwitch(popup);
            const status = starterStatus(popup);
            const tip = status.resources.find(r => r.delay !== undefined && r.text !== undefined);
            verify(tip);
            tip.delay = 1;
            setStarter("claude", { enabled: true, state: "failed", reason: "not-installed" });
            waitForRendering(popup);
            verify(!status.truncated);
            mouseMove(status, 2, 2);
            wait(tip.delay + 200);
            verify(!tip.visible, "a status that fits needs none");

            const error = "The usage helper exited with code 1: PermissionError: [Errno 13] Permission denied: "
                        + "'/home/someone/.local/state/ringside/.starter.kvt5gezx.tmp'";
            setStarter("claude", { enabled: true, state: "failed", reason: "switch", error: error });
            waitForRendering(popup);
            verify(status.truncated);
            const full = toggle.parent.texts.starterStatus("claude", monitor.usage.starter("claude"), popup.nowMs);
            verify(full.endsWith(error));
            mouseMove(status, 3, 3);
            tryVerify(() => tip.visible, 5000);
            compare(tip.text, full);
            mouseMove(popup, 1, 1);
            tryVerify(() => !tip.visible, 5000);
            mouseMove(toggle, toggle.width / 2, toggle.height / 2);
            tryVerify(() => tip.visible, 5000);
            mouseMove(popup, 1, 1);
            tryVerify(() => !tip.visible, 5000);
            toggle.forceActiveFocus(Qt.TabFocusReason);
            tryVerify(() => tip.visible, 5000);
        }

        // While Claude is struck its switch stays where the user put it but
        // can't be turned, by pointer or keys, and the line under it says
        // why. While the reading is grey, and once a check succeeds, it
        // works as before. Codex's is its own.
        function test_starterHeldWhileStruck_data() {
            return [{ tag: "on", on: true }, { tag: "off", on: false }];
        }

        function test_starterHeldWhileStruck(data) {
            const usage = monitor.usage;
            setStarter("claude", data.on ? { enabled: true, state: "waiting", next: usage.createdAt + 3600 } : { enabled: false, state: "off" });
            failClaude(300);
            const popup = load("claude");
            const toggle = starterSwitch(popup);
            const status = starterStatus(popup);
            const own = () => toggle.parent.texts.starterStatus("claude", usage.starter("claude"), popup.nowMs);
            verify(toggle.enabled, "a grey reading keeps it");
            compare(status.text, own());

            failClaude(600);
            verify(!toggle.enabled);
            compare(toggle.checked, data.on, "where the user put it");
            const said = "Can be changed once Ringside can check your usage again.";
            compare(status.text, said);
            compare(String(status.color), String(Style.dim(Kirigami.Theme.textColor)));
            compare(toggle.Accessible.description, said);
            mouseClick(toggle);
            mouseClick(starterLabel(popup));
            toggle.forceActiveFocus();
            keyClick(Qt.Key_Space);
            keyClick(Qt.Key_Return);
            compare(usage.starterRequests, [], "nothing sent");
            compare(toggle.checked, data.on);
            verify(starterSwitch(load("codex")).enabled, "Codex's own works");

            setClaude({ lastError: undefined, fetchedAt: Date.now() / 1000 });
            verify(toggle.enabled, "back with a good check");
            compare(status.text, own());
            mouseClick(toggle);
            compare(usage.starterRequests, [["claude", "session", !data.on]]);
        }

        // The label stands a large spacing clear of the switch, and the
        // status under it starts where the label does and reads the same
        // way, in either direction of writing.
        function test_starterLabelHasRoom_data() {
            return [{ tag: "left to right", mirrored: false }, { tag: "right to left", mirrored: true }];
        }

        function test_starterLabelHasRoom(data) {
            failOnFooterLoops();
            const popup = load("claude", data.mirrored);
            const toggle = starterSwitch(popup);
            const status = starterStatus(popup);
            const label = starterLabel(popup);
            verify(label);
            const x = (i, at) => i.mapToItem(popup, Qt.point(at, 0)).x;
            const track = toggle.indicator;
            compare(label.effectiveHorizontalAlignment, data.mirrored ? Text.AlignRight : Text.AlignLeft);
            compare(status.effectiveHorizontalAlignment, label.effectiveHorizontalAlignment);
            if (data.mirrored) {
                compare(x(track, 0) - x(label, label.width), Kirigami.Units.largeSpacing);
                compare(x(status, status.width), x(label, label.width));
            } else {
                compare(x(label, 0) - x(track, track.width), Kirigami.Units.largeSpacing);
                compare(x(status, 0), x(label, 0));
            }
        }

        function test_signedOut() {
            monitor.usage.entries = { claude: { status: "signed_out" } };
            const shown = root.texts(load("claude"));
            verify(shown.includes("Run claude in a terminal to sign in."), JSON.stringify(shown));
            verify(!shown.includes("All models") && !shown.includes("until reset"), JSON.stringify(shown));
            verify(!shown.some(t => /pace|runs? out|by the reset/i.test(t)), JSON.stringify(shown));
            monitor.usage.entries = {};
            monitor.usage.helperError = "python3 was not found on the Plasma session's PATH.";
            verify(root.texts(load("codex")).includes(monitor.usage.helperError));
        }

        // While the first check runs the header's ring waits, as the
        // panel's does, with "Checking your usage…" for the subtitle, and
        // nothing says to sign in. A first check that fails strikes it and
        // says why under the header.
        function test_loading() {
            monitor.usage.entries = {};
            monitor.usage.pending = ["claude"];
            const popup = load("claude");
            const r = ring(popup);
            verify(r.loading);
            compare([r.dotsShown, r.text], [1, ""]);
            const shown = root.texts(popup);
            verify(shown.includes("Checking your usage…"), JSON.stringify(shown));
            verify(!shown.some(t => /sign in|Weekly limit|until reset|failed/.test(t)), JSON.stringify(shown));
            verify(!checkStatus(popup).visible);

            const now = Math.floor(Date.now() / 1000);
            setClaude({ status: "error", lastError: "can't reach api.anthropic.com: timed out", lastErrorAt: now,
                        reason: "offline", host: "api.anthropic.com", retryAt: now + 300 });
            verify(!r.loading && r.cancelled);
            tryCompare(r, "struck", 1, 3000);
            const status = checkStatus(popup);
            verify(status.visible);
            const w = status.texts;
            const after = root.texts(popup);
            verify(after.includes("Last check failed at " + w.timeOfDay(now, popup.nowMs)), JSON.stringify(after));
            verify(after.includes("Can't reach api.anthropic.com. " + w.nextCheckText("claude", popup.nowMs)), JSON.stringify(after));
            verify(after.includes("Weekly limit") && !after.includes("Checking your usage…"), JSON.stringify(after));
        }

        // What merge() adds to Claude's entry when its check failed, with the
        // reading taken `age` seconds before now.
        function failClaude(age, changes) {
            const now = Date.now() / 1000;
            setClaude(Object.assign({ fetchedAt: now - age, lastError: "can't reach api.anthropic.com: timed out",
                                      lastErrorAt: Math.floor(now), reason: "offline", host: "api.anthropic.com",
                                      retryAt: Math.floor(now) + 300 }, changes ?? {}));
        }

        function checkStatus(popup) {
            return root.find(popup, i => i.weekly !== undefined && i.texts !== undefined);
        }

        function tryAgain(popup) {
            return root.find(checkStatus(popup), i => i.text === "Try again");
        }

        // Under the header: a small struck ring, when the check failed, and
        // why, with the readings' time and the next check, all as written,
        // never as markup. The readings stay, in grey: the header's ring,
        // the bars and their numbers, with no lone dash for the countdown.
        function test_failedCheckGreysTheReading() {
            failClaude(300, { lastError: "<b>HTTP Error 500</b>", reason: "other" });
            const popup = load("claude");
            const status = checkStatus(popup);
            verify(status.visible);
            const shown = root.texts(status);
            const e = popup.entry;
            const w = status.texts;
            verify(shown.includes("Last check failed at " + w.timeOfDay(e.lastErrorAt, popup.nowMs)), JSON.stringify(shown));
            const said = "<b>HTTP Error 500</b>. The readings below are from " + w.timeOfDay(e.fetchedAt, popup.nowMs) + ". "
                + w.nextCheckText("claude", popup.nowMs);
            verify(shown.includes(said), JSON.stringify(shown) + " lacks " + said);
            const next = monitor.usage.nextCheck("claude");
            verify(w.nextCheckText("claude", popup.nowMs).includes(root.sameDay(next, popup.nowMs) ? w.timeOfDay(next, popup.nowMs)
                                                                                              : w.weekdayTime(next, null)));
            verify(root.find(status, i => i.text === said).textFormat === Text.PlainText);
            const sign = root.find(status, i => i.objectName === "gauge");
            verify(sign.cancelled && sign.struck === 1 && sign.Accessible.ignored, "the panel's sign, struck");

            const r = ring(popup);
            verify(r.stale && !r.cancelled, "the header's ring keeps the reading, in grey");
            tryCompare(r, "greyed", 1, 3000);
            compare(r.text, root.localized("52%"));
            // In the dim text colour, which keeps it legible, not the arc's grey.
            const number = root.find(r, i => i !== r && i.text === r.text && i.color !== undefined);
            compare(String(number.color), String(Style.dim(Kirigami.Theme.textColor)));
            const all = rows(popup);
            compare(all.length, 2);
            const dim = String(Style.dim(Kirigami.Theme.textColor));
            for (const row of all) {
                compare(fill(row).color, Qt.alpha(Kirigami.Theme.textColor, 0.42), row.limit.label + "'s bar");
                compare(String(rowText(row, root.localized(row.limit.id === "" ? "52%" : "78%")).color), dim);
            }
            verify(!root.texts(header(popup)).includes("–"), "no lone dash");
            const g = graph(popup);
            verify(g.failed && g.grey);
        }

        // The hatching runs from the last reading to now. Checks an hour
        // apart keep a reading in grey for the longest, two hours, a few
        // pixels of the week.
        function test_failedGraphHatchesTheGap() {
            monitor.usage.refreshMinutes = 60;
            failClaude(7140);
            const popup = load("claude");
            const g = graph(popup);
            const gap = root.find(g, i => i.from !== undefined && i.clip === true);
            verify(gap.visible && gap.width >= 2, "hatched: " + gap.width);
            compare(gap.x, Math.round(g.xAt(popup.pollAt)));
            compare(gap.x + gap.width, g.markerShownX);
            setClaude({ lastError: undefined });
            verify(!gap.visible, "gone with the next good check");
        }

        // Without a failed check, a week whose reset has passed is still
        // this week's until the next check brings the new one.
        function test_passedResetIsThisWeekWhileChecksSucceed() {
            setClaude({ weekly: monitor.usage.window(52, -600, []) });
            const shown = root.texts(load("claude"));
            verify(shown.some(t => /^THIS WEEK · resets .+$/.test(t)), JSON.stringify(shown));
        }

        // A reading from a week that has since reset is struck whatever its
        // age: nothing of that week is shown, and the status says the week
        // reset.
        function test_failedPastTheReset() {
            const usage = monitor.usage;
            failClaude(8 * 3600, { weekly: usage.window(52, -2 * 3600, [[4, 0], [0.4, 52]]) });
            const popup = load("claude");
            const r = ring(popup);
            verify(r.cancelled && !r.stale);
            compare(r.struck, 1, "struck as it opens");
            compare(r.text, "");
            compare(rows(popup).length, 0);
            verify(!graph(popup).visible, "no graph of last week either");
            const shown = root.texts(popup);
            verify(!shown.some(t => /WEEK/.test(t)), JSON.stringify(shown));
            const w = checkStatus(popup).texts;
            verify(shown.some(t => t.includes("The week reset at " + w.resetDate(popup.weekly) + ", with no reading since.")),
                   JSON.stringify(shown));
            compare(header(popup).subtitle, "Weekly limits", "as many as the reading had");
        }

        // Once the reading is two check intervals old the popup strikes it
        // as the panel does, and shows nothing of it: the header's ring is
        // struck with no number, and the countdown, the bars, the pace line
        // and the graph go. The status under the header stays,
        // saying when the last reading was taken. The check that finds the
        // reading too old strikes it with the popup open, and the next good
        // check brings it all back.
        function test_struckHidesTheReadings() {
            failClaude(300);
            const popup = load("claude");
            const r = ring(popup);
            const g = graph(popup);
            const paceShown = () => paceTile(popup).visible;
            verify(r.stale && !r.cancelled, "grey first");
            verify(g.visible && rows(popup).length === 2 && paceShown() && countdown(popup).length > 0, "with its readings");

            failClaude(600);
            verify(r.cancelled && !r.stale);
            tryCompare(r, "struck", 1, 3000);
            compare(r.text, "");
            compare(rows(popup).length, 0);
            verify(!g.visible, "no graph");
            compare(countdown(popup).length, 0);
            const shown = root.texts(popup);
            verify(!shown.some(t => /%|until reset|WEEK|pace|run out|^–$/.test(t)), JSON.stringify(shown));
            compare(header(popup).subtitle, "Weekly limits", "as many as the reading had");
            const status = checkStatus(popup);
            verify(status.visible);
            const w = status.texts;
            const e = popup.entry;
            verify(shown.includes("Last check failed at " + w.timeOfDay(e.lastErrorAt, popup.nowMs)), JSON.stringify(shown));
            const said = "Can't reach api.anthropic.com. The last reading is from " + w.timeOfDay(e.fetchedAt, popup.nowMs) + ". "
                + w.nextCheckText("claude", popup.nowMs);
            verify(shown.includes(said), JSON.stringify(shown) + " lacks " + said);

            setClaude({ lastError: undefined, fetchedAt: Date.now() / 1000 });
            verify(!r.cancelled && !r.stale);
            tryCompare(r, "struck", 0, 3000);
            tryCompare(r, "text", root.localized("52%"), 3000);
            verify(g.visible && rows(popup).length === 2 && paceShown() && countdown(popup).length > 0, "its readings back");
            verify(!checkStatus(popup).visible);
        }

        // A fresh reading greyed or struck with the popup open, as when the
        // machine wakes two intervals after the last good check, lays the
        // popup out anew in one go: Qt 6.6 reports a polish loop where it
        // can't.
        function test_failsWhileOpen_data() {
            return [{ tag: "grey", age: 300, struck: false }, { tag: "struck", age: 600, struck: true }];
        }

        function test_failsWhileOpen(data) {
            failOnWarning(/polish loop|Binding loop/);
            const popup = load("claude");
            const r = ring(popup);
            verify(!r.stale && !r.cancelled, "fresh");
            failClaude(data.age);
            compare(r.cancelled, data.struck);
            compare(r.stale, !data.struck);
            tryCompare(r, "struck", data.struck ? 1 : 0, 3000);
            verify(waitForPolish(popup.Window.window), "the failed popup is laid out");
            compare(rows(popup).length, data.struck ? 0 : 2);
            verify(checkStatus(popup).visible);
            // Its reason wraps to the room the layout then gives it.
            const reason = root.find(checkStatus(popup), i => i.wrapMode === Text.Wrap);
            verify(reason.lineCount > 1);
            compare(reason.width, reason.parent.width);
        }

        // "Try again" only when a check would really ask, and it asks.
        function test_tryAgain_data() {
            return [
                { tag: "hold over", minutes: 15, ran: 400, retryAt: -100, shown: true },
                { tag: "held", minutes: 15, ran: 400, retryAt: 200, shown: false },
                { tag: "held, internet back since", minutes: 5, ran: 60, retryAt: 240, answered: 1, shown: true },
                { tag: "held, internet back before the failure", minutes: 5, ran: 60, retryAt: 240, answered: -1, shown: false },
                { tag: "rate limited, internet back", minutes: 15, ran: 400, retryAt: 3000, reason: "rate-limited", answered: 1,
                  shown: false }
            ];
        }

        function test_tryAgain(data) {
            const usage = monitor.usage;
            const now = Date.now() / 1000;
            usage.refreshMinutes = data.minutes;
            usage.lastRun = now - data.ran;
            failClaude(600, { retryAt: now + data.retryAt, reason: data.reason ?? "offline" });
            if (data.answered !== undefined) {
                usage.answeredAt = usage.entry("claude").lastErrorAt + data.answered;
            }
            const popup = load("claude");
            const button = tryAgain(popup);
            compare(button.visible, data.shown);
            if (!data.shown) {
                return;
            }
            compare(button.Accessible.description, "Check Claude's limits now");
            mouseClick(button);
            compare(usage.checks, 1);
            verify(!button.visible, "gone while the check runs");
            verify(root.texts(checkStatus(popup)).some(t => t.endsWith(" Checking now.")), JSON.stringify(root.texts(popup)));
        }

        // The button comes as the hold ends, with the popup open.
        function test_tryAgainWhenTheHoldEnds() {
            const usage = monitor.usage;
            const now = Date.now() / 1000;
            usage.refreshMinutes = 15;
            usage.lastRun = now - 400;
            failClaude(600, { retryAt: now + 2 });
            const button = tryAgain(load("claude"));
            verify(!button.visible, "held");
            tryVerify(() => button.visible, 4000, "the hold is over");
        }

        // The helper's own failure is said plainly; its message, which
        // names the Python error, is for screen readers.
        function test_helperFailureInWords_data() {
            return [{ tag: "helper", reason: "helper", said: "The usage helper stopped",
                      message: "The usage helper exited with code 1: KeyError: 'weekly'" },
                    { tag: "files", reason: "files", said: "The usage helper couldn't read or write its files",
                      message: "The usage helper exited with code 1: PermissionError: [Errno 13] Permission denied: '/x'" },
                    { tag: "provider", reason: "offline", said: "Can't reach", message: "", lastError: "can't reach api.anthropic.com: timed out" }];
        }

        function test_helperFailureInWords(data) {
            failClaude(600, { lastError: data.lastError ?? data.message, reason: data.reason });
            const popup = load("claude");
            const said = root.find(checkStatus(popup), i => typeof i.text === "string" && i.text.startsWith(data.said));
            verify(said !== null, JSON.stringify(root.texts(popup)));
            compare(said.Accessible.description, data.message);
        }

        // The pace is measured to the poll the reading came from, so a
        // reading hours old doesn't understate the rate.
        function test_paceFromThePoll() {
            const usage = monitor.usage;
            setClaude({ fetchedAt: usage.createdAt - 6 * 3600 });
            const popup = load("claude");
            compare(popup.pollAt, usage.createdAt - 6 * 3600);
            verify(graph(popup).stale, "a reading six hours old is marked");
            setClaude({ fetchedAt: undefined });
            compare(popup.pollAt, usage.entries.claude.weekly.history[usage.entries.claude.weekly.history.length - 1][0]);
        }

        // The graph draws only the run-out the pace line names. With the week
        // and Fable both on course to run out, the line gives the sooner one;
        // when that's a model limit the graph has no line for, the graph
        // draws no run-out. Each week began four days
        // and three hours ago.
        function test_graphDrawsTheRunOutSaid_data() {
            return [{ tag: "modelSooner", weekly: 62, scoped: [["Fable", 78]], said: 1, drawn: true },
                    { tag: "weekSooner", weekly: 85, scoped: [["Fable", 60]], said: 0, drawn: true },
                    { tag: "offTheRing", weekly: 30, scoped: [["Fable", 90], ["Opus", 70]], inner: "Opus", said: 1, drawn: false }];
        }

        function test_graphDrawsTheRunOutSaid(data) {
            const usage = monitor.usage;
            const left = 2 * usage.day + 21 * 3600;
            usage.innerChoices = { claude: data.inner ?? "", codex: "" };
            setClaude({ weekly: usage.window(data.weekly, left, [[4.125, 0], [0, data.weekly]]),
                        scoped: data.scoped.map(([id, percent]) => Object.assign({ id: id, label: id },
                                                                                 usage.window(percent, left, [[4.125, 0], [0, percent]]))) });
            const popup = load("claude");
            verify(popup.paces.every(p => p.state === "out" || p.state === "lasts"), JSON.stringify(popup.paces));
            compare(popup.paceEvent.index, data.said);
            verify(paceTile(popup).visible);
            const g = graph(popup);
            if (!data.drawn) {
                verify(!Number.isFinite(g.runOutAt));
                compare(g.runOutOpacity, 0, "no run-out drawn");
                verify(!paceTile(popup).keyed, "so the line keys to none");
                return;
            }
            compare(g.runOutOpacity, 1, "a run-out drawn");
            const said = popup.paces[data.said];
            compare(g.runOutX, Math.round(g.xAt(said.runOut)));
            compare(g.shownRunOutLevel, rows(popup)[data.said].level, "in its limit's level");
            const when = popup.runOutWhen(popup.limits[data.said], said);
            verify(paceText(popup).endsWith(" " + when), "the time the line gives");
            // The line's dashes are drawn in the colour of the graph's dashed line.
            const line = paceTile(popup);
            verify(line.keyed);
            const tone = [Kirigami.Theme.textColor, Kirigami.Theme.neutralTextColor, Kirigami.Theme.negativeTextColor][g.shownRunOutLevel];
            compare(String(line.keyColor), String(Qt.alpha(tone, 0.6 * tone.a)));
        }

        function test_emptyHistory() {
            const usage = monitor.usage;
            setClaude({ weekly: usage.window(0, 6 * usage.day, []), scoped: [] });
            const g = graph(load("claude"));
            verify(g.placed);
            compare(g.mainPoints.length, 0);
            verify(!g.stale);
            verify(!Number.isFinite(g.runOutAt));
        }

        function test_fullWeek() {
            const usage = monitor.usage;
            const history = [];
            for (let days = 6.95; days >= 0; days -= 0.25) {
                history.push([days, Math.round((7 - days) / 7 * 88)]);
            }
            setClaude({ weekly: usage.window(88, 3600, history), scoped: [] });
            const popup = load("claude");
            const g = graph(popup);
            compare(g.mainPoints.length, history.length);
            verify(g.mainPoints[0].x >= 0 && g.mainPoints[g.mainPoints.length - 1].x <= g.width);
        }
    }

    Words {
        id: words
        monitor: null
    }

    // Expectations follow the running locale's digits and names, so these
    // pass under any locale.
    TestCase {
        name: "UsageWords"

        readonly property real nowMs: 1000000 * 1000
        // 11:00 UTC on Sunday 27 September 2026: 7:00 AM in New York.
        readonly property real sunday: Date.UTC(2026, 8, 27, 11, 0, 0) / 1000

        function local(text) {
            const zero = Qt.locale().zeroDigit.codePointAt(0);
            return text.replace(/[0-9]/g, c => String.fromCodePoint(zero + Number(c)));
        }

        function test_countdownParts_data() {
            return [
                { tag: "days", left: 5 * 86400 + 18 * 3600 + 7 * 60, expected: [["5", "d"], ["18", "h"]] },
                { tag: "daysLeadingOnly", left: 5 * 86400 + 18 * 3600 + 7 * 60, leadingOnly: true, expected: [["5", "d"]] },
                { tag: "oneDayLeadingOnly", left: 86400 + 30 * 60, leadingOnly: true, expected: [["1", "d"]] },
                { tag: "lastDayLeadingOnly", left: 23 * 3600 + 5 * 60, leadingOnly: true, expected: [["23", "h"]] },
                { tag: "hours", left: 5 * 3600 + 12 * 60, expected: [["5", "h"], ["12", "m"]] },
                { tag: "hoursLeadingOnly", left: 3600 + 2 * 60, leadingOnly: true, expected: [["1", "h"]] },
                { tag: "anHourAndNoMinutes", left: 3600, expected: [["1", "h"], ["0", "m"]] },
                { tag: "minutes", left: 12 * 60, expected: [["12", "m"]] },
                { tag: "lastMinutesLeadingOnly", left: 59 * 60, leadingOnly: true, expected: [["59", "m"]] },
                { tag: "passedLeadingOnly", left: -60, leadingOnly: true, expected: [] },
                { tag: "passed", left: -60, expected: [] },
                { tag: "noReset", left: NaN, expected: [] }
            ];
        }
        function test_countdownParts(data) {
            const parts = words.countdownParts(nowMs / 1000 + data.left, nowMs, data.leadingOnly ?? false);
            compare(parts.length, data.expected.length);
            data.expected.forEach((pair, i) => {
                compare(parts[i].value, local(pair[0]), data.tag + " " + i);
                compare(parts[i].unit, pair[1], data.tag + " " + i);
            });
            // countdown() spells out the same parts.
            if (!data.leadingOnly) {
                compare(words.countdown(nowMs / 1000 + data.left, nowMs), parts.map(p => p.value + p.unit).join(" "));
            }
        }

        function test_weekdayTime() {
            const locale = Qt.locale();
            const spelled = date => locale.dayName(date.getDay(), Locale.ShortFormat) + " " + words.shortTime(date);
            // 7:30 UTC on Friday 25 September 2026, two days before the reset.
            const friday = Date.UTC(2026, 8, 25, 7, 30) / 1000;
            // Read as of the day before, so the time shows its weekday only.
            const now = (friday - 86400) * 1000;
            const systemOffset = -new Date(sunday * 1000).getTimezoneOffset() * 60;

            // A clock zone three hours east of UTC, or five when that is
            // system time, reads as its own wall clock and names no zone.
            const east = systemOffset === 3 * 3600 ? 5 : 3;
            const elsewhere = { resetsAt: sunday, clockZone: { offset: east * 3600, abbreviation: "XYZ" } };
            compare(words.weekdayTime(friday, elsewhere, now), spelled(new Date(2026, 8, 25, 7 + east, 30)));

            // A clock zone that matches system time at the reset, and no zone
            // at all, read in system time.
            const here = { resetsAt: sunday, clockZone: { offset: systemOffset, abbreviation: "XYZ" } };
            compare(words.weekdayTime(friday, here, now), spelled(new Date(friday * 1000)));
            compare(words.weekdayTime(friday, { resetsAt: sunday }, now), spelled(new Date(friday * 1000)));
            compare(words.weekdayTime(friday, null, now), spelled(new Date(friday * 1000)));

            compare(words.weekdayTime(NaN, elsewhere), "");
        }

        function test_duration_data() {
            return [
                { tag: "daysAndHours", left: 2 * 86400 + 21 * 3600, expected: "2 days 21 hours" },
                { tag: "oneDay", left: 86400 + 20 * 60, expected: "1 day" },
                { tag: "hoursAndMinutes", left: 3600 + 5 * 60, expected: "1 hour 5 minutes" },
                { tag: "minutes", left: 60, expected: "1 minute" }
            ];
        }
        function test_duration(data) {
            compare(words.duration(nowMs / 1000 + data.left, nowMs), data.expected);
        }

        function test_resetDateInTheClockZone() {
            const time = words.shortTime(new Date(2026, 8, 27, 7, 0));
            compare(words.resetDate({ resetsAt: sunday, clockZone: { offset: -4 * 3600, abbreviation: "EDT" } }),
                    Qt.locale().dayName(0, Locale.ShortFormat) + " " + time + " EDT");
            // Claude reports its reset a second before the hour.
            compare(words.resetDate({ resetsAt: sunday - 1, clockZone: { offset: -4 * 3600, abbreviation: "EDT" } }),
                    Qt.locale().dayName(0, Locale.ShortFormat) + " " + time + " EDT");
        }

        function test_resetDateInSystemTime() {
            const date = new Date(sunday * 1000);
            compare(words.resetDate({ resetsAt: sunday }),
                    Qt.locale().dayName(date.getDay(), Locale.ShortFormat) + " " + words.shortTime(date));
            compare(words.resetDate({ resetsAt: null }), "");
        }

        // A month's reset shows its date, because a weekday alone could be
        // any of four or five days in the month. Any time six or more days
        // from now also shows its date, in a monthly or weekly popup, because
        // its weekday could be read as this week's. A nearer time shows its
        // weekday only, as the auto start times do.
        function test_aMonthsTimesCarryTheirDate() {
            const month = { resetsAt: sunday, windowSeconds: 30 * 86400 };
            const date = new Date(sunday * 1000);
            const weekday = Qt.locale().dayName(date.getDay(), Locale.ShortFormat);
            const day = weekday + " " + date.toLocaleDateString(Qt.locale(), Locale.ShortFormat);
            compare(words.resetDate(month), day + " " + words.shortTime(date));
            for (const window of [month, { resetsAt: sunday, windowSeconds: 7 * 86400 }]) {
                compare(words.weekdayTime(sunday, window, (sunday - 6 * 86400) * 1000), day + " " + words.shortTime(date));
                compare(words.weekdayTime(sunday, window, (sunday + 6 * 86400) * 1000), day + " " + words.shortTime(date));
                compare(words.weekdayTime(sunday, window, (sunday - 5 * 86400) * 1000), weekday + " " + words.shortTime(date));
            }
            compare(words.resetPassedText(month), "The month reset at " + words.resetDate(month) + ", with no reading since.");
            const week = { resetsAt: sunday, windowSeconds: 7 * 86400 };
            compare(words.resetPassedText(week), "The week reset at " + words.resetDate(week) + ", with no reading since.");
            verify(words.monthly(month));
            verify(!words.monthly(week) && !words.monthly({ resetsAt: sunday, windowSeconds: 5 * 3600 }) && !words.monthly(null));
        }

        function test_kimisOwnWords() {
            compare(words.providerName("kimi"), "Kimi");
            compare(words.signInHint("kimi"), "Sign in to Kimi Code, or connect Kimi For Coding in OpenCode.");
            compare(words.failureReason("kimi", { reason: "expired", host: "", lastError: "x" }),
                    "Kimi Code's sign-in has expired. Open Kimi Code to renew it.");
        }

        function test_openCodeGosOwnWords() {
            compare(words.providerName("opencode"), "OpenCode Go");
            compare(words.signInHint("opencode"), "Run opencode auth login opencode in a terminal to sign in.");
            compare(words.failureReason("opencode", { reason: "expired", host: "", lastError: "x" }),
                    "OpenCode's sign-in has expired. Open OpenCode to renew it.");
            compare(words.failureReason("opencode", { reason: "not-subscribed", host: "opencode.ai", lastError: "x" }),
                    "This OpenCode account doesn't have OpenCode Go.");
        }

        function test_antigravitysOwnWords() {
            compare(words.providerName("antigravity"), "Antigravity");
            compare(words.signInHint("antigravity"), "Run agy in a terminal to sign in.");
            compare(words.failureReason("antigravity", { reason: "not-installed", host: "", lastError: "x" }),
                    "Plasma can't find Antigravity CLI (agy). Install it, set where it is under AI Providers, or turn Antigravity off in Panel Items.");
            compare(words.failureReason("antigravity", { reason: "timeout", host: "", lastError: "x" }),
                    "Antigravity didn't answer in time.");
            compare(words.failureReason("antigravity", { reason: "rate-limited", retryAt: Date.now() / 1000 + 3000 }),
                    "Google asked Ringside to wait before checking again.");
        }

        function test_timeOfDay() {
            const noon = new Date(2026, 8, 27, 12, 0).getTime();
            const earlier = new Date(2026, 8, 27, 9, 15);
            compare(words.timeOfDay(earlier.getTime() / 1000, noon), words.shortTime(earlier));
            const yesterday = new Date(2026, 8, 26, 9, 15);
            const shortDate = yesterday.toLocaleDateString(Qt.locale(), Locale.ShortFormat);
            verify(words.timeOfDay(yesterday.getTime() / 1000, noon).includes(shortDate), "another day gives the date");
        }

        // The session starter's status for each state, Claude and Codex, with
        // a time today and on another day. Times are on the clock the helper
        // gives the starter, New York's here: it is Tuesday 6 October 2026,
        // 10 PM there. Day -1 is 29 September.
        function test_starterStatus_data() {
            const T = (h, m) => ({ day: 6, h: h, m: m });
            const W = (h, m) => ({ day: 7, h: h, m: m });
            const F = (h, m) => ({ day: 9, h: h, m: m });
            const rows = (item, list) => list.map(r => ({
                tag: item + ":" + r[0], item: item,
                starter: item === "codex" ? Object.assign({ window: "session" }, r[1]) : r[1], expected: r[2]
            }));
            const off = { enabled: false, state: "off" };
            return rows("claude", [
                ["off", off, ["When a session ends, Ringside sends Claude a one-word message to start the next one."]],
                ["waiting", { state: "waiting", next: T(23, 40) }, ["The next session starts at %1.", T(23, 40)]],
                ["waitingTomorrow", { state: "waiting", next: W(1, 46) }, ["The next session starts %1.", W(1, 46)]],
                ["confirming", { state: "confirming", at: T(23, 30), next: T(23, 35) },
                 ["Started a session at %1. Confirming at %2.", T(23, 30), T(23, 35)]],
                ["started", { state: "started", at: T(23, 30), next: W(4, 30) },
                 ["Started a session at %1. The next one starts %2.", T(23, 30), W(4, 30)]],
                // Claude's reset comes a second early; it reads to the minute.
                ["weekly", { state: "weekly", next: F(20, 33), early: 1 },
                 ["Weekly limit reached. The next session starts %1, when the limit resets.", F(20, 33)]],
                ["weeklyNextWeek", { state: "weekly", next: { day: 12, h: 23, m: 0 } },
                 ["Weekly limit reached. The next session starts %1, when the limit resets.", { day: 12, h: 23, m: 0 }]],
                ["notInstalled", { state: "failed", reason: "not-installed" }, ["Can't start a session: Claude Code isn't installed."]],
                ["program", { state: "failed", reason: "program" },
                 ["Can't start a session: the claude program set in Settings can't be run."]],
                ["signedOut", { state: "failed", reason: "signed-out" },
                 ["Can't start a session: Claude Code is signed out. Run claude in a terminal to sign in."]],
                ["notSubscription", { state: "failed", reason: "not-subscription" },
                 ["Can't start a session: Claude Code isn't signed in with a Claude subscription."]],
                ["notResponding", { state: "failed", reason: "not-responding", next: T(22, 5) },
                 ["Can't start a session: Claude Code isn't responding. Trying again at %1.", T(22, 5)]],
                ["notRespondingTomorrow", { state: "failed", reason: "not-responding", next: W(0, 0) },
                 ["Can't start a session: Claude Code isn't responding. Trying again %1.", W(0, 0)]],
                ["unchecked", { state: "failed", reason: "unchecked", next: T(22, 5) },
                 ["Couldn't check the limits. Trying again at %1.", T(22, 5)]],
                ["uncheckedTomorrow", { state: "failed", reason: "unchecked", next: W(0, 0) },
                 ["Couldn't check the limits. Trying again %1.", W(0, 0)]],
                ["notSent", { state: "failed", reason: "not-sent", next: T(22, 15) },
                 ["Couldn't start a session. Trying again at %1.", T(22, 15)]],
                ["retrying", { state: "retrying", at: T(23, 30), next: T(23, 35) },
                 ["Couldn't confirm the session started at %1. Trying once more at %2.", T(23, 30), T(23, 35)]],
                ["paused", { state: "paused", next: W(4, 35) }, ["Couldn't confirm two sessions in a row. Paused until %1.", W(4, 35)]],
                // The helper itself failed to run the start; the widget retries.
                ["startFailed", { state: "failed", reason: "helper", at: T(23, 30), next: T(23, 35), error: "The usage helper exited with code 1: boom" },
                 ["Couldn't start a session. Trying again at %1. The usage helper exited with code 1: boom", T(23, 35)]],
                ["startFailedTomorrow", { state: "failed", reason: "helper", at: T(23, 30), next: W(4, 35), error: "" },
                 ["Couldn't start a session. Trying again %1.", W(4, 35)]],
                ["pausedToday", { state: "paused", next: T(23, 55) }, ["Couldn't confirm two sessions in a row. Paused until %1.", T(23, 55)]],
                ["switchFailed", { state: "failed", reason: "switch", error: "The usage helper exited with code 1: boom" },
                 ["Couldn't change the switch: The usage helper exited with code 1: boom"]]
            ]).concat(rows("codex", [
                ["off", off, ["When a session ends, Ringside sends Codex a one-word message to start the next one."]],
                ["waiting", { state: "waiting", next: { day: 12, h: 3, m: 33 } }, ["The next session starts %1.", { day: 12, h: 3, m: 33 }]],
                // Six days or more away, the weekday comes with the date, as
                // it could be today's.
                ["waitingNextWeek", { state: "waiting", next: { day: 13, h: 3, m: 33 } }, ["The next session starts %1.", { day: 13, h: 3, m: 33 }]],
                ["waitingToday", { state: "waiting", next: T(23, 40) }, ["The next session starts at %1.", T(23, 40)]],
                ["confirming", { state: "confirming", at: T(23, 30), next: T(23, 35) },
                 ["Started a session at %1. Confirming at %2.", T(23, 30), T(23, 35)]],
                ["started", { state: "started", at: T(23, 30), next: W(4, 30) },
                 ["Started a session at %1. The next one starts %2.", T(23, 30), W(4, 30)]],
                ["startedYesterday", { state: "started", at: { day: 5, h: 23, m: 30 }, next: W(4, 30) },
                 ["Started a session %1. The next one starts %2.", { day: 5, h: 23, m: 30 }, W(4, 30)]],
                ["weekly", { state: "weekly", next: F(2, 33) }, ["Weekly limit reached. The next session starts %1, when the limit resets.", F(2, 33)]],
                ["notInstalled", { state: "failed", reason: "not-installed" }, ["Can't start a session: Codex isn't installed."]],
                ["program", { state: "failed", reason: "program" },
                 ["Can't start a session: the codex program set in Settings can't be run."]],
                ["signedOut", { state: "failed", reason: "signed-out" },
                 ["Can't start a session: Codex is signed out. Run codex in a terminal to sign in."]],
                ["notResponding", { state: "failed", reason: "not-responding", next: T(22, 5) },
                 ["Can't start a session: Codex isn't responding. Trying again at %1.", T(22, 5)]],
                ["notRespondingTomorrow", { state: "failed", reason: "not-responding", next: W(0, 0) },
                 ["Can't start a session: Codex isn't responding. Trying again %1.", W(0, 0)]],
                ["unchecked", { state: "failed", reason: "unchecked", next: T(22, 5) },
                 ["Couldn't check the limits. Trying again at %1.", T(22, 5)]],
                ["uncheckedTomorrow", { state: "failed", reason: "unchecked", next: W(1, 0) },
                 ["Couldn't check the limits. Trying again %1.", W(1, 0)]],
                ["notSentTomorrow", { state: "failed", reason: "not-sent", next: W(0, 15) },
                 ["Couldn't start a session. Trying again %1.", W(0, 15)]],
                ["retrying", { state: "retrying", at: T(23, 30), next: W(0, 5) },
                 ["Couldn't confirm the session started at %1. Trying once more %2.", T(23, 30), W(0, 5)]],
                ["paused", { state: "paused", next: W(4, 35) }, ["Couldn't confirm two sessions in a row. Paused until %1.", W(4, 35)]],
                ["startFailed", { state: "failed", reason: "helper", at: T(23, 30), next: T(23, 35), error: "The usage helper exited with code 1: boom" },
                 ["Couldn't start a session. Trying again at %1. The usage helper exited with code 1: boom", T(23, 35)]],
                ["pausedToday", { state: "paused", next: T(23, 55) }, ["Couldn't confirm two sessions in a row. Paused until %1.", T(23, 55)]],
                ["switchFailed", { state: "failed", reason: "switch", error: "The usage helper exited with code 1: boom" },
                 ["Couldn't change the switch: The usage helper exited with code 1: boom"]]
            ]));
        }

        function test_starterStatus(data) {
            // New York's wall clock in October, four hours behind UTC.
            const epoch = t => Date.UTC(2026, 9, t.day, t.h + 4, t.m) / 1000;
            const now = epoch({ day: 6, h: 22, m: 0 });
            const starter = { enabled: data.starter.state !== "off", state: data.starter.state, reason: data.starter.reason ?? null,
                              error: data.starter.error ?? null, window: data.starter.window,
                              clockZone: { offset: -4 * 3600, abbreviation: "EDT" },
                              at: data.starter.at ? epoch(data.starter.at) : null,
                              next: data.starter.next ? epoch(data.starter.next) - (data.starter.early ?? 0) : null };
            // The expected time as the locale writes it: its time, after its
            // short day name on another day, and that after its short date
            // six days or more away.
            const spelled = t => {
                const date = new Date(2026, 9, t.day, t.h, t.m);
                const time = words.shortTime(date);
                const day = Qt.locale().dayName(date.getDay(), Locale.ShortFormat);
                return t.day === 6 ? time
                     : Math.abs(epoch(t) - now) < 6 * 86400 ? day + " " + time
                     : day + " " + date.toLocaleDateString(Qt.locale(), Locale.ShortFormat) + " " + time;
            };
            const [text, ...times] = data.expected;
            compare(words.starterStatus(data.item, starter, now * 1000), root.substitute(text, times.map(spelled)));
        }

        // Times and today are the starter's clock zone's, not system time's:
        // in a zone twelve hours from system time, the two disagree on which
        // day it is. Without a zone, they are system time's.
        function test_starterStatusOnTheStartersClock() {
            const base = Date.UTC(2026, 9, 6, 12, 0) / 1000;
            const systemOffset = -new Date(base * 1000).getTimezoneOffset() * 60;
            const zone = { offset: systemOffset + (systemOffset <= 0 ? 12 : -12) * 3600, abbreviation: "XYZ" };
            // An epoch whose wall clock in the zone reads October `day`, h:m.
            const at = (day, h, m) => Date.UTC(2026, 9, day, h, m) / 1000 - zone.offset;
            const time = (day, h, m) => words.shortTime(new Date(2026, 9, day, h, m));
            compare(words.starterStatus("claude", { state: "waiting", next: at(6, 23, 30), clockZone: zone }, at(6, 0, 30) * 1000),
                    "The next session starts at " + time(6, 23, 30) + ".");
            compare(words.starterStatus("claude", { state: "waiting", next: at(7, 0, 30), clockZone: zone }, at(6, 23, 30) * 1000),
                    "The next session starts " + Qt.locale().dayName(3, Locale.ShortFormat) + " " + time(7, 0, 30) + ".");
            const system = new Date(2026, 9, 6, 23, 30);
            compare(words.starterStatus("claude", { state: "waiting", next: system.getTime() / 1000 }, new Date(2026, 9, 6, 9, 0).getTime()),
                    "The next session starts at " + words.shortTime(system) + ".");
            // A week started on one side of a daylight saving change and
            // ending on the other: the start is shown in the zone at the start.
            const summer = { offset: zone.offset + 3600, abbreviation: "XYD" };
            const started = Date.UTC(2026, 9, 6, 9, 0) / 1000 - summer.offset;
            compare(words.starterStatus("codex", { state: "started", at: started, next: started + 7 * 86400 + 3601,
                                                   clockZone: zone, atClockZone: summer }, (started + 3600) * 1000),
                    "Started this week at " + time(6, 9, 0) + ".");
        }

        // Each status sentence has its own string for a time today and for
        // one on another day, with the weekday and time apart, so a language
        // can word the two its own way.
        function test_starterStatusTranslatesEachDay() {
            const now = new Date(2026, 9, 6, 22, 0);
            const today = new Date(2026, 9, 6, 23, 40);
            const wednesday = new Date(2026, 9, 7, 1, 46);
            root.translations = {
                "The next session starts at %1.": "Die nächste Sitzung beginnt um %1.",
                "The next session starts %1 %2.": "Die nächste Sitzung beginnt am %1 um %2."
            };
            try {
                compare(words.starterStatus("claude", { state: "waiting", next: today.getTime() / 1000 }, now.getTime()),
                        "Die nächste Sitzung beginnt um " + words.shortTime(today) + ".");
                compare(words.starterStatus("claude", { state: "waiting", next: wednesday.getTime() / 1000 }, now.getTime()),
                        "Die nächste Sitzung beginnt am " + Qt.locale().dayName(3, Locale.ShortFormat) + " um "
                        + words.shortTime(wednesday) + ".");
            } finally {
                root.translations = {};
            }
        }

        function test_codexWeeklyStarterStatus() {
            compare(words.starterStatus("codex", { state: "off", window: "week" }, 0),
                    "When a week ends, Ringside sends Codex a one-word message to start the next one.");
            compare(words.starterStatus("codex", { state: "failed", reason: "not-installed", window: "week" }, 0),
                    "Can't start a week: Codex isn't installed.");
            compare(words.starterStatus("codex", { state: "paused", next: 3600, window: "week" }, 0),
                    "Couldn't confirm two weeks in a row. Paused until " + words.shortTime(new Date(3600000)) + ".");
        }

        // OpenCode Go starts only sessions, and names OpenCode, its program
        // and its sign-in in its own words.
        function test_opencodeStarterStatus() {
            compare(words.starterStatus("opencode", { state: "off" }, 0),
                    "When a session ends, Ringside sends OpenCode Go a one-word message to start the next one.");
            compare(words.starterStatus("opencode", { state: "weekly", next: 3600, window: "session" }, 3600000),
                    "Weekly or monthly limit reached. The next session starts at " + words.shortTime(new Date(3600000)) + ", when it resets.");
            compare(words.starterStatus("opencode", { state: "failed", reason: "signed-out", window: "session" }, 0),
                    "Can't start a session: OpenCode is signed out. Run opencode auth login opencode to sign in.");
            compare(words.starterStatus("opencode", { state: "failed", reason: "no-model", window: "session" }, 0),
                    "Can't start a session: OpenCode lists none of the Go models Ringside sends its message with.");
            compare(words.starterStatus("opencode", { state: "paused", next: 3600, window: "session" }, 0),
                    "Couldn't confirm two sessions in a row. Paused until " + words.shortTime(new Date(3600000)) + ".");
        }

        function test_antigravityStarterStatus() {
            compare(words.starterStatus("antigravity", { state: "off", windows: ["session", "week"] }, 0),
                    "When either ends, Ringside sends Antigravity a one-word message to start the next one.");
            compare(words.starterStatus("antigravity", { state: "failed", reason: "not-installed", window: "session" }, 0),
                    "Can't start a session: Antigravity CLI (agy) isn't installed.");
            compare(words.starterStatus("antigravity", { state: "failed", reason: "program", window: "week" }, 0),
                    "Can't start a week: the agy program set in Settings can't be run.");
            compare(words.starterStatus("antigravity", { state: "failed", reason: "signed-out", window: "session" }, 0),
                    "Can't start a session: Antigravity is signed out. Run agy in a terminal to sign in.");
            compare(words.starterStatus("antigravity", { state: "failed", reason: "no-model", window: "session" }, 0),
                    "Can't start a session: Antigravity lists no model Ringside can send its message with.");
        }

        function test_starterStatusOfAnUnknownState() {
            compare(words.starterStatus("claude", { enabled: true, state: "failed", reason: "elsewhere" }, 0), "");
            compare(words.starterStatus("codex", { enabled: true, state: "failed", reason: "not-subscription" }, 0), "");
            compare(words.starterStatus("claude", { enabled: true, state: "later" }, 0), "");
            compare(words.starterStatus("claude", null, 0),
                    "When a session ends, Ringside sends Claude a one-word message to start the next one.");
        }

        // The words of a failed check, from the reason the helper gives.
        function test_failureWords_data() {
            return [
                { tag: "offline", entry: { reason: "offline", host: "api.anthropic.com" }, text: "Can't reach api.anthropic.com." },
                { tag: "timeout", entry: { reason: "timeout", host: "api.anthropic.com" },
                  text: "api.anthropic.com didn't answer in time." },
                { tag: "codex timeout", item: "codex", entry: { reason: "timeout", host: "" }, text: "Codex didn't answer in time." },
                { tag: "server", entry: { reason: "server", host: "api.anthropic.com" }, text: "api.anthropic.com answered with an error." },
                { tag: "rate limit", entry: { reason: "rate-limited", retryAt: Date.now() / 1000 + 3000 },
                  text: "Anthropic asked Ringside to wait before checking again." },
                { tag: "codex rate limit", item: "codex", entry: { reason: "rate-limited", retryAt: Date.now() / 1000 + 3000 },
                  text: "OpenAI asked Ringside to wait before checking again." },
                { tag: "no python3", entry: { reason: "missing", lastError: "python3 was not found on the Plasma session's PATH." },
                  text: "python3 was not found on the Plasma session's PATH." },
                { tag: "lock busy", entry: { reason: "busy", lastError: "another usage check is still running" },
                  text: "Another usage check is still running." },
                { tag: "files", entry: { reason: "files" }, text: "The usage helper couldn't read or write its files." },
                { tag: "helper", entry: { reason: "helper" }, text: "The usage helper stopped with an error." },
                { tag: "not installed", item: "codex", entry: { reason: "not-installed", lastError: "codex CLI not found" },
                  text: "Plasma can't find Codex. Install it, set where it is under AI Providers, or turn OpenAI off in Panel Items." },
                { tag: "chosen program", item: "codex",
                  entry: { reason: "program", lastError: "the codex program set in Settings can't be run" },
                  text: "The codex program set in Settings can't be run." },
                { tag: "other", entry: { reason: "other", lastError: "app-server closed without answering" },
                  text: "App-server closed without answering." },
                { tag: "no reason", entry: { lastError: "Claude Code's credentials can't be read" },
                  text: "Claude Code's credentials can't be read." },
                { tag: "a sentence", entry: { reason: "other", lastError: "Stopped!" }, text: "Stopped!" },
                { tag: "offline, no host", entry: { reason: "offline", host: "", lastError: "can't reach it" }, text: "Can't reach it." }
            ];
        }

        function test_failureWords(data) {
            compare(words.failureReason(data.item ?? "claude", Object.assign({ lastError: "x" }, data.entry)), data.text);
        }

        // Temperature sensors go by plain words, not their hwmon labels;
        // labels Words doesn't know are shown as they are.
        function test_sensorNamesInWords_data() {
            return [{ tag: "Tctl", raw: "Tctl", shown: "" },
                    { tag: "Tdie", raw: "Tdie", shown: "" },
                    { tag: "Package id 0", raw: "Package id 0", shown: "" },
                    { tag: "Package id 1", raw: "Package id 1", shown: "" },
                    { tag: "edge", raw: "edge", shown: "" },
                    { tag: "Tccd1", raw: "Tccd1", shown: "chiplet " + Format.whole(1) },
                    { tag: "Tccd12", raw: "Tccd12", shown: "chiplet " + Format.whole(12) },
                    { tag: "junction", raw: "junction", shown: "hotspot" },
                    { tag: "mem", raw: "mem", shown: "memory" },
                    { tag: "Composite", raw: "Composite", shown: "Composite" },
                    { tag: "Core 0", raw: "Core 0", shown: "Core 0" },
                    { tag: "Tccd", raw: "Tccd", shown: "Tccd" },
                    { tag: "edges", raw: "edges", shown: "edges" },
                    { tag: "hottest core", raw: "hottest core", shown: "hottest core" },
                    { tag: "none", raw: "", shown: "" }];
        }

        function test_sensorNamesInWords(data) {
            compare(words.sensorName(data.raw), data.shown);
        }

        // Times read to the minute in every locale, as they are rounded to
        // it or coarser: Qt 6.6's C locale gives its short time with seconds,
        // which the floor's tests run in. Where the locale's short time has
        // no seconds, it is the one shown.
        function test_timesHaveNoSeconds() {
            const digits = new RegExp("[0-9" + [0, 1, 2, 3, 4, 5, 6, 7, 8, 9].map(d => Format.whole(d)).join("") + "]+", "g");
            const numbers = text => (text.match(digits) ?? []).length;
            const at = new Date(2026, 8, 27, 9, 15, 42);
            const epoch = at.getTime() / 1000;
            compare(numbers(words.resetDate({ resetsAt: epoch })), 2, words.resetDate({ resetsAt: epoch }));
            compare(numbers(words.weekdayTime(epoch, null, at.getTime())), 2, words.weekdayTime(epoch, null, at.getTime()));
            compare(numbers(words.timeOfDay(epoch, at.getTime())), 2, words.timeOfDay(epoch, at.getTime()));
            const nextDay = new Date(2026, 8, 28, 12, 0).getTime();
            verify(!words.timeOfDay(epoch, nextDay).includes(Format.whole(42)), words.timeOfDay(epoch, nextDay));
            const locale = Qt.locale();
            if (!/s/.test(locale.timeFormat(Locale.ShortFormat))) {
                compare(words.shortTime(at), at.toLocaleTimeString(locale, Locale.ShortFormat));
            }
        }
    }

    TestCase {
        name: "WeekGraph"
        when: windowShown

        readonly property real start: 1000000
        readonly property real day: 86400
        readonly property real week: 7 * day

        Component {
            id: mirroredGraph
            Item {
                width: 700
                height: 100
                LayoutMirroring.enabled: true
                LayoutMirroring.childrenInherit: true
                WeekGraph {
                    anchors.fill: parent
                }
            }
        }

        // A week from `start` read at `at` (epoch seconds) with `percent`
        // and `history`, seen at `now`, drawing the run-out of the series
        // `projected` names.
        function make(history, options) {
            const o = options ?? {};
            return createTemporaryObject(graphComponent, root, {
                window: { resetsAt: start + week, windowSeconds: week, percent: o.percent ?? NaN, history: history },
                projected: o.projected ?? "",
                pollAt: o.at ?? NaN,
                nowMs: (o.now ?? o.at ?? start + day) * 1000,
                failed: o.failed ?? false
            });
        }

        function rule(g) {
            return root.find(g, i => i.limitY !== undefined);
        }

        // Where a percentage lands: 100 % on the rule, 0 % half a stroke
        // above the plot's bottom.
        function yOf(g, percent) {
            const top = rule(g).limitY;
            return top + (1 - percent / 100) * (g.plotHeight - 0.75 - top);
        }

        // The graph's own Rectangles, outside the rule.
        function rectangles(g) {
            return g.children.filter(i => i.radius !== undefined && i.visible);
        }

        function test_pointsSpanTheWindow() {
            const g = make([[start - 10, 5], [start, 0], [start + week / 2, 50], [start + week, 100], [start + week + 10, 7]]);
            compare(g.mainPoints.map(p => p.x), [0, 350, 700]);
            fuzzyCompare(g.mainPoints[0].y, g.plotHeight - 0.75, 1e-9);
            fuzzyCompare(g.mainPoints[1].y, yOf(g, 50), 1e-9);
            fuzzyCompare(g.mainPoints[2].y, rule(g).limitY, 1e-9);
            verify(rule(g).limitY >= 1.5, "room over 100 % for a line's stroke");
        }

        function test_secondSeriesSharesTheAxis() {
            const g = make([]);
            g.secondWindow = { resetsAt: start + 3 * day, windowSeconds: week, history: [[start + day, 20]] };
            compare(g.secondPoints.length, 1);
            compare(g.secondPoints[0].x, 100);
            fuzzyCompare(g.secondPoints[0].y, yOf(g, 20), 1e-9);
        }

        function test_noResetTimeDrawsNothing() {
            const g = make([[start, 10]]);
            g.window = { resetsAt: null, windowSeconds: week, history: [[start, 10]] };
            verify(!g.placed);
            compare(g.mainPoints.length, 0);
            verify(!rule(g).visible);
            // The dot of the reading that was there fades out.
            tryVerify(() => rectangles(g).length === 0, 1000, "no floor, tick, marker or dot");
        }

        // The frame, in the rule's colour: a floor across the whole width, a
        // short tick rising from it at each midnight on the clock the
        // popup's times are told in, and an edge at the reset from the rule
        // down to the floor, the lines meeting without overlapping.
        function test_frame_data() {
            return [{ tag: "systemTime", zoned: false }, { tag: "desktopClock", zoned: true }];
        }

        function test_frame(data) {
            const g = make([[start, 0], [start + day, 9]], { percent: 9, at: start + day });
            let offset = -new Date((start + week) * 1000).getTimezoneOffset() * 60;
            if (data.zoned) {
                // A zone a quarter hour off the hour, unlike system time's.
                offset = offset === 20700 ? 31500 : 20700;
                g.window = Object.assign({}, g.window, { clockZone: { offset: offset, abbreviation: "NPT" } });
            }
            const r = rule(g);
            const lines = rectangles(g).filter(i => String(i.color) === String(r.lineColor));
            const floor = lines.find(i => i.height === 1);
            verify(floor);
            compare([floor.x, floor.y, floor.width], [0, g.plotHeight - 1, g.width]);
            compare(floor.y, g.floorY);
            const edge = lines.find(i => i.width === 1 && i.x === g.width - 1);
            verify(edge);
            compare(edge.y, r.ruleY + 1);
            compare(edge.y + edge.height, floor.y);
            const ticks = lines.filter(i => i.width === 1 && i !== edge).sort((a, b) => a.x - b.x);
            const midnights = [];
            for (let t = (Math.floor((start + offset) / day) + 1) * day - offset; t < start + week; t += day) {
                midnights.push(Math.round((t - start) / week * g.width));
            }
            compare(midnights.length, 7);
            compare(ticks.map(t => t.x), midnights);
            ticks.forEach(t => {
                compare(t.y + t.height, floor.y);
                compare(t.height, Math.round(Kirigami.Units.smallSpacing / 2));
            });
        }

        // The run-out as drawn: the graph's own, not the last week's.
        function runOutOf(g) {
            return g.children.find(i => i.level !== undefined && i.at !== undefined);
        }

        function dashes(runOut) {
            return runOut.children.filter(i => i.radius !== undefined).sort((a, b) => a.y - b.y);
        }

        // A limit on course to run out before the reset gets a dashed line
        // from the rule to the floor at the moment it runs out, and no other
        // limit does. The line takes its limit's level, as the limit's bar and
        // ring do: the text colour below 75 %, amber from 75 and red from 90.
        // The pace line gives the time, so the graph keeps no room for one.
        function test_runOutOnlyWhenOut_data() {
            return [
                { tag: "out", percent: 60, at: start + 3 * day, runOut: start + 5 * day, level: 0 },
                { tag: "outAmber", percent: 80, at: start + 3 * day, runOut: start + 3 * day * 100 / 80, level: 1 },
                { tag: "outRed", percent: 95, at: start + 3 * day, runOut: start + 3 * day * 100 / 95, level: 2 },
                { tag: "nearTheReset", percent: 97, at: start + 6.75 * day, runOut: start + 6.75 * day * 100 / 97, level: 2 },
                { tag: "lasts", percent: 30, at: start + 3 * day },
                { tag: "reached", percent: 100, at: start + 3 * day },
                { tag: "tooEarlyToTell", percent: 5, at: start + 3 * 3600 },
                { tag: "resetPassed", percent: 60, at: start + 3 * day, now: start + week + 60 }
            ];
        }

        function test_runOutOnlyWhenOut(data) {
            const g = make([[start, 0], [data.at, data.percent]], Object.assign({ projected: "main" }, data));
            const r = runOutOf(g);
            verify(r);
            if (data.runOut === undefined) {
                verify(!Number.isFinite(g.runOutAt));
                compare(g.runOutOpacity, 0);
                verify(!r.visible);
                compare(g.implicitHeight, g.plotHeight);
                return;
            }
            verify(r.visible);
            compare(g.runOutOpacity, 1);
            const x = Math.round((data.runOut - start) / week * g.width);
            compare(g.runOutX, x);
            const d = dashes(r);
            verify(d.length > 5, d.length + " dashes");
            d.forEach(i => fuzzyCompare(i.x + i.width / 2, x + 0.5, 1e-9));
            compare(d[0].y, rule(g).ruleY);
            const bottom = d[d.length - 1].y + d[d.length - 1].height;
            verify(bottom <= g.floorY && bottom > g.floorY - 3, "down to the floor: " + bottom);
            verify(d.every((i, n) => n === 0 || i.y > d[n - 1].y + d[n - 1].height), "dashed");
            const colour = [Kirigami.Theme.textColor, Kirigami.Theme.neutralTextColor, Kirigami.Theme.negativeTextColor][data.level];
            compare(g.shownRunOutLevel, data.level);
            d.forEach(i => compare(String(i.color), String(Qt.alpha(colour, 0.6 * colour.a))));
            compare(g.implicitHeight, g.plotHeight, "no room under the graph for a time");
        }

        // With both limits on course to run out, only the named one's run-out
        // is drawn, in its own level; naming neither draws none.
        function test_onlyTheNamedRunOut_data() {
            return [{ tag: "main", runOut: start + 3 * day * 100 / 60, level: 0 },
                    { tag: "second", runOut: start + 3 * day * 100 / 80, level: 1 },
                    { tag: "none" }];
        }

        function test_onlyTheNamedRunOut(data) {
            const at = start + 3 * day;
            const g = make([[start, 0], [at, 60]], { percent: 60, at: at, projected: data.runOut ? data.tag : "" });
            g.secondWindow = { resetsAt: start + week, windowSeconds: week, percent: 80, history: [[start, 0], [at, 80]] };
            // A run-out the model's window brings fades in.
            tryCompare(g, "runOutOpacity", data.runOut === undefined ? 0 : 1, 1000);
            if (data.runOut === undefined) {
                verify(!Number.isFinite(g.runOutAt));
                verify(!runOutOf(g).visible);
                return;
            }
            verify(runOutOf(g).visible);
            compare(g.runOutX, Math.round((data.runOut - start) / week * g.width));
            compare(g.shownRunOutLevel, data.level);
        }

        function test_singleReadingIsADot() {
            const g = make([[start + day, 20]], { percent: 20, at: start + day });
            compare(g.mainPoints.length, 1);
            const dot = rectangles(g).find(i => i.radius > 0);
            verify(dot);
            const p = g.mainPoints[0];
            fuzzyCompare(dot.x + dot.width / 2, p.x, 1e-9);
            fuzzyCompare(dot.y + dot.height / 2, p.y, 1e-9);
            // A week that lasts, so no run-out either.
            const line = make([[start, 0], [start + day, 10]], { percent: 10, at: start + day, projected: "second" });
            verify(!rectangles(line).some(i => i.radius > 0), "a line has no dot");

            // The same for the model's limit, in its dashed line's colour.
            line.secondWindow = { resetsAt: start + week, windowSeconds: week, percent: 10, history: [[start + day, 10]] };
            verify(!Number.isFinite(line.runOutAt));
            compare(line.secondPoints.length, 1);
            tryVerify(() => rectangles(line).some(i => i.radius > 0 && i.opacity === 1), 1000, "the model's single reading is a dot");
            const second = rectangles(line).find(i => i.radius > 0);
            const q = line.secondPoints[0];
            fuzzyCompare(second.x + second.width / 2, q.x, 1e-9);
            fuzzyCompare(second.y + second.height / 2, q.y, 1e-9);
            fuzzyCompare(second.color.a, 0.55 * line.color.a, 0.01);
        }

        // Within two hours the line's end shows now; past that a marker does.
        // Once the reset has passed with an old reading, the marker stays
        // inside the graph at its end.
        function test_staleMarker_data() {
            return [{ tag: "fresh", now: start + 3 * day, age: 1.5 * 3600, stale: false },
                    { tag: "stale", now: start + 3 * day, age: 2.5 * 3600, stale: true, x: g => Math.round(3 * day / week * g.width) },
                    { tag: "pastReset", now: start + week + 3 * 3600, age: 6 * 3600, stale: true, x: g => g.width - 1 }];
        }

        function test_staleMarker(data) {
            const now = data.now;
            const g = make([[start, 0], [now - data.age, 20]], { percent: 20, at: now - data.age, now: now });
            compare(g.stale, data.stale);
            const marker = rectangles(g).find(i => i.width === 1 && String(i.color) === String(Qt.alpha(g.color, 0.45 * g.color.a)));
            compare(marker !== undefined, data.stale);
            if (data.stale) {
                compare(marker.x, data.x(g));
                compare(marker.y, rule(g).ruleY + 1);
                compare(marker.y + marker.height, g.floorY);
            }
            verify(!make([], { percent: 0, at: now - data.age, now: now }).stale, "no line, nothing to mark");
        }

        // While checks fail, now is marked once the gap to it is 4 px wide,
        // about an hour of a week at 700 px, rather than after two hours.
        function test_failedMarker_data() {
            return [{ tag: "half an hour", age: 1800, stale: false }, { tag: "an hour and a half", age: 5400, stale: true }];
        }

        function test_failedMarker(data) {
            const now = start + 3 * day;
            const g = make([[start, 0], [now - data.age, 20]], { percent: 20, at: now - data.age, now: now, failed: true });
            compare(g.stale, data.stale);
        }

        // A run-out projected from a reading that couldn't be renewed is
        // in the graph's own colour at every level.
        function test_greyRunOut() {
            const g = make([[start, 0], [start + day, 20]], { percent: 20, at: start + day });
            compare(g.levelColor(2), Kirigami.Theme.negativeTextColor);
            g.grey = true;
            compare([g.levelColor(1), g.levelColor(2)], [g.color, g.color]);
        }

        // Time runs left to right in every language.
        function test_noMirroring() {
            const host = createTemporaryObject(mirroredGraph, root);
            const g = host.children[0];
            g.window = { resetsAt: start + week, windowSeconds: week, percent: 50,
                         history: [[start, 0], [start + week / 2, 50]] };
            verify(!g.LayoutMirroring.enabled);
            compare(g.mainPoints[0].x, 0);
        }
    }

    // A graph's span, "1 day", has its 1 in the locale's digits.
    TestCase {
        name: "SpanDigits"
        when: windowShown

        Component {
            id: spanComponent
            SpanButton {
                monitor: QtObject {
                    property string graphSpan: "day"
                }
            }
        }

        function test_theOneIsInTheLocalesDigits() {
            const span = createTemporaryObject(spanComponent, root);
            const one = Number(1).toLocaleString(Qt.locale(), "f", 0);
            compare(span.text, one + " day");
            compare(span.labels.minute, one + " min");
            compare(span.labels.hour, one + " h");
            compare(span.Accessible.name, "Graph span: " + one + " day");
            compare([span.names.minute, span.names.hour], [one + " minute", one + " hour"]);
        }
    }
}
