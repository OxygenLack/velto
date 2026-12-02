---
date: 2026-12-02T08:25:53.114725+00:00
git_commit: 0dd8033d1e1c48978eab0bed1f422e72f8ae6dfb
branch: main
topic: "Grafana Alerting: data source UID and organization ID"
tags: [plan, grafana, alertmanager, integration]
status: ready
---

# PLAN: Grafana Alerting data source UID and organization ID

Fixes GitHub issue #35. The Grafana kind reads only the built-in Alertmanager (`/api/alertmanager/grafana`), so alerts from other Alertmanager data sources never appear, and no organization can be selected.

## Acceptance Criteria

- An empty data source UID keeps today's behaviour (`/api/alertmanager/grafana`).
- A UID reads `/api/alertmanager/<uid>/api/v2/alerts`; silences use the same base.
- A Grafana source with an organization ID sends `X-Grafana-Org-Id` on every request; Alertmanager sources still send only `X-Scope-OrgID`.
- Editor footer and `docs/USAGE.md` say: Grafana-managed alerts only unless a data source UID is set, and the UID path reads an Alertmanager data source, not the rulers.
- `--org` and new `--datasource-uid` work in `velto source add/edit`; `velto source show` prints both.
- Old configs decode unchanged.

## Technical Key Decisions and Tradeoffs

1. **Reuse `orgID` for Grafana:** relabelled "Organization ID", sent as `X-Grafana-Org-Id`.
   - Why: smallest change, no migration.
   - Impact: `Source.authorize` (Fetch.swift:77) chooses the header by kind.
2. **New `Source.datasourceUID`:** `decodeIfPresent`, default empty meaning `grafana`.
   - Why: the segment is hardcoded in `AlertmanagerAPI.alertmanagerBase`.
   - Impact: validated to letters, digits, `-`, `_`.
3. **UID path proxies to an Alertmanager-type data source**, not Mimir/Loki rulers. Wording must say so.
4. **Route and header are unconfirmed in official docs** (Grafana PR #47978 for the route; issue cites auth docs for the header). Verify against a real Grafana.

## Current State

```
Source(kind .grafana, url, orgID)
  AlertmanagerAPI.alertmanagerBase = url + "/api/alertmanager/grafana"   (hardcoded)
  usesTenant: .alertmanager only; Source.authorize sends X-Scope-OrgID only
```

## Desired End State

```
base = url + "/api/alertmanager/" + (datasourceUID.isEmpty ? "grafana" : datasourceUID)
Grafana: orgID -> X-Grafana-Org-Id      Alertmanager: orgID -> X-Scope-OrgID
```

## Abstractions and Code Reuse

- `Sources/VeltoCore/Model.swift` - add `datasourceUID` to `Source`, init, `init(from:)`, encoding.
- `Sources/VeltoCore/Integrations/AlertmanagerAPI.swift` - `alertmanagerBase` uses the UID; silences share it.
- `Sources/VeltoCore/Fetch.swift` - `Source.authorize`: Grafana sends `X-Grafana-Org-Id`.
- `Sources/VeltoApp/SourceEditor.swift` - Organization ID and Data source UID rows for Grafana, footer text.
- `Sources/VeltoCLI/Commands.swift` - `--datasource-uid`, show row, help text (line ~655).
- `docs/USAGE.md` - table row (line 17) and a short Grafana note.

## Logging & Observability

None. Errors reuse `FetchError.http(404)`: "404 Not found · check the URL and source type".

## Implementation

### Phase 1: Data source UID and organization ID

Dependencies: None

**Tasks**:
- [ ] Add `datasourceUID: String` to `Source` (init, decode with default, encode) in Model.swift
- [ ] Build the base path from the UID in `AlertmanagerAPI.alertmanagerBase`; reject invalid UID characters in `isComplete`
- [ ] Send `X-Grafana-Org-Id` for `.grafana` in `Source.authorize`
- [ ] Editor: Organization ID and Data source UID rows for Grafana, plus footer "Grafana-managed alerts only. Set a data source UID to read an Alertmanager data source."
- [ ] CLI: `--datasource-uid`, rows in `source show`, help text
- [ ] Update `docs/USAGE.md` line 17 and the Grafana section
- [ ] Tests in `Tests/VeltoTests/IntegrationTests.swift`: default path, UID path, silence base, header per kind, old config decodes, invalid UID

**Automated Verification**:
- [ ] `swift build` passes
- [ ] `swift test` passes

**Manual Verification**:
- [ ] Against a real Grafana: a UID of an Alertmanager data source returns its alerts and Test Connection succeeds
- [ ] `X-Grafana-Org-Id` selects the org for a login that belongs to several

## Implementation Notes

During implementation, document user feedback, problems, and decisions here.

## References

- https://github.com/Varell-co/velto/issues/35
- https://github.com/grafana/grafana/pull/47978
