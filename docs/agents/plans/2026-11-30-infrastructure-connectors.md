---
date: 2026-11-30T09:40:31+00:00
git_commit: 9ac63a1094771b85fcfc98dfdc3b12e64379b0ec
branch: main
topic: "Infrastructure connectors: Kubernetes, Home Assistant, Proxmox, TrueNAS, UniFi"
tags: [plan, integrations, kubernetes, home-assistant, proxmox, truenas, unifi]
status: draft
---

# PLAN: Infrastructure connectors

Add five source kinds for homelab and infrastructure monitoring, in a new **Infrastructure** group of the source picker. A Raycast extension was discussed and deferred.

## Acceptance Criteria

- The source picker has an **Infrastructure** group containing Kubernetes, Home Assistant, Proxmox VE, TrueNAS and UniFi.
- Every new kind has a parser with tests, an editor section where it needs settings, key help where it uses a key, and a `docs/USAGE.md` section.
- **Kubernetes** (via `kubectl` in the login shell, optional context and namespace) alerts on: pods in `CrashLoopBackOff`, `ImagePullBackOff`, `ErrImagePull`, `CreateContainerConfigError` (critical); pods `Pending` for more than 10 minutes (warning); nodes whose `Ready` condition is not `True` (critical); deployments with `unavailableReplicas > 0` (warning). It is suggested when `kubectl config current-context` succeeds.
- **Home Assistant** (`/api/states`, long-lived token as bearer) alerts on `binary_sensor` entities that are `on` with device class `smoke`, `gas`, `carbon_monoxide`, `moisture`, `safety` (critical) or `problem`, `tamper` (warning).
- **Proxmox VE** (`/api2/json`, header `Authorization: PVEAPIToken=<user@realm!id=secret>`) alerts on offline nodes (critical), storage used at 90% or more (warning) and 95% or more (critical), and tasks that ended with a non-`OK` status in the last 24 hours (warning).
- **TrueNAS** (JSON-RPC 2.0 over WebSocket at `/api/current`, API key) alerts on every non-dismissed entry from `alert.list`, mapped by level. It requires TrueNAS 25.04 or later. Older versions get the error "Needs TrueNAS 25.04 or later".
- **UniFi** (Network Integration API at `/proxy/network/integration/v1`, header `X-API-KEY`) alerts on devices in state `OFFLINE` (critical) or `CONNECTION_INTERRUPTED` / `ISOLATED` / `U5G_INCORRECT_TOPOLOGY` (warning), across all sites. Transitional states (`PENDING_ADOPTION`, `UPDATING`, `GETTING_READY`, `ADOPTING`, `DELETING`) and unknown states are ignored.
- Self-signed TLS on Proxmox, TrueNAS and UniFi works with the existing "Skip TLS verification" toggle.

## Technical Key Decisions and Tradeoffs

1. **New `IntegrationGroup.infrastructure`** placed between `incidents` and `ci`.
   - Why: none of these fit Alerting, Uptime or Local, and grouping them keeps the picker scannable.
   - Impact: one enum case and label; `kinds` order follows `SourceKind.allCases`.
2. **New `SourceKind` cases appended at the end:** `kubernetes, homeAssistant, proxmox, truenas, unifi`.
   - Why: raw values are stored in `config.json` (`Model.swift:4`).
3. **Kubernetes through `kubectl`, not the API server directly.**
   - Why: kubeconfig auth (exec plugins, OIDC, cloud CLIs) is solved by `kubectl`; this mirrors `Docker.swift`.
   - Impact: new `Source.kubeContext` and `Source.kubeNamespace` strings, validated like `Docker.validContext` because they go into a shell command.
4. **TrueNAS over WebSocket JSON-RPC, not REST.**
   - Why: REST is deprecated since 25.04, raises a daily alert since 25.10.1, and is removed in 26 or 27 (docs disagree).
   - Impact: TrueNAS fetches through `URLSessionWebSocketTask`: `auth.login_ex` with `{"mechanism":"API_KEY_PLAIN","username":<username>,"api_key":<key>}`, then `alert.list`. The source needs the key's username (editor field, default `truenas_admin`). `Fetcher` gains an internal `session(for:)` so the WebSocket reuses the same timeouts and `TrustAllDelegate`.
5. **UniFi uses only the official Integration API.**
   - Why: API keys only work there; the classic `/api/s/...` API needs a cookie login.
   - Impact: needs UniFi Network 9.x+. `normalize` strips pasted paths to the console origin. A standalone Network server without UniFi OS is out of scope.
6. **Fixed thresholds for Proxmox storage and Kubernetes pending time.**
   - Why: keeps the editor small; This Mac-style thresholds can come later if asked for.
