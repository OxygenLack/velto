import Foundation

/// Text output for every integration. Pure functions of the snapshot, so the checks can pin them down.
public enum Render {
    // MARK: Terminal

    public struct Style {
        public var color: Bool
        public init(color: Bool) { self.color = color }

        public func paint(_ text: String, _ code: String) -> String { color ? "\u{1b}[\(code)m\(text)\u{1b}[0m" : text }
        public func bold(_ t: String) -> String { paint(t, "1") }
        public func muted(_ t: String) -> String { paint(t, "2") }
        // Brand tokens as 24-bit colors: critical #E66A56, warning #E8AD61, success #6EBFA5, info #78A6D8, iris #8E93F2.
        public func critical(_ t: String) -> String { paint(t, "38;2;230;106;86") }
        public func warning(_ t: String) -> String { paint(t, "38;2;232;173;97") }
        public func success(_ t: String) -> String { paint(t, "38;2;110;191;165") }
        public func info(_ t: String) -> String { paint(t, "38;2;120;166;216") }

        public func tone(_ tone: Tone, _ t: String) -> String {
            switch tone {
            case .critical: critical(t)
            case .warning: warning(t)
            case .info: info(t)
            case .success: success(t)
            case .muted: muted(t)
            }
        }

        public func severity(_ s: Severity, _ t: String) -> String { tone(s.tone, t) }

        public func health(_ status: Status, _ t: String) -> String {
            // "? unavailable" is a warning on the terminal, where it means the app isn't running.
            status.health == .unavailable ? warning(t) : tone(status.health.tone(worst: status.worst), t)
        }
    }

    /// `velto alerts`: grouped by source, worst first, aligned columns. Uses dots as text, never emoji.
    /// `grouped` folds same-name alerts within a source into one row; each keeps its own identity.
    public static func alerts(_ snapshot: Snapshot?, source: String? = nil, filter: AlertFilter = AlertFilter(), grouped: Bool = false,
                              style: Style, now: Date = Date()) -> String {
        let status = Status(snapshot: snapshot, now: now)
        guard let snapshot = snapshot.map(safe), !snapshot.sources.isEmpty else { return style.health(status, status.headline) + "\n" + style.muted(status.detail(now: now)) + "\n" }
        let groups = snapshot.sources.filter { source == nil || $0.name.caseInsensitiveCompare(source!) == .orderedSame }
        if groups.isEmpty { return "No source named \"\(source!)\". Sources: \(snapshot.sources.map(\.name).joined(separator: ", "))\n" }

        var out = style.health(status, status.headline) + style.muted("  (\(Format.count(snapshot.sources.count, "source")))") + "\n"
        out += style.muted(status.detail(now: now)) + "\n"
        let shown = groups.map { group in (group, group.alerts.filter(filter.matches)) }
        let nameWidth = min(36, (shown.flatMap(\.1).map { $0.name.count + (grouped ? 4 : 0) }
            + groups.flatMap(\.breaches).map(\.name.count)).max() ?? 0)
        func pad(_ text: String) -> String {
            let width = max(nameWidth, 1)
            return text.count > width ? String(text.prefix(width - 1)) + "…" : text.padding(toLength: width, withPad: " ", startingAt: 0)
        }
        for (group, alerts) in shown {
            out += "\n  " + style.bold(group.name) + "  "
            // Counts come from the whole source, not the filtered rows: a filter narrows the list, not the state.
            let state = SourceState(snapshot: group, now: now)
            func snoozedPart(_ n: Int) -> String { n > 0 ? style.muted(" · \(n) snoozed") : "" }
            switch state {
            case .paused(let reason):
                out += style.muted("paused · \(reason)")
                if !group.alerts.isEmpty { out += style.muted(" · cached from \(group.lastSuccess.map { Format.ago($0, now: now) } ?? "earlier")") }
            case .offline(let error):
                out += style.warning("offline") + style.muted(" · \(error)")
                if !group.alerts.isEmpty { out += style.muted(" · showing cached") }
            case let .firing(count, snoozed, worst):
                out += style.severity(worst, "\(count) firing") + snoozedPart(snoozed)
            case let .unverified(unknown, snoozed):
                out += style.warning("0 firing") + style.muted(" · " + (unknown == 1 ? "1 check" : "\(unknown) checks") + " no data") + snoozedPart(snoozed)
            case .clear(let snoozed):
                out += style.success("0 firing") + snoozedPart(snoozed)
            case .off, .incomplete, .unchecked:
                out += style.muted(state.summary)
            }
            out += "\n"
            for row in grouped ? Grouping.group(alerts) : alerts.map({ AlertGroup(id: $0.id, name: $0.name, alerts: [$0]) }) {
                if row.alerts.count > 1 {
                    out += "    " + style.severity(row.worst, "●") + " " + pad("\(row.name) ×\(row.alerts.count)") + "  "
                        + style.muted(row.targets.joined(separator: ", ")) + "\n"
                    continue
                }
                let alert = row.alerts[0]
                if let until = alert.snoozedUntil, alert.isSnoozed(now: now) {
                    out += "    " + style.muted("◌ " + pad(alert.name) + "  " + [alert.target, "snoozed until \(Format.clock(until))"].compactMap { $0 }.joined(separator: " · ")) + "\n"
                    continue
                }
                let place = [alert.target, alert.activeAt.map { Format.duration(now.timeIntervalSince($0)) }, alert.owner].compactMap { $0 }.joined(separator: " · ")
                out += "    " + style.severity(alert.severity, "●") + " " + pad(alert.name) + "  " + style.muted(place)
                    + (alert.isNew(now: now) ? "  " + style.info("new") : "")
                    + (alert.flapCount.map { "  " + style.warning("⟳ \($0)× in 1h") } ?? "") + "\n"
                if alert.opensInExplore, let explore = alert.safeURL { out += "      " + style.muted("explore: \(explore.absoluteString)") + "\n" }
                if let runbook = alert.runbookURL { out += "      " + style.muted("runbook: \(runbook.absoluteString)") + "\n" }
            }
            // A paused source's cached checks are not current: like `breaches`, leave them out.
            for check in group.breaches where filter.minimum >= check.state.severity {
                out += "    " + style.severity(check.state.severity, "●") + " " + pad(check.name) + "  " + style.muted(check.display) + "\n"
            }
            let resolved = group.resolved.filter { now.timeIntervalSince($0.resolvedAt) < SnapshotMerge.resolvedWindow }
            if !resolved.isEmpty {
                out += "    " + style.muted("resolved in the last hour") + "\n"
                for item in resolved {
                    let place = [item.alert.target, Format.ago(item.resolvedAt, now: now)].compactMap { $0 }.joined(separator: " · ")
                    out += "    " + style.success("✓") + " " + style.muted(item.alert.name + "  " + place) + "\n"
                }
            }
        }
        return out
    }

