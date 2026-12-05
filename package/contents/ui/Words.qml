// SPDX-FileCopyrightText: 2026 Emily Hamedian <me@emily.dev>
// SPDX-License-Identifier: GPL-3.0-or-later

import QtQuick
import "code/format.js" as Format
import "code/limits.js" as Limits
import "code/providers.js" as Providers
import "code/hardware.js" as Hardware
import "code/history.js" as History

// Each item's readings in words, for screen readers and tooltips, the short
// readings beside a ring, the times the usage views show,
// and the peak a rate graph's caption line names.
// describe() and readout() speak for the panel, so they give the readings
// it shows (Monitor.panel), not the live ones.
QtObject {
    id: words

    // Monitor.qml, or anything shaped like it.
    required property var monitor
    readonly property PoolWords poolWords: PoolWords {}

    function describe(item, nowMs) {
        switch (item) {
        case "cpu":
            return i18nc("@info:tooltip processor usage and temperature", "Usage %1, temperature %2",
                         percentText(monitor.panel.cpuUsage), temperatureText(monitor.panel.cpuTemperature));
        case "memory": {
            const used = Format.bytes(monitor.panel.memoryUsed);
            return Number.isFinite(monitor.panel.memoryUsed)
                ? i18nc("@info:tooltip memory in use; %1 %2 is e.g. 13.4 GiB, %3 a percentage", "%1 %2 in use, %3",
                        used.value, used.unit, percentText(monitor.panel.memoryPercent))
                : i18nc("@info:tooltip memory in use", "In use: unavailable");
        }
        case "gpu": {
            const view = Hardware.gpuView(monitor.gpuOuter, monitor.gpuInner);
            return view.dual ? i18nc("@info:tooltip two GPUs, one per line: name, then readings", "%1: %2\n%3: %4",
                                     monitor.gpuOuter.name, gpuText(monitor.gpuOuter),
                                     monitor.gpuInner.name, gpuText(monitor.gpuInner))
                             : gpuText(view.primary);
        }
        case "network":
            return i18nc("@info:tooltip network download and upload rates", "Down %1, up %2",
                         rateText(Format.rate(monitor.panel.networkDown, monitor.networkBits)),
                         rateText(Format.rate(monitor.panel.networkUp, monitor.networkBits)));
        case "disk":
            return i18nc("@info:tooltip disk read and write rates", "Read %1, write %2",
                         rateText(Format.rate(monitor.panel.diskRead, false)), rateText(Format.rate(monitor.panel.diskWrite, false)));
        case "claude":
        case "codex":
        case "kimi":
        case "opencode":
        case "antigravity":
            return usageText(item, nowMs);
        }
        return "";
    }

    // An item's name as the panel's tooltip and screen readers give it.
    function title(item) {
        switch (item) {
        case "cpu":
            return i18nc("@info:tooltip", "Processor");
        case "gpu":
            return i18nc("@info:tooltip", "Graphics");
        case "memory":
            return i18nc("@info:tooltip", "Memory");
        case "network":
            return i18nc("@info:tooltip", "Network");
        case "disk":
            return i18nc("@info:tooltip", "Disk activity");
        default:
            return providerName(item);
        }
    }

    // What to run to sign a provider in. Kimi's limits can be read with
    // Kimi Code's own sign-in or with the key OpenCode keeps for it.
    function signInHint(item) {
        return item === "kimi"
            ? i18nc("@info", "Sign in to Kimi Code, or connect Kimi For Coding in OpenCode.")
            : i18nc("@info %1 is a command, such as claude", "Run %1 in a terminal to sign in.", Providers.FACTS[item].command);
    }

    // A provider's name as its popup and tooltip give it: the OpenAI item is
    // ChatGPT while its ring shows the OpenAI logo, and Codex with the Codex
    // mark.
    function providerName(item) {
        return item === "claude" ? i18nc("@title", "Claude")
             : item === "kimi" ? i18nc("@title", "Kimi")
             : item === "opencode" ? i18nc("@title", "OpenCode Go")
             : item === "antigravity" ? i18nc("@title", "Antigravity")
             : monitor.codexMark === "openai" ? i18nc("@title the OpenAI weekly limits, with the OpenAI logo chosen for their ring", "ChatGPT")
             : i18nc("@title", "Codex");
    }

    // The two short readings by a ring: the ring's own percentage, or "off"
    // for the only GPU while it sleeps, then its temperature, the memory in
    // use or the time to the weekly reset; empty where there is none, as for
    // Intel GPUs, which publish no temperature. `level` and `heat` choose
    // their colours (see Readout). The integrated GPU's temperature stays in
    // the words and the popup. A countdown keeps to its largest unit, "6d",
    // "23h", "12m"; the popup and the words give more. It stays dim whatever
    // the reading: the ring and the percentage carry the level. Before a
    // first reading and after a failed check both are dim,
    // and with `cancelled`, while the ring is struck, dashes.
    function readout(item, nowMs, cancelled) {
        const reading = value => Number.isFinite(value) ? percent(value) : "–";
        const temperature = celsius => Format.temperatureValid(celsius)
            ? Format.temperature(celsius, monitor.fahrenheit) + "°" : "–";
        // Every key, whatever the item.
        const lines = (first, level, off, second, heat) => ({ first: first, level: level, off: off, second: second, heat: heat });
        switch (item) {
        case "cpu":
            return lines(reading(monitor.panel.cpuUsage), Format.level(monitor.panel.cpuUsage), false,
                         temperature(monitor.panel.cpuTemperature), monitor.heat(monitor.panel.cpuTemperature));
        case "gpu": {
            const gpu = Hardware.gpuView(monitor.gpuOuter, monitor.gpuInner).primary;
            if (gpu.phase === "asleep") {
                return lines(i18nc("@info:status the GPU is powered down", "off"), 0, true, "", 0);
            }
            return lines(reading(gpu.panelUsage), Format.level(gpu.panelUsage), false,
                         gpu.reportsTemperature ? temperature(gpu.panelTemperature) : "",
                         gpu.reportsTemperature ? monitor.heat(gpu.panelTemperature) : 0);
        }
        case "memory": {
            const used = Format.panelBytes(monitor.panel.memoryUsed);
            return lines(reading(monitor.panel.memoryPercent), Format.level(monitor.panel.memoryPercent), false,
                         bytesText(used), 0);
        }
        }
        const entry = monitor.usage.entry(item);
        const weekly = entry && entry.weekly ? entry.weekly : null;
        // Two dashes where the figures go, in the percentage's own pattern
        // so a language's sign keeps its place, and one before the days'
        // letter.
        if (cancelled) {
            return lines(i18nc("@info a percentage", "%1%", "––"), 0, true, "–" + timeUnits()[0], 0);
        }
        const used = weekly ? weekly.percent : NaN;
        const reset = Limits.pooled(entry) ? Limits.nextReset(weekly, nowMs) : weekly?.resetsAt;
        const left = spelled(countdownParts(reset, nowMs, true)) || "–";
        const failed = !entry || entry.lastError !== undefined || Limits.allStale(entry);
        return lines(reading(used), failed || monitor.usage.creditUsed(item, nowMs) ? 0 : Format.level(used), failed, left, 0);
    }

    // The memory in use as the panel can show it, in the units it shows: up
    // to the installed total, "31.9 GiB", and from 1 GiB (or 1 GB), below
    // which no desktop running Plasma gets, so a total just past a unit,
    // "1.0 TiB", keeps room for three figures of the unit below. Every unit
    // until the total is known.
    function memoryRoom() {
        const units = Format.panelByteUnits();
        const total = Format.panelBytes(monitor.memoryTotal);
        const widest = unit => bytesText({ value: Format.decimal(100, 1), unit: unit });
        if (total.unit === "") {
            return units.map(widest);
        }
        const giga = 3;
        return [bytesText(total)].concat(units.slice(giga, units.indexOf(total.unit)).map(widest));
    }

    // An amount of data and its unit as one text, "13.4 GiB", from Format's
    // { value, unit }; the value alone, a dash say, without a unit.
    function bytesText(reading) {
        return reading.unit ? i18nc("@info an amount of data and its unit, e.g. 13.4 GiB", "%1 %2", reading.value, reading.unit)
                            : reading.value;
    }

    // The parts of a line that are there, in order and set apart as the
    // language sets them apart: "AMD Ryzen 7 7840HS · 8C / 16T". Empty with
    // none.
    function joined(parts) {
        const shown = parts.filter(part => part !== "");
        return shown.length > 0
            ? shown.reduce((line, part) => i18nc("@info two parts of one line, e.g. 32 GiB · DDR5-5600", "%1 · %2", line, part))
            : "";
    }

    // The texts readout() can give for `item` at their widest, line by line,
    // with every digit counting as the widest: the room the panel keeps for
    // them whatever they read.
    function widest(item) {
        const widestPercent = percent(100);
        // Memory to one decimal and its unit (see memoryRoom()); a countdown
        // in two figures and its unit, "23h".
        const second = item === "cpu" || item === "gpu" ? [Format.whole(100) + "°"]
                     : item === "memory" ? memoryRoom()
                     : timeUnits().map(unit => Format.whole(10) + unit);
        return {
            first: item === "gpu" ? [widestPercent, i18nc("@info:status the GPU is powered down", "off")] : [widestPercent],
            second: second
        };
    }

    function geminiWeeklyUnavailable() {
        return i18nc("@info:status Antigravity did not return the Gemini weekly quota", "Gemini weekly limit unavailable");
    }

    // A usage item: its weekly use, the limit on its inner ring,
    // when the week resets, and a failed last check (see failedText()); or,
    // while its first check runs, that it is checking.
    function usageText(item, nowMs) {
        const usage = monitor.usage;
        const entry = usage.entry(item);
        if (usage.loading(item)) {
            return i18nc("@info:tooltip the first check of the Claude or Codex limits since Ringside started is running",
                         "Checking your usage…");
        }
        if (entry === null) {
            return usage.helperError || i18nc("@info:tooltip the usage has not been read yet", "Not checked yet");
        }
        if (entry.status === "signed_out") {
            return i18nc("@info:tooltip", "Signed out");
        }
        const missingGemini = item === "antigravity" && entry.status === "ok" && !entry.weekly;
        const limit = usage.inner(item);
        const extraText = limit ? i18nc("@info:tooltip model and used percentage", "%1 %2", limit.label, percentText(limit.percent)) : "";
        if (Limits.pooled(entry)) {
            const main = entry.weekly;
            const left = duration(Limits.nextReset(main, nowMs), nowMs);
            const failure = poolWords.failure(entry);
            return [
                poolWords.sourceName,
                main?.accountAverage === true ? i18nc("@info:tooltip percentage of usage averaged across accounts", "Account average: %1 used",
                                                       percentText(main.percent))
                    : main ? i18nc("@info:tooltip", "%1 used", percentText(main.percent))
                    : missingGemini ? geminiWeeklyUnavailable() : failure || poolWords.sourceStatus(entry.proxyStatus),
                extraText,
                left ? (main.incomplete ? i18nc("@info:tooltip time left", "Next known reset in %1", left)
                                        : i18nc("@info:tooltip time left", "Next reset in %1", left)) : "",
                poolWords.quality(entry),
                main ? failure : "",
                poolWords.incomplete(entry) ? i18nc("@info:tooltip", "Some readings are incomplete.") : ""
            ].filter(Boolean).join("\n");
        }
        if (!entry.weekly && entry.lastError !== undefined) {
            return failedText(item, entry, "", nowMs);
        }
        if (missingGemini) {
            return [geminiWeeklyUnavailable(), extraText].filter(Boolean).join("\n");
        }
        const used = percentText(entry.weekly ? entry.weekly.percent : NaN);
        const left = duration(entry.weekly ? entry.weekly.resetsAt : null, nowMs);
        let text;
        if (limit) {
            text = left ? i18nc("@info:tooltip weekly share used, a model's own limit, time to the reset, e.g. 62% used, Fable 78%, resets in 2 days 21 hours",
                                "%1 used, %2 %3, resets in %4", used, limit.label, percentText(limit.percent), left)
                        : i18nc("@info:tooltip weekly share used and a model's own limit, e.g. 62% used, Fable 78%",
                                "%1 used, %2 %3", used, limit.label, percentText(limit.percent));
        } else {
            text = left ? i18nc("@info:tooltip weekly share used and time to the reset, e.g. 62% used, resets in 2 days 21 hours",
                                "%1 used, resets in %2", used, left)
                        : i18nc("@info:tooltip weekly share used, e.g. 62% used", "%1 used", used);
        }
        if (usage.creditUsed(item, nowMs)) {
            text += "\n" + i18nc("@info:tooltip a credit balance fell between the two most recent checks", "Credits used since the previous check.");
        }
        return entry.lastError === undefined ? text : failedText(item, entry, text, nowMs);
    }

    // A failed check in words, a sentence a line: when it failed and why;
    // the last reading and when it was taken, or that the week or month has
    // reset since; and when the next check runs.
    function failedText(item, entry, reading, nowMs) {
        const weekly = entry.weekly ?? null;
        const lines = [i18nc("@info:tooltip %1 is a time, %2 why, a sentence, e.g. Can't reach api.anthropic.com.",
                             "Last check failed at %1. %2", timeOfDay(entry.lastErrorAt, nowMs), failureReason(item, entry))];
        if (weekly && weekly.resetsAt <= nowMs / 1000) {
            lines.push(resetPassedText(weekly));
        } else if (weekly) {
            lines.push(i18nc("@info:tooltip %1 is a time, %2 the reading, e.g. 52% used, resets in 2 days 21 hours",
                             "Last reading at %1: %2.", timeOfDay(entry.fetchedAt, nowMs), reading));
        }
        lines.push(nextCheckText(item, nowMs));
        return lines.join("\n");
    }

    // "Checking now." or "Next check at 4:15 PM.", after a failed check,
    // with the weekday for a check on another day: "Next check at Fri
    // 12:35 AM."
    function nextCheckText(item, nowMs) {
        const usage = monitor.usage;
        const next = usage.nextCheck(item);
        return usage.checking ? i18nc("@info", "Checking now.")
            : i18nc("@info %1 is a time, or a weekday and time", "Next check at %1.",
                    new Date(next * 1000).toDateString() === new Date(nowMs).toDateString()
                        ? shortTime(new Date(next * 1000)) : weekdayTime(next, null));
    }

    // Why a check failed, as a sentence, from the reason the helper gives
    // (see usage.py and code/report.js): the network, a server, a provider
    // asking to wait, a Codex or Antigravity CLI that isn't installed or a
    // chosen program that can't be run, a sign-in Ringside doesn't renew
    // that has expired, an OpenCode account without Go, or the helper
    // itself, whose own message, naming the Python error, is left to the
    // settings page and screen readers.
    // Any other reason, another check holding the helper's lock say, gives
    // the helper's message as it is. A rate limit's end is left to the
    // next check's time, at least five minutes away.
    function failureReason(item, entry) {
        const host = entry.host ?? "";
        switch (entry.reason) {
        case "offline":
            if (host) {
                return i18nc("@info %1 is a server, such as api.anthropic.com", "Can't reach %1.", host);
            }
            break;
        case "timeout":
            // Codex and Antigravity are asked through their programs, which name no server.
            return i18nc("@info %1 is a server, such as api.anthropic.com, or a program, such as Codex", "%1 didn't answer in time.",
                         host || Providers.FACTS[item].product);
        case "server":
            if (host) {
                return i18nc("@info %1 is a server, such as api.anthropic.com", "%1 answered with an error.", host);
            }
            break;
        case "rate-limited":
            return i18nc("@info %1 is a company, such as Anthropic or OpenAI", "%1 asked Ringside to wait before checking again.",
                         Providers.FACTS[item].company);
        case "not-installed":
            if (item === "codex") {
                return i18nc("@info AI Providers and Panel Items are settings pages; OpenAI is the item's name there", "Plasma can't find Codex. Install it, set where it is under AI Providers, or turn OpenAI off in Panel Items.");
            }
            if (item === "antigravity") {
                return i18nc("@info AI Providers and Panel Items are settings pages; Antigravity is the item's name there", "Plasma can't find Antigravity CLI (agy). Install it, set where it is under AI Providers, or turn Antigravity off in Panel Items.");
            }
            break;
        case "program":
            return i18nc("@info %1 is a program name such as codex", "The %1 program set in Settings can't be run.", Providers.FACTS[item].command);
        case "expired":
            // Ringside never renews Kimi Code's or OpenCode's sign-in, which
            // would sign the program out.
            return i18nc("@info %1 is a program, such as Kimi Code", "%1's sign-in has expired. Open %1 to renew it.",
                         Providers.FACTS[item].product);
        case "not-subscribed":
            return i18nc("@info", "This OpenCode account doesn't have OpenCode Go.");
        case "missing":
            return i18nc("@info", "python3 was not found on the Plasma session's PATH.");
        case "files":
            return i18nc("@info", "The usage helper couldn't read or write its files.");
        case "helper":
            return i18nc("@info", "The usage helper stopped with an error.");
        }
        const message = String(entry.lastError);
        const sentence = message.charAt(0).toUpperCase() + message.slice(1);
        return /[.!?]$/.test(sentence) ? sentence : i18nc("@info a message that lacks its full stop", "%1.", sentence);
    }

    // Time to a reset in the panel's letters: "2d 21h", "5h 12m", "12m";
    // empty once it has passed.
    function countdown(resetsAt, nowMs) {
        return spelled(countdownParts(resetsAt, nowMs));
    }

    // countdown() as number and unit pairs, for setting the units apart:
    // [{ value: "5", unit: "d" }, { value: "18", unit: "h" }]. With
    // leadingOnly, only the largest unit. Empty once the reset has passed.
    function countdownParts(resetsAt, nowMs, leadingOnly) {
        const left = Format.timeLeft(resetsAt, nowMs);
        if (left === null) {
            return [];
        }
        const [days, hours, minutes] = timeParts(Format.whole(left.days), Format.whole(left.hours), Format.whole(left.minutes));
        const parts = left.days > 0 ? [days, hours] : left.hours > 0 ? [hours, minutes] : [minutes];
        return leadingOnly ? parts.slice(0, 1) : parts;
    }

    // The unit letters after a number of days, hours and minutes left. Each
    // is one message, so every countdown reads in the same notation.
    function timeUnits() {
        return [i18nc("@info unit after a number of days left, as in 5d 18h", "d"),
                i18nc("@info unit after a number of hours left, as in 5d 18h or 5h 12m", "h"),
                i18nc("@info unit after a number of minutes left, as in 5h 12m", "m")];
    }

    // Numbers of days, hours and minutes with their unit letters.
    function timeParts(days, hours, minutes) {
        const [d, h, m] = timeUnits();
        return [{ value: days, unit: d }, { value: hours, unit: h }, { value: minutes, unit: m }];
    }

    // countdownParts() as one text: "5d 18h".
    function spelled(parts) {
        return parts.map(part => part.value + part.unit).join(" ");
    }

    // Time to a reset spelled out for screen readers: "2 days 21 hours".
    function duration(resetsAt, nowMs) {
        const left = Format.timeLeft(resetsAt, nowMs);
        if (left === null) {
            return "";
        }
        const days = i18ncp("@info:tooltip part of a time left", "%1 day", "%1 days", left.days);
        const hours = i18ncp("@info:tooltip part of a time left", "%1 hour", "%1 hours", left.hours);
        const minutes = i18ncp("@info:tooltip part of a time left", "%1 minute", "%1 minutes", left.minutes);
        const pair = (first, second, secondCount) => secondCount > 0
            ? i18nc("@info:tooltip a time left in two units, e.g. 2 days 21 hours", "%1 %2", first, second) : first;
        return left.days > 0 ? pair(days, hours, left.hours)
             : left.hours > 0 ? pair(hours, minutes, left.minutes)
             : minutes;
    }

    // How long ago `epoch` was, by its largest unit in the panel's letters:
    // "3h ago", "12m ago", or "just now" under a minute. The time since it
    // is the time left until as far ahead of now.
    function ago(epoch, nowMs) {
        const parts = countdownParts(2 * nowMs / 1000 - epoch, nowMs, true);
        return parts.length > 0 ? i18nc("@info how long ago something happened, e.g. 3h ago", "%1 ago", spelled(parts))
                                : i18nc("@info something happened under a minute ago", "just now");
    }

    // ago() spelled out for screen readers: "3 hours 10 minutes ago".
    function agoSpoken(epoch, nowMs) {
        const since = duration(2 * nowMs / 1000 - epoch, nowMs);
        return since ? i18nc("@info:accessible how long ago something happened, e.g. 3 hours 10 minutes ago", "%1 ago", since)
                     : i18nc("@info something happened under a minute ago", "just now");
    }

    // Whether a window spans a month, as Kimi's and OpenCode Go's do, rather
    // than a week or less. Its times then carry their date, since a weekday
    // alone could be any of four or five.
    function monthly(window) {
        return window ? window.windowSeconds > 7 * 86400 : false;
    }

    // The day of a Date in a window: its weekday, "Sun", and in a monthly
    // window the date after it, "Thu 11/26/26".
    function dayOf(date, window) {
        const weekday = Qt.locale().dayName(date.getDay(), Locale.ShortFormat);
        return monthly(window) ? i18nc("@info a weekday and a date, e.g. Tue 10/13/26", "%1 %2", weekday,
                                       date.toLocaleDateString(Qt.locale(), Locale.ShortFormat))
                               : weekday;
    }

    // When a window resets, in the user's locale: "Sun 7:00 AM EDT" in the
    // desktop clock's zone when the helper passes one, else "Sun 7:00 AM" in
    // system time; in a monthly window with the date, "Thu 11/26/26 7:00 PM".
    function resetDate(window) {
        if (!window || !Format.usable(window.resetsAt)) {
            return "";
        }
        const zone = window.clockZone;
        // To the nearest minute: a reset reported as 10:59:59 reads as 11:00.
        const date = zonedDate(Math.round(window.resetsAt / 60) * 60, window);
        const day = dayOf(date, window);
        const time = shortTime(date);
        return zone && zone.abbreviation
            ? i18nc("@info day, time and time zone of a reset, e.g. Sun 7:00 AM EDT or Thu 11/26/26 7:00 PM EST", "%1 %2 %3",
                    day, time, zone.abbreviation)
            : i18nc("@info day and time of a reset, e.g. Sun 7:00 AM or Thu 11/26/26 7:00 PM", "%1 %2", day, time);
    }

    // That a window's reset has passed with no reading since, as a sentence.
    function resetPassedText(window) {
        return monthly(window)
            ? i18nc("@info %1 is a weekday, date and time, with a time zone where the reset has one, as in Thu 11/26/26 7:00 PM EST",
                    "The month reset at %1, with no reading since.", resetDate(window))
            : i18nc("@info %1 is a weekday and time, with a time zone where the reset has one, as in Sun 7:00 AM EDT",
                    "The week reset at %1, with no reading since.", resetDate(window));
    }

    // Formats a time within a window, such as when its limit runs out, as a
    // weekday and time: "Tue 3:30 AM". A time six or more days from now also
    // gets its date, "Tue 12/1/26 3:30 AM" (see dayNear()). No time zone is
    // shown; the text around the time says which clock the window uses.
    function weekdayTime(epoch, window, nowMs = Date.now()) {
        if (!Format.usable(epoch)) {
            return "";
        }
        const date = zonedDate(epoch, window);
        return i18nc("@info day and time within a usage window, e.g. Tue 3:30 AM or Tue 12/1/26 3:30 AM", "%1 %2",
                     dayNear(date, epoch, nowMs), shortTime(date));
    }

    // The weekday of `date`, the wall-clock time at `epoch`: "Tue". When
    // `epoch` is six or more days from now, the weekday alone could be read
    // as this week's, so the date follows it: "Tue 10/13/26".
    function dayNear(date, epoch, nowMs) {
        const weekday = Qt.locale().dayName(date.getDay(), Locale.ShortFormat);
        return Math.abs(epoch * 1000 - nowMs) < 6 * 86400000 ? weekday
            : i18nc("@info a weekday and a date, e.g. Tue 10/13/26", "%1 %2", weekday,
                    date.toLocaleDateString(Qt.locale(), Locale.ShortFormat));
    }

    // What the session starter is doing, under its switches in the Claude,
    // Codex or OpenCode Go popup. `starter` is the helper's { enabled, on, windows, state,
    // at, next, reason, window, clockZone, atClockZone } (see usage.py), or
    // UsageData's "failed" with the helper's error and reason "helper" after
    // a --start that didn't run, or "switch" after a switch change that
    // didn't take.
    // Times are to the minute, in the desktop clock's zone when the helper
    // gives the starter one, as it does the resets, else in system time; the
    // tile's caption names the zone once. `at` takes the zone at that time,
    // since a week Codex started can span a change of daylight saving time.
    // Each sentence has a string for a time today ("at 11:40 PM") and one
    // for another day, with the weekday and time apart ("Wed 1:46 AM"), so a
    // language can word each its own way. Six or more days away, as a Codex
    // week's start and end can be, the weekday could be today's, so the date
    // follows it ("Tue 10/13/26 3:33 AM").
    function starterStatus(item, starter, nowMs) {
        const s = starter ?? { state: "off" };
        if (s.reason === "proxy-source") {
            return "";
        }
        const claude = item === "claude";
        // OpenCode Go has only a session to start, so its sentences are its own.
        const opencode = item === "opencode";
        const antigravity = item === "antigravity";
        // Older reports and test stand-ins default to Claude's session and
        // Codex's week; current reports name the detected window explicitly.
        const session = s.window ? s.window === "session" : claude || opencode;
        const zone = epoch => {
            const clockZone = epoch === s.at && s.atClockZone ? s.atClockZone : s.clockZone;
            return clockZone ? { clockZone: clockZone, resetsAt: epoch } : null;
        };
        const date = epoch => zonedDate(Math.round(epoch / 60) * 60, zone(epoch));
        const day = epoch => dayNear(date(epoch), epoch, nowMs);
        const time = epoch => shortTime(date(epoch));
        const onDay = (epoch, today, otherDay) =>
            date(epoch).toDateString() === zonedDate(nowMs / 1000, zone(epoch)).toDateString() ? today : otherDay;
        const both = (first, second) => i18nc("@info two sentences of the session starter's status, in order", "%1 %2", first, second);
        const confirming = onDay(s.next, i18nc("@info %1 is a time today", "Confirming at %1.", time(s.next)),
                                 i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Confirming %1 %2.", day(s.next), time(s.next)));
        const tryingAgain = onDay(s.next, i18nc("@info %1 is a time today", "Trying once more at %1.", time(s.next)),
                                  i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Trying once more %1 %2.", day(s.next), time(s.next)));
        switch (s.state) {
        case "off": {
            // What the plan lets Ringside start, when the report says.
            const can = s.windows ? Array.from(s.windows) : [session ? "session" : "week"];
            return opencode
                ? i18nc("@info under the session starter's switch while it is off", "When a session ends, Ringside sends OpenCode Go a one-word message to start the next one.")
                : claude
                ? i18nc("@info under the session starter's switch while it is off", "When a session ends, Ringside sends Claude a one-word message to start the next one.")
                : antigravity
                ? (can.includes("session") && can.includes("week")
                    ? i18nc("@info under the Auto start session and Auto start week switches while they are off; either is a session or a week",
                            "When either ends, Ringside sends Antigravity a one-word message to start the next one.")
                    : can.includes("session")
                    ? i18nc("@info under the session starter's switch while it is off", "When a session ends, Ringside sends Antigravity a one-word message to start the next one.")
                    : i18nc("@info under the session starter's switch while it is off", "When a week ends, Ringside sends Antigravity a one-word message to start the next one."))
                : can.includes("session") && can.includes("week")
                ? i18nc("@info under the Auto start session and Auto start week switches while they are off; either is a session or a week",
                        "When either ends, Ringside sends Codex a one-word message to start the next one.")
                : can.includes("session")
                ? i18nc("@info under the session starter's switch while it is off", "When a session ends, Ringside sends Codex a one-word message to start the next one.")
                : i18nc("@info under the session starter's switch while it is off", "When a week ends, Ringside sends Codex a one-word message to start the next one.");
        }
        case "waiting":
            return session
                ? onDay(s.next, i18nc("@info %1 is a time today", "The next session starts at %1.", time(s.next)),
                        i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "The next session starts %1 %2.", day(s.next), time(s.next)))
                : onDay(s.next, i18nc("@info %1 is a time today", "The next week starts at %1.", time(s.next)),
                        i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "The next week starts %1 %2.", day(s.next), time(s.next)));
        case "confirming":
            return both(session
                ? onDay(s.at, i18nc("@info %1 is a time today", "Started a session at %1.", time(s.at)),
                        i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Started a session %1 %2.", day(s.at), time(s.at)))
                : onDay(s.at, i18nc("@info %1 is a time today", "Started a week at %1.", time(s.at)),
                        i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Started a week %1 %2.", day(s.at), time(s.at))),
                confirming);
        case "started":
            // A Codex week's next is its end, which the reset line gives.
            return session
                ? both(onDay(s.at, i18nc("@info %1 is a time today", "Started a session at %1.", time(s.at)),
                             i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Started a session %1 %2.", day(s.at), time(s.at))),
                       onDay(s.next, i18nc("@info the next session; %1 is a time today", "The next one starts at %1.", time(s.next)),
                             i18nc("@info the next session; %1 is a weekday, or a weekday and date, %2 a time", "The next one starts %1 %2.", day(s.next), time(s.next))))
                : onDay(s.at, i18nc("@info %1 is a time today", "Started this week at %1.", time(s.at)),
                        i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Started this week %1 %2.", day(s.at), time(s.at)));
        case "weekly":
            // Go's week or month, whichever holds it longer.
            if (opencode) {
                return onDay(s.next, i18nc("@info %1 is a time today", "Weekly or monthly limit reached. The next session starts at %1, when it resets.", time(s.next)),
                             i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Weekly or monthly limit reached. The next session starts %1 %2, when it resets.", day(s.next), time(s.next)));
            }
            return session
                ? onDay(s.next, i18nc("@info %1 is a time today", "Weekly limit reached. The next session starts at %1, when the limit resets.", time(s.next)),
                        i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Weekly limit reached. The next session starts %1 %2, when the limit resets.", day(s.next), time(s.next)))
                : onDay(s.next, i18nc("@info %1 is a time today", "Weekly limit reached. The next week starts at %1, when the limit resets.", time(s.next)),
                        i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Weekly limit reached. The next week starts %1 %2, when the limit resets.", day(s.next), time(s.next)));
        case "failed":
            if (opencode) {
                switch (s.reason) {
                case "not-installed":
                    return i18nc("@info", "Can't start a session: OpenCode isn't installed.");
                case "program":
                    return i18nc("@info", "Can't start a session: the opencode program set in Settings can't be run.");
                case "signed-out":
                    return i18nc("@info", "Can't start a session: OpenCode is signed out. Run opencode auth login opencode to sign in.");
                case "no-model":
                    return i18nc("@info", "Can't start a session: OpenCode lists none of the Go models Ringside sends its message with.");
                case "not-responding":
                    return onDay(s.next, i18nc("@info %1 is a time today", "Can't start a session: OpenCode isn't responding. Trying again at %1.", time(s.next)),
                                 i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Can't start a session: OpenCode isn't responding. Trying again %1 %2.", day(s.next), time(s.next)));
                }
            }
            if (antigravity) {
                switch (s.reason) {
                case "not-installed":
                    return session ? i18nc("@info", "Can't start a session: Antigravity CLI (agy) isn't installed.")
                                   : i18nc("@info", "Can't start a week: Antigravity CLI (agy) isn't installed.");
                case "program":
                    return session ? i18nc("@info", "Can't start a session: the agy program set in Settings can't be run.")
                                   : i18nc("@info", "Can't start a week: the agy program set in Settings can't be run.");
                case "signed-out":
                    return session ? i18nc("@info", "Can't start a session: Antigravity is signed out. Run agy in a terminal to sign in.")
                                   : i18nc("@info", "Can't start a week: Antigravity is signed out. Run agy in a terminal to sign in.");
                case "no-model":
                    return session ? i18nc("@info", "Can't start a session: Antigravity lists no model Ringside can send its message with.")
                                   : i18nc("@info", "Can't start a week: Antigravity lists no model Ringside can send its message with.");
                case "not-responding":
                    return session
                        ? onDay(s.next, i18nc("@info %1 is a time today", "Can't start a session: Antigravity isn't responding. Trying again at %1.", time(s.next)),
                                i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Can't start a session: Antigravity isn't responding. Trying again %1 %2.", day(s.next), time(s.next)))
                        : onDay(s.next, i18nc("@info %1 is a time today", "Can't start a week: Antigravity isn't responding. Trying again at %1.", time(s.next)),
                                i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Can't start a week: Antigravity isn't responding. Trying again %1 %2.", day(s.next), time(s.next)));
                }
            }
            if (s.reason === "not-installed") {
                return claude ? i18nc("@info", "Can't start a session: Claude Code isn't installed.")
                              : session ? i18nc("@info", "Can't start a session: Codex isn't installed.")
                                        : i18nc("@info", "Can't start a week: Codex isn't installed.");
            }
            if (s.reason === "program") {
                return claude ? i18nc("@info", "Can't start a session: the claude program set in Settings can't be run.")
                              : session ? i18nc("@info", "Can't start a session: the codex program set in Settings can't be run.")
                                        : i18nc("@info", "Can't start a week: the codex program set in Settings can't be run.");
            }
            if (s.reason === "signed-out") {
                return claude
                    ? i18nc("@info", "Can't start a session: Claude Code is signed out. Run claude in a terminal to sign in.")
                    : session
                    ? i18nc("@info", "Can't start a session: Codex is signed out. Run codex in a terminal to sign in.")
                    : i18nc("@info", "Can't start a week: Codex is signed out. Run codex in a terminal to sign in.");
            }
            if (s.reason === "not-subscription" && claude) {
                return i18nc("@info", "Can't start a session: Claude Code isn't signed in with a Claude subscription.");
            }
            if (s.reason === "not-responding") {
                return claude
                    ? onDay(s.next, i18nc("@info %1 is a time today", "Can't start a session: Claude Code isn't responding. Trying again at %1.", time(s.next)),
                            i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Can't start a session: Claude Code isn't responding. Trying again %1 %2.", day(s.next), time(s.next)))
                    : session
                    ? onDay(s.next, i18nc("@info %1 is a time today", "Can't start a session: Codex isn't responding. Trying again at %1.", time(s.next)),
                            i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Can't start a session: Codex isn't responding. Trying again %1 %2.", day(s.next), time(s.next)))
                    : onDay(s.next, i18nc("@info %1 is a time today", "Can't start a week: Codex isn't responding. Trying again at %1.", time(s.next)),
                            i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Can't start a week: Codex isn't responding. Trying again %1 %2.", day(s.next), time(s.next)));
            }
            if (s.reason === "unchecked") {
                return onDay(s.next, i18nc("@info %1 is a time today", "Couldn't check the limits. Trying again at %1.", time(s.next)),
                             i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Couldn't check the limits. Trying again %1 %2.", day(s.next), time(s.next)));
            }
            // A send that never left, or a --start that didn't run.
            if (s.reason === "not-sent" || s.reason === "helper") {
                const retry = session
                    ? onDay(s.next, i18nc("@info %1 is a time today", "Couldn't start a session. Trying again at %1.", time(s.next)),
                            i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Couldn't start a session. Trying again %1 %2.", day(s.next), time(s.next)))
                    : onDay(s.next, i18nc("@info %1 is a time today", "Couldn't start a week. Trying again at %1.", time(s.next)),
                            i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Couldn't start a week. Trying again %1 %2.", day(s.next), time(s.next)));
                return s.error ? both(retry, s.error) : retry;
            }
            if (s.reason === "switch") {
                return i18nc("@info under the session starter's switch, which snapped back; %1 is the error the usage helper printed",
                             "Couldn't change the switch: %1", s.error);
            }
            break;
        case "retrying":
            return both(session
                ? onDay(s.at, i18nc("@info %1 is a time today", "Couldn't confirm the session started at %1.", time(s.at)),
                        i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Couldn't confirm the session started %1 %2.", day(s.at), time(s.at)))
                : onDay(s.at, i18nc("@info %1 is a time today", "Couldn't confirm the week started at %1.", time(s.at)),
                        i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Couldn't confirm the week started %1 %2.", day(s.at), time(s.at))),
                tryingAgain);
        case "paused":
            return session
                ? onDay(s.next, i18nc("@info %1 is a time today", "Couldn't confirm two sessions in a row. Paused until %1.", time(s.next)),
                        i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Couldn't confirm two sessions in a row. Paused until %1 %2.", day(s.next), time(s.next)))
                : onDay(s.next, i18nc("@info %1 is a time today", "Couldn't confirm two weeks in a row. Paused until %1.", time(s.next)),
                        i18nc("@info %1 is a weekday, or a weekday and date, %2 a time", "Couldn't confirm two weeks in a row. Paused until %1 %2.", day(s.next), time(s.next)));
        }
        return "";
    }

    // A Date whose fields read as the wall clock at `epoch` for a window: in
    // its clock zone when that differs from system time at the reset, else in
    // system time, which keeps daylight saving right across the week.
    function zonedDate(epoch, window) {
        const zone = window ? window.clockZone : null;
        const resetsAt = window && Format.usable(window.resetsAt) ? window.resetsAt : epoch;
        const systemOffset = -new Date(resetsAt * 1000).getTimezoneOffset() * 60;
        return zone && zone.offset !== systemOffset ? Format.wallClock(epoch, zone.offset) : new Date(epoch * 1000);
    }

    // "4:12 PM" today, the date and time otherwise, in system time.
    function timeOfDay(epoch, nowMs) {
        if (!Format.usable(epoch)) {
            return "";
        }
        const when = new Date(epoch * 1000);
        const locale = Qt.locale();
        return when.toDateString() === new Date(nowMs).toDateString()
            ? shortTime(when)
            : when.toLocaleString(locale, withoutSeconds(locale.dateTimeFormat(Locale.ShortFormat)));
    }

    // A time in the locale's short format, to the minute. Qt 6.6 gives the
    // C locale's short time with seconds, "17:49:00", which would claim more
    // than a reset to the minute or a run-out to ten minutes knows.
    function shortTime(date) {
        const locale = Qt.locale();
        return date.toLocaleTimeString(locale, withoutSeconds(locale.timeFormat(Locale.ShortFormat)));
    }

    function withoutSeconds(format) {
        return format.replace(/[:.]ss?/, "");
    }

    // When point `index` of a graph's `count` was read, as the time of day:
    // to the second at a minute, and to the minute at an hour or a day,
    // where a point stands for the readings from then on.
    function pointTime(index, count) {
        const at = History.pointTime(monitor.graphSpan, index, count, monitor.sampledAt, monitor.sampleInterval);
        if (!Number.isFinite(at)) {
            return "";
        }
        const date = new Date(at);
        if (monitor.graphSpan !== "minute") {
            return shortTime(date);
        }
        const locale = Qt.locale();
        const format = locale.timeFormat(Locale.ShortFormat);
        return date.toLocaleTimeString(locale, /s/.test(format) ? format : format.replace(/(m+)/, "$1:ss"));
    }

    // A graph point's reading, written by `text`, and when it was read: "30%
    // · 2:14:05 PM". At an hour or a day a point is a stretch of readings,
    // so it gives their average and the highest of them.
    function pointText(values, highs, index, text) {
        const v = values[index];
        const reading = !Number.isFinite(v) ? i18nc("@info a point on a graph with no reading", "no reading")
            : highs.length > index && Number.isFinite(highs[index])
            ? i18nc("@info an hour's or a day's graph point: the average and the highest reading behind it, e.g. avg 30%, high 52%",
                    "avg %1, high %2", text(v), text(highs[index]))
            : text(v);
        return pointAt(reading, index, values.length);
    }

    // A reading already written, and when point `index` of `count` was read.
    function pointAt(reading, index, count) {
        const when = pointTime(index, count);
        return when ? i18nc("@info a graph point's reading and its time of day, e.g. 30% · 2:14:05 PM", "%1 · %2", reading, when)
                    : reading;
    }

    // A temperature in the unit shown, as a graph's caption line writes one.
    function degreesText(celsius) {
        const t = Format.temperature(celsius, monitor.fahrenheit);
        return monitor.fahrenheit ? i18nc("@info a temperature, e.g. 199 °F", "%1 °F", t)
                                  : i18nc("@info a temperature, e.g. 93 °C", "%1 °C", t);
    }

    // A percentage, "62%", in the locale's digits, as every view writes
    // one; a dash in place of the number without a reading.
    function percent(value) {
        return i18nc("@info a percentage", "%1%", Format.percent(value));
    }

    function percentText(value) {
        return Number.isFinite(value) ? percent(value) : i18nc("@info:tooltip no reading", "unavailable");
    }

    function temperatureText(celsius) {
        if (!Format.temperatureValid(celsius)) {
            return i18nc("@info:tooltip no reading", "unavailable");
        }
        const text = monitor.fahrenheit
            ? i18nc("@info:tooltip a temperature", "%1 °F", Format.temperature(celsius, true))
            : i18nc("@info:tooltip a temperature", "%1 °C", Format.temperature(celsius, false));
        const level = monitor.heat(celsius);
        return level === 2 ? i18nc("@info:tooltip a temperature above the red threshold", "%1, hot", text)
             : level === 1 ? i18nc("@info:tooltip a temperature above the amber threshold", "%1, warm", text)
             : text;
    }

    function gpuText(slot) {
        if (slot.phase === "asleep") {
            return i18nc("@info:tooltip the GPU is powered down", "Off");
        }
        return slot.reportsTemperature
            ? i18nc("@info:tooltip GPU usage and temperature", "Usage %1, temperature %2",
                    percentText(slot.panelUsage), temperatureText(slot.panelTemperature))
            : i18nc("@info:tooltip GPU usage; this GPU has no temperature sensor", "Usage %1", percentText(slot.panelUsage));
    }

    function rateText(reading) {
        return reading.value === "–" ? i18nc("@info:tooltip no reading", "unavailable")
                                     : i18nc("@info:tooltip a transfer rate, e.g. 24.8 Mb/s", "%1 %2", reading.value, reading.unit);
    }

    // What a rate graph's caption line says about its top, which is the
    // peak in view: "peak 24.8 Mb/s", or nothing before the first sample.
    // An hour or a day passes its buckets' highest readings, which its band
    // reaches. Under the graph's floor the top is the floor, and this still
    // names the peak.
    function peakText(samples, bits) {
        const top = History.peak(samples);
        if (top === null) {
            return "";
        }
        const r = Format.rate(top.value, bits);
        return i18nc("@title:group at the end of a rate graph's caption line, after THROUGHPUT · 1 min or READ · 1 day: its highest rate, as in peak 24.8 Mb/s",
                     "peak %1 %2", r.value, r.unit);
    }

    // A temperature sensor's label in plain words, for the caption under a
    // CPU or GPU temperature: k10temp's Tccd1, amdgpu's junction and mem.
    // The whole chip's sensor (k10temp's Tctl and Tdie, coretemp's Package
    // id 0, amdgpu's edge) gets none. Any other label, such as an NVMe
    // drive's Composite, is shown as it is.
    function sensorName(raw) {
        // The whole chip's own sensor goes unnamed: a CPU's or GPU's
        // temperature is the chip's unless a caption says otherwise.
        if (/^(Tctl|Tdie|Package id \d+|edge)$/.test(raw)) {
            return "";
        }
        const chiplet = /^Tccd(\d+)$/.exec(raw);
        if (chiplet) {
            return i18nc("@label temperature sensor for one of a processor's chiplets, e.g. chiplet 1", "chiplet %1",
                         Format.whole(Number(chiplet[1])));
        }
        switch (raw) {
        case "junction":
            return i18nc("@label temperature sensor for the hottest spot on a GPU", "hotspot");
        case "mem":
            return i18nc("@label temperature sensor for a GPU's memory", "memory");
        }
        return raw;
    }
}