7. **No new tests against live services.** Parsers are tested on recorded JSON fixtures; the Proxmox auth header, URL building and TrueNAS message sequencing are unit tested.

## Current State

```
SourceKind (Model.swift:5)        15 kinds, raw values persisted
IntegrationGroup                  alerting | uptime | incidents | ci | local   (Integration.swift:51)
SourceKind.integration switch     Integration.swift:86
HTTP connector pattern            Healthchecks.swift: endpoint + authorize + Fetcher.send + static parse
Shell connector pattern           Docker.swift: Shell.run(loginShell) + validContext + static parse + suggestion()
Editor per-kind sections          SourceEditor.swift:99 (Docker), :152 (Prometheus/Mimir)
Fetcher                           Fetch.swift:239 send / :246 exchange, TrustAllDelegate private (:274)
Tests                             Tests/VeltoTests (after local-polish plan) or Checks/main.swift
```

## Desired End State

```
Add Source picker
  Alerting        Prometheus · Grafana Mimir · Grafana Alerting · Alertmanager · Grafana Loki
  Uptime          Uptime Kuma · Gatus · Healthchecks.io · Status page · Probes
  Incidents       PagerDuty
  Infrastructure  Kubernetes · Home Assistant · Proxmox VE · TrueNAS · UniFi      <- new
  CI              GitHub Actions · GitLab
  Local           This Mac · Docker
```

Editor sections:

```
Kubernetes
┌ Kubernetes ─────────────────────────────────────────┐
│ Context     [ optional, e.g. homelab            ]   │
│ Namespace   [ optional, all namespaces          ]   │
└ Runs `kubectl get` in your login shell. ───────────┘

TrueNAS
┌ Authentication ─────────────────────────────────────┐
│ Method      API key                                 │
│ Username    [ truenas_admin                     ]   │
│ API key     [ •••••••••••                       ]   │
│             Get a key ↗  Settings → API Keys        │
└─────────────────────────────────────────────────────┘
```

Menu example:

```
homelab-k8s       2 firing
  ● CrashLoopBackOff    media/jellyfin-7f9c…    12m
  ▲ Deployment 1/2      monitoring/grafana      3m
Proxmox           1 firing
  ▲ Storage 92%         pve1/local-zfs
```

## Abstractions and Code Reuse

- `Sources/VeltoCore/Model.swift`
  - `SourceKind` - five new cases and labels
  - `Source` - `kubeContext`, `kubeNamespace` (optional on disk, default `""`)
- `Sources/VeltoCore/Integrations/Integration.swift`
  - `IntegrationGroup.infrastructure` - new case and label
  - `SourceKind.integration` - five new arms
- `Sources/VeltoCore/Fetch.swift`
  - `Fetcher.session(for:)` - extracted from `exchange`, internal, reused by TrueNAS
- `Sources/VeltoCore/Integrations/Kubernetes.swift` - new, shell pattern from `Docker.swift`
- `Sources/VeltoCore/Integrations/HomeAssistant.swift` - new, HTTP pattern
- `Sources/VeltoCore/Integrations/Proxmox.swift` - new, HTTP pattern, custom `authorize`
- `Sources/VeltoCore/Integrations/TrueNAS.swift` - new, WebSocket JSON-RPC
- `Sources/VeltoCore/Integrations/UniFi.swift` - new, HTTP pattern, paged
- `Sources/VeltoApp/SourceEditor.swift` - Kubernetes section; TrueNAS username field in Authentication
- `Tests/VeltoTests/InfrastructureTests.swift` - parsers and helpers for all five

Every parser is a `static func parse(...)` returning `[Alert]` with ids prefixed by kind (`k8s:`, `ha:`, `pve:`, `tn:`, `unifi:`) and sorted by `AlertParser.order`, as in `Healthchecks.swift`.

## Logging & Observability

No new log files. Errors follow existing `FetchError` messages, shown in the menu and in `velto doctor`:

```
  ✗ homelab-k8s · Kubernetes
      kubectl failed (exit 1): error: context "homelab" does not exist
  ✗ nas · TrueNAS · https://nas.lan
      Needs TrueNAS 25.04 or later
```

## Implementation

### Phase 1: Infrastructure group and Kubernetes

Dependencies: local-polish plan Phase 1 (test target). If that plan isn't done yet, put the tests in `Checks/main.swift` with the same cases.