    /// `velto checks`: every check per source, healthy ones too, with ✓ ! × ? marks.
    public static func checks(_ snapshot: Snapshot?, source: String? = nil, style: Style, now: Date = Date()) -> String {
        let sources = (snapshot.map(safe)?.sources ?? []).filter { !$0.checks.isEmpty && (source == nil || $0.name.caseInsensitiveCompare(source!) == .orderedSame) }
        guard !sources.isEmpty else {
            return style.muted(source.map { "No checks for a source named \"\($0)\"." } ?? "No checks yet. Add pinned queries, target health or probes to a source in Settings.") + "\n"
        }
        let width = min(36, sources.flatMap(\.checks).map(\.name.count).max() ?? 0)
        var out = ""
        for group in sources {
            out += (out.isEmpty ? "" : "\n") + "  " + style.bold(group.name)
            if let reason = group.pausedReason { out += "  " + style.muted("paused · \(reason) · cached") }
            else if group.error != nil { out += "  " + style.warning("offline · cached") }
            out += "\n"
            for check in group.checks {
                let mark = switch check.state {
                case .ok: style.success("✓")
                case .warn: style.warning("!")
                case .crit: style.critical("×")
                case .unknown: style.warning("?")
                }
                let name = check.name.count > width ? String(check.name.prefix(width - 1)) + "…" : check.name.padding(toLength: width, withPad: " ", startingAt: 0)
                out += "    " + mark + " " + name + "  " + check.display + (check.message.map { style.muted("  " + $0) } ?? "") + "\n"
            }
        }
        return out
    }

