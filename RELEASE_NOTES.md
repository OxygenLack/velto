# Velto v0.6.0

## New

- Everything the app does now works from the terminal: `velto snooze`, `unsnooze`, `snoozes`, `silence`, `unsilence`, `pause` and `resume`
- Manage sources from the CLI: `velto sources` and `velto source add|edit|show|apply|enable|disable|remove|duplicate|move|test|secret`, with options for probes, pinned queries, repositories and This Mac metrics
- `velto settings` and `velto settings set`, `velto backup export|import`, `velto claude connect|disconnect|status` and `velto open alerts|sources|settings`
- CLI changes go through the running app (started in the background if needed), so the menu, notifications and terminal always agree; secrets go to the Keychain and never into shell history
- Claude plan and ChatGPT plan sources: 5-hour and weekly subscription limits as bars, with warning and critical thresholds, read from files on this Mac only
- Snooze or silence by labels: a custom editor with `=`, `!=`, `=~` and `!~` matchers, durations from 15 minutes to 1 week, and snoozes that last until the alert resolves
- Each source can have its own check interval, from 15 seconds to 1 hour

## Quality of life

- The menu has keyboard navigation (← back, Esc closes, ⌘N adds a source) and a Notifications row for pausing and snoozing everything

---

# Velto v0.5.0

## New

- Add Source suggests sources found on this Mac; the empty Sources page offers them as one-click buttons
- The source type picker is grouped (Alerting, Uptime, Incidents, CI, Local), and pasted page URLs are cleaned up to the base URL
- The source editor shows the live state under the title (`Connected · 2 firing · checked 4s ago`), so testing is optional
- This Mac source: CPU, memory pressure, disk free, thermal state and battery as checks, with the busiest processes named when CPU or memory is high
- Ping and SSH probes: packet loss and latency without root, and the SSH server version
- Status page source for any Atlassian Statuspage, with presets for GitHub, Cloudflare, OpenAI, Claude and more: open incidents and unreported outages as alerts
- Uptime Kuma, Gatus and Healthchecks.io sources
- PagerDuty source: triggered and acknowledged incidents, by urgency
- Grafana Loki source: firing ruler alerts, tenant, and a Ready check from `/ready`
- Docker source: unhealthy, restarting, dead and crashed containers, through Docker Desktop, OrbStack, Colima or any `docker context`
- GitHub Actions and GitLab sources: a failed default-branch run is an alert until the build is green, with one-click setup from a signed-in `gh` and a checklist of your recent repositories
- API key authentication, sent the way each service expects, with a "Get a key" link next to the field
- Export history and firing alerts as CSV or JSON: `velto history|alerts --format csv|json` and an Export… button on the Alerts page

## Quality of life

- Notifications: minimum severity, per-source level (all, critical only, off), sound choice, reminders for critical alerts that keep firing, and optional unreachable/back-online notices
- Reminder timing survives a restart; a reminder that came due while Velto was closed arrives on the first check
- Pause notifications for 1 hour, 4 hours or until tomorrow from the menu, the window or the right-click menu, with a Resume banner
- Notification actions: Snooze 4 Hours and Open in Browser; summaries offer Snooze All and Pause; resolved alerts leave Notification Center and resolve notices say how long they fired
- Send Test Notification, and a warning when macOS blocks Velto's notifications
- Snooze All firing alerts at once, Unsnooze All, and a Snoozed list in Settings and each source's editor
- Right-click the menu bar icon for quick actions; optional ⌃⌥V shortcut; option to hide the count in the menu bar
- The menu footer has a Check Now button and a notifications bell; a source page links to its editor
- Turn sources off without removing them, duplicate and reorder them; removing a source asks first
- ⌘1–⌘4, ⌘N and ⌘F in the window; History covers 24 hours or 7 days, with search and per-day counts
- Export and import sources as JSON (secrets stay in the Keychain)
- Docker: "Docker isn't running" is recognized from newer CLIs, e.g. with OrbStack stopped

---

# Velto v0.4.0

## New

- Pinned PromQL queries on Prometheus and Mimir sources, with units, warn and crit thresholds, presets and a per-query Test; breached checks count as firing, empty results show "no data"
- `velto checks`, plus checks in xbar and the Waybar tooltip
- Scrape-target health for Prometheus sources (`Targets up 214/216`)
- Probes source: HTTP, TCP, TLS-expiry and DNS checks without any Prometheus

---

# Velto v0.3.0

## New

- Network-aware sources: check a source only on the VPN or when an internal host resolves; otherwise it shows as paused, not offline
- Local history of fires and resolves (7 days), `velto history`, and a History tab in the window
- Flapping alerts (3 or more starts in an hour) are marked `⟳ 4× in 1h`
- Alertmanager source, standalone or Mimir's, with tenant support
- Silence an alert upstream from the menu for Alertmanager and Grafana sources, with Undo
- Loki ruler, vmalert and Thanos Ruler documented as working with the existing types

---

# Velto v0.2.0

## New

- Alert context: runbook and dashboard links, one click from the menu, plus the owning team
- Alerts first seen in the last 10 minutes are marked New; alerts that resolved in the last hour are listed per source
- Optional notification when alerts resolve
- Filter the menu and window by severity and environment; same-name alerts fold into one expandable row
- `velto alerts --env NAME --group`
- Snooze an alert or an alert name locally for 1 hour, 4 hours or until tomorrow, from the menu or the notification
- Quiet hours pause notifications, optionally letting critical alerts through

---

# Velto v0.1.0

## New

- Menu bar app for Prometheus, Grafana Mimir and Grafana Alerting alerts, rebuilt in Swift from Pulse
- `velto` CLI with status, alerts, refresh and doctor, plus Starship, xbar and Waybar formats
- Sources and secrets managed in Settings, with tokens in the Keychain
- One-time import from Pulse

---