**Tasks**:
- [ ] `Integration.swift`: add `IntegrationGroup.infrastructure` (label "Infrastructure") between `incidents` and `ci`
- [ ] `Model.swift`: add `SourceKind.kubernetes` (label "Kubernetes"); add `Source.kubeContext` and `Source.kubeNamespace` to the struct, `init`, and `init(from:)`
- [ ] `Kubernetes.swift`: `group .infrastructure`, `needsURL false`, `authMethods []`, `isComplete` validates both fields with `^[A-Za-z0-9._:@/-]*$`
- [ ] `Kubernetes.swift` `fetch`: locate `kubectl` like `Docker.locate`, run `kubectl [--context C] get pods [-n NS | -A] -o json`, `get nodes -o json` and `get deployments [-n NS | -A] -o json`, 15 s timeout each. A failed nodes call (RBAC) is skipped, not fatal
- [ ] `Kubernetes.parsePods(_:now:)`: waiting reasons above -> critical; `Pending` with `creationTimestamp` older than 10 min -> warning; target `namespace/pod`
- [ ] `Kubernetes.parseNodes(_:)`: `Ready` not `True` -> critical, target node name
- [ ] `Kubernetes.parseDeployments(_:)`: `status.unavailableReplicas > 0` -> warning, name `Deployment ready/desired`
- [ ] `Kubernetes.suggestion()`: when `kubectl config current-context` succeeds within 3 s, suggest a source named `Kubernetes · <context>` with that context
- [ ] `SourceEditor.swift`: Kubernetes section (mockup above), modeled on the Docker section at `:99`
- [ ] Register in `SourceKind.integration`
- [ ] `docs/USAGE.md`: Kubernetes section (what alerts, RBAC needed: `get` on pods, nodes, deployments)
- [ ] Tests with fixture JSON: each waiting reason, pending under and over 10 min, node not ready, deployment unavailable, invalid context rejected, group contains the kind

**Automated Verification**:
- [ ] `swift build` and `swift test` pass
- [ ] Test: `IntegrationGroup.infrastructure.kinds == [.kubernetes]`

**Manual Verification**:
- [ ] With a kube context present, Add Source shows the Kubernetes suggestion, and adding it shows `Connected` in the editor
- [ ] A pod forced into `ImagePullBackOff` (`kubectl run x --image=does-not-exist`) appears as a critical alert within one refresh

### Phase 2: Home Assistant

Dependencies: Phase 1

**Tasks**:
- [ ] `Model.swift`: add `SourceKind.homeAssistant` (label "Home Assistant")
- [ ] `HomeAssistant.swift`: `group .infrastructure`, `urlPrompt "http://homeassistant.local:8123"`, `authMethods [.apiKey]` (default bearer authorize), endpoint `<base>/api/states`
- [ ] `normalize`: `URLText.origin` (dashboard URLs paste with paths)
- [ ] `keyHelp`: `<base>/profile/security`, "Long-lived access tokens → Create token"
- [ ] `HomeAssistant.parse(_:)`: device classes as in the acceptance criteria; name `attributes.friendly_name ?? entity_id`, target `entity_id`, `activeAt` from `last_changed`
- [ ] Register in `SourceKind.integration`
- [ ] `docs/USAGE.md`: Home Assistant section
- [ ] Tests: each device class, `off` ignored, other domains ignored, missing `friendly_name`

**Automated Verification**:
- [ ] `swift build` and `swift test` pass

**Manual Verification**:
- [ ] Against a real instance, a test `binary_sensor` with `device_class: problem` toggled on appears as a warning

### Phase 3: Proxmox VE

Dependencies: Phase 1

**Tasks**:
- [ ] `Model.swift`: add `SourceKind.proxmox` (label "Proxmox VE")
- [ ] `Proxmox.swift`: `group .infrastructure`, `urlPrompt "https://pve.lan:8006"`, `authMethods [.apiKey]`, `authorize` sets `Authorization: PVEAPIToken=<key>`
- [ ] `normalize`: `URLText.origin`
- [ ] `keyHelp`: `<base>/`, "Datacenter → Permissions → API Tokens. Paste `user@realm!tokenid=secret`. Role `PVEAuditor` is enough."
- [ ] `fetch`: `GET /api2/json/cluster/resources` and `GET /api2/json/cluster/tasks`; a failed tasks call is skipped
- [ ] `Proxmox.parseResources(_:)`: `type == node` with `status != online` -> critical; `type == storage` with `disk/maxdisk >= 0.90` warning, `>= 0.95` critical, target `node/storage`
- [ ] `Proxmox.parseTasks(_:now:)`: `endtime` within 24 h and `status` present and not `OK` -> warning, name `<type> failed`, summary = status, target `node` + `id` when present
- [ ] Register in `SourceKind.integration`
- [ ] `docs/USAGE.md`: Proxmox section incl. the token format and Skip TLS note
- [ ] Tests: header value, node offline, storage at 89/90/95 %, task OK vs error vs older than 24 h, running task (no `endtime`) ignored

**Automated Verification**:
- [ ] `swift build` and `swift test` pass