    /// `velto history`: newest first, grouped by day.
    public static func history(_ events: [HistoryEvent], style: Style, now: Date = Date(), calendar: Calendar = .current) -> String {
        guard !events.isEmpty else { return style.muted("No alerts fired or resolved in this period.") + "\n" }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "EEE d MMM"
        var out = ""
        var day: Date?
        let nameWidth = min(36, events.map(\.name.count).max() ?? 0)
        for var event in events.sorted(by: { $0.at > $1.at }) {
            event.name = Format.stripControls(event.name)
            event.source = Format.stripControls(event.source)
            event.target = event.target.map(Format.stripControls)
            let start = calendar.startOfDay(for: event.at)
            if start != day {
                day = start
                let label = calendar.isDate(start, inSameDayAs: now) ? "Today" : calendar.isDate(start, inSameDayAs: now.addingTimeInterval(-86400)) ? "Yesterday" : formatter.string(from: start)
                out += (out.isEmpty ? "" : "\n") + style.bold(label) + "\n"
            }
            let mark = event.kind == .fired ? style.critical("●") : style.success("✓")
            let name = event.name.count > nameWidth ? String(event.name.prefix(nameWidth - 1)) + "…" : event.name.padding(toLength: nameWidth, withPad: " ", startingAt: 0)
            let place = [event.source, event.target].compactMap { $0 }.joined(separator: " · ")
            out += "  " + style.muted(Format.clock(event.at, calendar: calendar)) + "  " + mark + " " + name + "  "
                + style.muted("\(event.kind == .fired ? "fired" : "resolved") · \(place)") + "\n"
        }
        return out
    }

    // MARK: Status lines

    public static func plain(_ snapshot: Snapshot?, now: Date = Date()) -> String { "\(Status(snapshot: snapshot, now: now).firing)" }

    /// Starship: nothing when healthy, so the segment disappears; otherwise the compact count.
    public static func starship(_ snapshot: Snapshot?, now: Date = Date()) -> String { Status(snapshot: snapshot, now: now).compact }

