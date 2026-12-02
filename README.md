<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Branding/velto-primary-dark.svg">
    <img src="Branding/velto-primary-light.svg" alt="velto" width="250">
  </picture>
</p>

<h1 align="center">Your infrastructure, at a glance.</h1>

<p align="center">Prometheus, Grafana and Alertmanager alerts in your macOS menu bar.<br>See what’s firing without switching to a dashboard.</p>

<p align="center">
  <a href="https://github.com/Varell-co/Velto/releases"><b>Download for Mac ↗</b></a> &nbsp; · &nbsp;
  <a href="docs/USAGE.md">Getting started</a> &nbsp; · &nbsp;
  <a href="docs/DEVELOPMENT.md">Build from source</a>
</p>

<p align="center"><sub>macOS 13+ deployment target &nbsp; · &nbsp; Menu bar and CLI &nbsp; · &nbsp; Pre-release</sub></p>

<p align="center">
  <img src="Branding/README/screen-hero.png" width="900" alt="Velto menu showing two firing alerts in Production and one in Homelab">
</p>

### Know what needs attention

![Velto Overview showing two critical alerts, one warning, two healthy sources and the menu bar preview](Branding/README/screen-overview.png)

See how many alerts are firing across your sources, from Prometheus, Grafana, Loki, Uptime Kuma, Gatus, Healthchecks.io and PagerDuty to the status pages of GitHub, Cloudflare and other services you depend on. Velto can notify you when an alert starts firing and marks cached results when a source is unreachable.

![Velto’s Alerts window with firing alerts grouped by source, search and severity filters](Branding/README/screen-controls.png)

**Find the alert you need.** Search by alert name, target or label, filter by severity, and group alerts that share a name. Open the linked runbook or dashboard when the alert supplies one, or the alert's expression in Grafana Explore.

**Control what interrupts you.** Snooze an alert locally or silence it upstream on Alertmanager and Grafana Alerting. Quiet hours pause notifications while counts stay current. Leave a noisy source out of the menu bar count, or count only its critical alerts.

**Route alerts to your workflows.** Match firing and resolved alerts, preview the payload, and send CloudEvents to an HTTPS webhook. Start in Dry Run and choose manual approval or automatic delivery when ready. [Routing setup](docs/USAGE.md#route-alerts-to-webhooks)

![Velto’s Settings window showing the check interval, menu bar options and notification preferences](Branding/README/screen-settings.png)

**Keep status in your workflow.** Run `velto alerts` in your terminal or add a status line to Starship, xbar or SwiftBar. They read Velto’s local cache without polling your servers. Use `velto` to manage sources, snoozes, silences, and settings. Add a GitHub Actions or GitLab source to hear when your default branch breaks.

**Watch your own metrics.** Pin a PromQL query to a Prometheus or Grafana Mimir source and set thresholds for the values you care about. Add direct probes for services outside your monitoring stack. Add **This Mac** to keep an eye on CPU, memory pressure, disk, heat and battery. Add **Docker** to hear when a container turns unhealthy or crashes. Add a **Command** source to count anything a script prints, such as a ticket queue.

![Velto Sources showing two firing alerts on Production (Prometheus) and one on Homelab (Grafana Mimir)](Branding/README/screen-sources.png)

### Get Velto

The first GitHub release will provide a universal Mac ZIP and enable the [Homebrew](https://brew.sh) cask. Once it’s published, install the app and CLI together with:

```sh
brew tap varell-co/velto https://github.com/Varell-co/Velto
brew trust --cask varell-co/velto/velto
brew install --cask varell-co/velto/velto
```

Update with `brew upgrade --cask varell-co/velto/velto`, or download the ZIP from [Releases](https://github.com/Varell-co/Velto/releases), extract it, and open `Velto.app`. Open **Sources** and choose **Add Source** to connect your first endpoint. You can [build from source](docs/DEVELOPMENT.md) today.

> [!IMPORTANT]
> **Unnotarized builds.** Velto uses an ad-hoc signature, so Gatekeeper may block the ZIP download. Open it only if you trust the source. See [Apple’s instructions for opening an unnotarized app](https://support.apple.com/en-us/102445).

Velto polls the endpoints you configure, caches alert data on your Mac, and stores source tokens and passwords in macOS Keychain. See the [supported endpoints and authentication options](docs/USAGE.md#sources).

To uninstall, run `velto claude disconnect` first if Velto sits in Claude Code's status line, then `brew uninstall --cask velto`. `brew uninstall --zap --cask velto` also disconnects, deletes the stored tokens and passwords, and removes Velto's settings and data.

Moving from Pulse? Velto imports your sources, including Mimir Alertmanager and command sources. Review the import notes in Settings before enabling sources that run a command. [Import details](docs/USAGE.md)

<p align="center">
  <a href="docs/USAGE.md">Usage &amp; troubleshooting</a> &nbsp; · &nbsp;
  <a href="docs/DEVELOPMENT.md">Development</a> &nbsp; · &nbsp;
  <a href="LICENSE">MIT license</a>
</p>

<p align="center"><sub>A <a href="https://varell.co">Varell</a> product.</sub></p>
