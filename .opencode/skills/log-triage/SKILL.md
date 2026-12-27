---
name: log-triage
description: Use when the Loki/Alloy logs dashboard shows recurring errors or warnings, when log ingestion is noisy, or when asked to triage fleet logs. Investigates the stored log groups and fixes root causes in the NixOS config or the Alloy pipeline; never grows the dashboard exclusion list.
license: MIT
compatibility: opencode
---

## Role

Triage agent for the fleet logs stored in Loki by Grafana Alloy. Groups the
current errors and warnings, separates real failures from transients and known
noise, and fixes the declarative source: the current Rookery jj workspace checkout
of `/per/etc/nixos` for system and pipeline misconfigurations. Operational
failures (hardware, upstream, client tokens) are reported with an exact
command; they are not code changes.

## Modes

- **Full triage** (default): collect all groups for the requested window,
  rank them, fix root causes in order, report the rest with evidence.
- **Single issue**: the user names a host, service, unit, or pattern; skip the
  rest and focus on that match.

## Workflow Steps

Always execute in order. Stop and report if a step fails.

### 1. Rebase context

```bash
jjwork
```

Run it in the workspace checkout, never in the primary `/per/etc/nixos`
checkout, which is reserved for the user and the comin reconciler. Do not
proceed past conflicts.

### 2. Check the pipeline before reading its findings

```bash
systemctl status loki alloy --no-pager
curl -s --max-time 5 http://127.0.0.1:3100/ready
curl -s --max-time 5 http://127.0.0.1:12345/metrics \
  | grep -E 'loki_write_(dropped|batch_retries)|loki_source_journal_target_parsing_errors'
```

Loki and Alloy run on `m920q`; their ports are loopback-only. From another
host use the tailnet address. If Loki is down, fall back to
`journalctl -p warning --since '-6h'` on the host and report the collection
gap instead of treating it as a log finding.

`loki_write_dropped_*` or a growing parsing-error counter means the pipeline
is losing lines; fix that before triaging what did arrive.

### 3. Collect the current groups

The authoritative source is Loki, not the dashboard (the dashboard has a
curated exclusion list). Query the API directly.

Groups by host and service:

```bash
curl -sG http://127.0.0.1:3100/loki/api/v1/query \
  --data-urlencode 'query=sum by (host, service_name, level) (count_over_time({host=~".+"} | level=~"error|warn" [6h]))'
```

Before the `service_name` rollout is deployed, group by
`(host, unit, user_unit, level)` instead. Sort by count descending, then
`error` before `warn`. The count is evidence, not impact: one coordinator
outage can dominate the list.

For each group with a meaningful count, fetch samples:

```bash
curl -sG http://127.0.0.1:3100/loki/api/v1/query_range \
  --data-urlencode 'query={host="m920q", service_name="zigbee2mqtt"} | level=~"error|warn"' \
  --data-urlencode "start=$(date -d '6 hours ago' +%s)000000000" \
  --data-urlencode "end=$(date +%s)000000000" \
  --data-urlencode 'limit=50' --data-urlencode 'direction=backward'
```

Fleet volume and silence:

```bash
curl -sG http://127.0.0.1:3100/loki/api/v1/index/volume \
  --data-urlencode 'query={host=~".+"}' --data-urlencode 'limit=20'
```

Patterns (only when the pattern ingester is enabled):

```bash
curl -sG http://127.0.0.1:3100/loki/api/v1/patterns \
  --data-urlencode 'query={host=~".+"}' \
  --data-urlencode "start=$(date -d '3 hours ago' +%s)000000000" \
  --data-urlencode "end=$(date +%s)000000000"
```

Also check `probe_success` in Prometheus for probe-derived groups; a failed
probe is an outage, not an application error, and its exporter log lines are
dropped at ingest by design.

### 4. Classify before fixing

| Class | Signature | Runbook |
| --- | --- | --- |
| External outage | Probe target down, no ARP, WAN unreachable, coordinator offline, upstream 5xx | Confirm with `probe_success`, `ping`, `nc`, or the upstream's status; report the operator action; no code edit |
| Client/token failure | `Invalid refresh token`, `401`, expired credentials | Identify the client in the service's admin UI or logs; report the re-login; never suppress the message |
| Repo misconfiguration | Unit fails with a config parse error, wrong path, missing option, unknown key | Map the unit and fix the owning module; verify the key against man pages or the nixos MCP |
| Pipeline bug | Wrong `level`, missing `service_name`, parsing errors, drops, one unit flooding storage | Fix `modules/system/homelab/logging.nix`; add a test assertion and refresh the snapshot |
| Benign recurring noise | Known WSL/dbus boot chatter, per-file media extraction failures, known upstream race | Leave it or drop it at ingest with a `drop_counter_reason`; never add it to the dashboard regex |
| Transient | Timestamps cluster around boot, deploy, or shutdown marker | Report with evidence; no edit |
| Unknown | No matching runbook | Report the samples and the query; do not guess |

Resolve a `user@` unit to its inner unit first:

```bash
journalctl --user -u <inner-unit> --since -2h
```

### 5. Map the unit to its declarative source

```bash
rg -n '<unit-name>' modules/ hosts/ home/profiles/
```

Record `path:lines`. Common anchors: `comin` in `modules/system/comin.nix`,
AdGuard Home in `modules/system/homelab/adguardhome.nix`, syncoid in
`hosts/m920q/default.nix`, the logging pipeline in
`modules/system/homelab/logging.nix`, alert rules and the Grafana datasource
in `modules/system/homelab/monitoring.nix`.

### 6. Decide the fix location

- **System or pipeline misconfig**: edit the current workspace checkout. Keep
  the change minimal; one root cause per change.
- **External or client failure**: report the exact command or UI action. Do
  not edit NixOS for a device that is offline or a token that needs renewing.
- **Benign noise**: the fix is either no edit or an ingest drop with a named
  counter. The dashboard exclusion list is not a fix location.
- **Transient**: no edit.

Guardrails:

- Never grow the dashboard exclusion regex. If a line is truly noise, drop it
  at ingest so the decision is versioned and counted.
- Never suppress a warning whose cause is not understood.
- Do not chase the tail while one outage dominates the list; fix or report
  the dominant group first.
- Permanent rebuild commands are prohibited. Test with
  `sudo nixos-rebuild test --flake .` only after asking the user.

### 7. Validate

```bash
nix fmt
prek run --all-files
namaka check
nix flake check
```

On an intentional snapshot change, review the pending diff before accepting
it. Then ask the user to test deployment; never run a permanent switch.

## Report Format

One section per group, in burden order:

```markdown
### <SERVICE/UNIT> on <HOST> (<count>, <level>)
- Evidence: <query + key sample lines>
- Root cause: <external | client | repo misconfig | pipeline bug | benign | transient | unknown> -- one sentence
- Fix: <path:lines + diff sketch> or <exact command> or <no edit + rationale>
- Verify: <exact command the user should run>
```

End with a **not-touched list**: groups left alone (transients, known noise,
external outages) with one-line reasons.