    /// Waybar `custom` module with `return-type: json`. `class` carries the health for CSS styling.
    public static func waybar(_ snapshot: Snapshot?, now: Date = Date()) -> String {
        let status = Status(snapshot: snapshot, now: now)
        var tooltip = alerts(snapshot, style: Style(color: false), now: now).trimmingCharacters(in: .newlines)
        if snapshot?.sources.contains(where: { !$0.checks.isEmpty }) == true {
            tooltip += "\n\nChecks\n" + checks(snapshot, style: Style(color: false), now: now).trimmingCharacters(in: .newlines)
        }
        let payload: [String: String] = ["text": status.compact.isEmpty ? "0" : status.compact, "tooltip": tooltip,
                                         "class": status.health.rawValue, "alt": status.health.rawValue]
        let data = (try? JSONSerialization.data(withJSONObject: payload, options: [.sortedKeys])) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    /// xbar plugin output: only parameters xbar knows, since it rejects the whole output on an unknown one.
    /// The title is text; where the compact status is empty it shows a check mark (healthy) or the name. Each alert row
    /// opens its link when it has one.
    public static func xbar(_ snapshot: Snapshot?, cli: String, now: Date = Date()) -> String {
        bar(snapshot, cli: cli, sfSymbols: false, now: now)
    }

    /// SwiftBar plugin output: as `xbar`, with an SF Symbol (`sfimage`, SwiftBar only) next to the count.
    public static func swiftbar(_ snapshot: Snapshot?, cli: String, now: Date = Date()) -> String {
        bar(snapshot, cli: cli, sfSymbols: true, now: now)
    }

    private static func bar(_ snapshot: Snapshot?, cli: String, sfSymbols: Bool, now: Date) -> String {
        let status = Status(snapshot: snapshot, now: now)
        let snapshot = snapshot.map(safe)
        let title: String
        if sfSymbols {
            let symbol: String = switch status.health {
            case .paused: "pause.circle"
            case .healthy: "checkmark.circle"
            case .unverified: "questionmark.circle"
            case .firing, .partial: "flame"
            default: "exclamationmark.circle"
            }
            title = "\(status.compact) | sfimage=\(symbol)"
        } else {
            title = status.compact.isEmpty ? (status.health == .healthy ? "✓" : "Velto") : status.compact
        }
        var lines = [title, "---", "\(status.headline) | size=14", "\(status.detail(now: now)) | color=gray size=11"]
        for source in snapshot?.sources ?? [] {
            lines.append("---")
            if let reason = source.pausedReason {
                lines.append("\(clean(source.name)): paused · \(clean(reason)) | color=gray")
                continue
            }
            if case .offline(let error) = SourceState(snapshot: source, now: now) {
                lines.append("\(clean(source.name)): offline · \(clean(error)) | color=#E8AD61")
            } else {
                lines.append("\(clean(source.name)): \(SourceState(snapshot: source, now: now).summary)")
            }
            for alert in source.alerts {
                if let until = alert.snoozedUntil, alert.isSnoozed(now: now) {
                    lines.append("◌ \(clean(alert.name))  snoozed until \(Format.clock(until)) | color=gray trim=false")
                    continue
                }
                let color = switch alert.severity { case .critical: "#E66A56"; case .warning: "#E8AD61"; default: "#78A6D8" }
                let place = [alert.target, alert.activeAt.map { Format.duration(now.timeIntervalSince($0)) }].compactMap { $0 }.joined(separator: " · ")
                var line = "● \(clean(alert.name))  \(clean(place)) | color=\(color) trim=false"
                // Only a checked http(s) URL: anything else could smuggle in `bash=` or a file link.
                if let url = alert.safeURL { line += " href=\(url.absoluteString)" }
                lines.append(line)
                // Without the app's config there is no Grafana base, so only explicit dashboard links show here.
                if alert.opensInExplore, let explore = alert.safeURL { lines.append("--Explore | href=\(explore.absoluteString)") }
                if let runbook = alert.runbookURL { lines.append("--Runbook | href=\(runbook.absoluteString)") }
                if let dashboard = alert.dashboardURL(base: "") { lines.append("--Dashboard | href=\(dashboard.absoluteString)") }
            }
        }
        let checks = (snapshot?.sources ?? []).flatMap { source in source.checks.map { (source, $0) } }
        if !checks.isEmpty {
            lines += ["---", "Checks | color=gray size=11"]
            for (source, check) in checks {
                let color = switch check.state { case .ok: "#6EBFA5"; case .warn, .unknown: "#E8AD61"; case .crit: "#E66A56" }
                lines.append("\(clean(check.name))  \(clean(check.display)) | color=\(source.isPaused ? "gray" : color) trim=false")
            }
        }
        // Quoted: the app may sit in a folder with a space in its name.
        lines += ["---", "Refresh now | bash=\"\(cli)\" param1=refresh terminal=false refresh=true"]
        return lines.joined(separator: "\n")
    }

    /// `|` starts xbar's parameter section and a line break starts a new item, so neither may appear in a title.
    static func clean(_ s: String) -> String { Format.stripControls(s).replacingOccurrences(of: "|", with: "¦") }

    /// The snapshot with control characters taken out of every server-provided string, so an alert
    /// name can't send escape sequences to the terminal.
    static func safe(_ snapshot: Snapshot) -> Snapshot {
        func strip(_ s: String) -> String { Format.stripControls(s) }
        func strip(_ alert: Alert) -> Alert {
            var a = alert
            a.name = strip(a.name)
            a.target = a.target.map(strip)
            a.summary = a.summary.map(strip)
            a.severityLabel = a.severityLabel.map(strip)
            a.labels = a.labels.mapValues(strip)
            a.annotations = a.annotations.mapValues(strip)
            return a
        }
        var copy = snapshot
        for i in copy.sources.indices {
            var s = copy.sources[i]
            s.name = strip(s.name)
            s.error = s.error.map(strip)
            s.pausedReason = s.pausedReason.map(strip)
            s.alerts = s.alerts.map(strip)
            s.resolved = s.resolved.map { var r = $0; r.alert = strip(r.alert); return r }
            s.checks = s.checks.map { var c = $0; c.name = strip(c.name); c.display = strip(c.display); c.message = c.message.map(strip); return c }
            copy.sources[i] = s
        }
        return copy
    }

    public static func json(_ snapshot: Snapshot?, now: Date = Date()) -> String {
        struct Payload: Encodable { let status: String; let firing: Int; let offline: Int; let snapshot: Snapshot? }
        let status = Status(snapshot: snapshot, now: now)
        let data = (try? Store.encoder.encode(Payload(status: status.health.rawValue, firing: status.firing, offline: status.offline, snapshot: snapshot))) ?? Data()
        return String(decoding: data, as: UTF8.self)
    }
}