**Manual Verification**:
- [ ] Against a real PVE host with a `PVEAuditor` token and Skip TLS on, the editor shows `Connected`

### Phase 4: TrueNAS

Dependencies: Phase 1

**Tasks**:
- [ ] `Model.swift`: add `SourceKind.truenas` (label "TrueNAS")
- [ ] `Fetch.swift`: extract `static func session(for source: Source) -> URLSession` from `exchange` (same config and delegate); `exchange` uses it
- [ ] `TrueNAS.swift`: `group .infrastructure`, `urlPrompt "https://truenas.lan"`, `authMethods [.apiKey]`, endpoint `wss://<host>/api/current` (`ws://` for an `http` base)
- [ ] `TrueNAS.fetch`: open a `URLSessionWebSocketTask`, send `auth.login_ex` (id 1), require `response_type == "SUCCESS"`, send `alert.list` (id 2), read until the matching id, close. 10 s overall timeout. A handshake failure (404) -> `FetchError.unavailable("Needs TrueNAS 25.04 or later")`; an auth failure -> `FetchError.http(401)`
- [ ] `TrueNAS.request(id:method:params:)` and `parseResponse(_:id:)`: JSON-RPC helpers, JSON-RPC `error` mapped to `FetchError.unavailable(message)`
- [ ] `TrueNAS.parseAlerts(_:)`: skip `dismissed`; `CRITICAL`, `ALERT`, `EMERGENCY` -> critical; `ERROR`, `WARNING` -> warning; `NOTICE`, `INFO` -> info; name `klass`, summary `formatted`, `activeAt` from `datetime.$date` (ms)
- [ ] `SourceEditor.swift`: Username field in Authentication for TrueNAS, stored in `Source.username`, default `truenas_admin` when empty
- [ ] `keyHelp`: `<base>/ui/apikeys`, "Settings → API Keys → Add. Use the key's user."
- [ ] Register in `SourceKind.integration`
- [ ] `docs/USAGE.md`: TrueNAS section, 25.04+ requirement
- [ ] Tests: login request JSON shape, success and failure responses, JSON-RPC error, each level, dismissed skipped, URL scheme mapping

**Automated Verification**:
- [ ] `swift build` and `swift test` pass

**Manual Verification**:
- [ ] Against TrueNAS 25.04+ with Skip TLS on, the editor shows `Connected` and lists any active alerts
- [ ] A wrong key shows an authentication error, not a crash or hang

### Phase 5: UniFi

Dependencies: Phase 1

**Tasks**:
- [ ] `Model.swift`: add `SourceKind.unifi` (label "UniFi")
- [ ] `UniFi.swift`: `group .infrastructure`, `urlPrompt "https://192.168.1.1"`, `authMethods [.apiKey]`, `authorize` sets `X-API-KEY`, base `<origin>/proxy/network/integration/v1`
- [ ] `normalize`: `URLText.origin`
- [ ] `keyHelp`: `<base>/network/default/settings/control-plane/integrations`, "Settings → Control Plane → Integrations → Create API key"
- [ ] `fetch`: `GET /sites?limit=200`, then per site `GET /sites/{id}/devices?offset=N&limit=200` until `offset + count >= totalCount`
- [ ] `UniFi.parseSites(_:)`, `UniFi.parseDevices(_:site:)`: states as in the acceptance criteria; name = device name or model, target = site name when more than one site, else IP
- [ ] Register in `SourceKind.integration`
- [ ] `docs/USAGE.md`: UniFi section, UniFi Network 9.x+ requirement
- [ ] Tests: paging stops at `totalCount`, each mapped state, unknown state ignored, single vs multi-site target

**Automated Verification**:
- [ ] `swift build` and `swift test` pass

**Manual Verification**:
- [ ] Against a UniFi console with an API key and Skip TLS on, the editor shows `Connected`; unplugging an AP shows it as critical within one refresh

## Implementation Notes

## References

- UniFi device states (official): https://developer.ui.com/network/v9.3.43/getdevicedetails
- UniFi devices list envelope (`count`, `limit`, `offset`, `totalCount`): https://developer.ui.com/network/v10.6.106/getadopteddeviceoverviewpage

- TrueNAS deprecations: https://www.truenas.com/docs/scale/26/gettingstarted/deprecations/
- TrueNAS API reference: https://www.truenas.com/docs/scale/api/
- UniFi Network API reference (community): https://github.com/gigabrit/unifi-network-api-reference/blob/main/unifi-network-api.md
- Proxmox VE API: https://pve.proxmox.com/pve-docs/api-viewer/
- Home Assistant REST API: https://developers.home-assistant.io/docs/api/rest/
- Pattern sources: `Sources/VeltoCore/Integrations/Docker.swift`, `Healthchecks.swift`
