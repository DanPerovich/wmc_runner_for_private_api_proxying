# WireMock Runner — Private API Proxy on Docker

Route traffic between simulated mock responses and a live private upstream API using [WireMock Runner](https://docs.wiremock.io/runner/serve) on Docker Compose.

## Overview

This project lets a single set of mock endpoints serve either a **stubbed response** or a **transparent proxy** to a live private backend, decided per-request by a signal you choose (a header, query parameter, cookie, path prefix, or request body value).

Consumers always point at the Runner. When the routing signal is present the interceptor stub wins and the mock responds. When the signal is absent the request falls through to a low-priority catch-all proxy stub that forwards the call to the real upstream — even if that upstream is only reachable from the Docker host.

The stack uses three Docker Compose services that share a single `.wiremock` bind mount:

| Service | Role |
|---|---|
| `init-pull` | Bootstraps or refreshes the `.wiremock` directory on startup |
| `runner` | Serves mock/proxy traffic in WireMock Runner serve mode |
| `sync` | Periodically re-pulls stub definitions from WireMock Cloud |

## Project Layout

```
.
├── compose.yaml
├── Dockerfile.cli
├── .env.example
├── .wiremock/
│   └── wiremock.yaml        # service IDs, pinned ports, originals
└── scripts/
    ├── init-pull.sh          # bootstrap or refresh the mount
    └── sync.sh               # continuous refresh loop
```

## Prerequisites

- [Docker](https://docs.docker.com/get-docker/) with Compose v2
- A [WireMock Cloud](https://app.wiremock.cloud) account and API token
- Your private upstream must be reachable from the Docker host (DNS, routing, firewall)

## Quick Start

### 1. Configure your environment

```bash
cp .env.example .env
```

Open `.env` and fill in your values:

```ini
# API token from https://app.wiremock.cloud/account/security
WMC_API_TOKEN=<your-token>

# Space-separated mock API IDs (only needed for the very first run)
# Get the ID from the console URL: https://app.wiremock.cloud/mock-apis/<ID>/stubs/...
MOCK_API_IDS=wg1d1 49wyy 3ewgy

SYNC_INTERVAL=300
WMC_RUN_REQUEST_LOG_LEVEL=minimal
JAVA_TOOL_OPTIONS=-XX:MaxRAMPercentage=75.0
RUNNER_IMAGE=wiremock/wiremock-runner:latest
```

> **Never commit `.env` to source control.** It contains your API token.

### 2. First run — bootstrap the mount

On the very first run, `init-pull` pulls each mock API listed in `MOCK_API_IDS` and writes `.wiremock/wiremock.yaml` with auto-assigned ports.

```bash
docker compose up init-pull
```

Open `.wiremock/wiremock.yaml` and **pin each `port` value** to a port inside the range published by the `runner` service (`8080–9079`). Commit the file. From this point on, ports never change.

### 3. Bring the full stack up

```bash
docker compose up -d
docker compose logs -f runner
```

Each mock API is served on its pinned static port. The admin endpoint is on port `9999`.

## How the Routing Works

WireMock evaluates stubs by priority (lower number = higher priority). This project uses two stub types per mock API:

**Catch-all proxy stub** (low priority, e.g. 100)
- Matches `ANY` method and any URL
- Forwards the request to `proxyBaseUrl` — your live private upstream

**Interceptor stubs** (high priority, e.g. 1–10)
- Match a specific routing signal in addition to the normal request criteria
- Return a stubbed response when the signal is present; otherwise fall through to the proxy

Example routing signals:

| Signal | Stub match |
|---|---|
| Header `X-Mock: true` | `"headers": { "X-Mock": { "equalTo": "true" } }` |
| Query param `?mock=true` | `"queryParameters": { "mock": { "equalTo": "true" } }` |
| Path prefix `/mock/...` | `"urlPathPattern": "/mock/.*"` |
| Cookie, body, form data | Any WireMock matcher |

> **Important:** Author both the catch-all proxy stub and all interceptor stubs in the WireMock Cloud mock API — not as local-only files. The sync process overwrites local stub content on every pull. Stubs in the Cloud survive every re-pull intact.

## Keeping Stubs in Sync

`scripts/sync.sh` runs in the `sync` sidecar. Every `SYNC_INTERVAL` seconds (default 300) it:

1. Pulls `--all` mock APIs (updates stub mappings, name, description; **never touches pinned ports**)
2. Validates `.wiremock/wiremock.yaml`
3. Briefly switches the Runner to `record-many` mode then back to `serve` mode to reload stubs

To trigger a manual sync without waiting for the interval:

```bash
docker compose restart sync
```

To use host cron or a CI job instead of the sidecar, drop the `sync` service from `compose.yaml` and call `scripts/sync.sh` directly — just make sure the bind mount is accessible.

## Port Strategy

The Runner publishes a block of host ports that must match the ports pinned in `.wiremock/wiremock.yaml`:

```yaml
# compose.yaml (runner service)
ports:
  - "8080-9079:8080-9079"   # mock API traffic — one port per service
  - "9999:9999"              # admin / mode-switch API
```

After the first `init-pull`, edit `wiremock.yaml` so each service's `port` falls within `8080–9079`, then commit. The `--all` pull used by both `init-pull` and `sync` never overwrites existing port values, so published and served ports can never drift.

## Tuning for Throughput

### Container resources and JVM heap

Edit the `deploy.resources` block in `compose.yaml`:

```yaml
deploy:
  resources:
    limits:
      cpus: "4.0"
      memory: 4G
```

`JAVA_TOOL_OPTIONS: -XX:MaxRAMPercentage=75.0` ties the heap to the container memory limit automatically.

### Reduce per-request overhead

- Keep `WMC_RUN_REQUEST_LOG_LEVEL=minimal`
- Leave `validation_mode: none` in `wiremock.yaml` unless runtime OpenAPI validation is needed

### Horizontal scale-out

Fixed host ports prevent `docker compose up --scale runner=N`. Instead:

- Put a reverse proxy (Traefik, nginx, HAProxy) in front of multiple Runner containers without published ports
- Or run multiple containers on distinct host port ranges and balance at the network layer
- Keep the bind mount read-only on replicas; use a single `sync` writer

In Kubernetes this maps cleanly to a `Deployment` + `Service`, the bind mount to a `PersistentVolumeClaim`, `init-pull` to an init container, and `sync` to a `CronJob`.

## Observability

The Runner can export OpenTelemetry signals. Set these environment variables on the `runner` service:

| Variable | Controls |
|---|---|
| `OTEL_TRACES_EXPORTER` | Distributed traces |
| `OTEL_METRICS_EXPORTER` | Runtime and request metrics |
| `OTEL_LOGS_EXPORTER` | Structured log export |

Supported values: `otlp`, `console`, `none`. All default to `none`.

Example — send logs via OTLP:

```ini
OTEL_LOGS_EXPORTER=otlp
OTEL_EXPORTER_OTLP_ENDPOINT=https://my-telemetry-service:8080
```

## Operational Checklist

- [ ] Catch-all proxy stub (priority 100, method `ANY`, `urlPattern .*`, `proxyBaseUrl` pointing to the private upstream) created in each Cloud mock API
- [ ] Interceptor stubs at higher priority, matching your chosen routing signal
- [ ] Routing stubs stored in WireMock Cloud (not local-only) so they survive re-pull
- [ ] `WMC_API_TOKEN` set in `.env`, not committed to source control
- [ ] `.wiremock/wiremock.yaml` committed with each port pinned to match the published container port range
- [ ] `originals.default` set in `wiremock.yaml` for every service (required for the sync runner cycle)
- [ ] `WMC_RUN_WATCH=true` set so the Runner reloads after each sync
- [ ] Docker host can reach the private upstream (DNS, routing, firewall)
- [ ] Resources, heap percentage, and replica/proxy strategy sized for your target requests per second

## Reference Documentation

- [Proxying and the proxy/intercept pattern](https://docs.wiremock.io/proxying)
- [Matching any URL](https://docs.wiremock.io/request-matching/url)
- [Advanced stubbing and matchers](https://docs.wiremock.io/advanced-stubbing)
- [Serve mode (Docker invocation)](https://docs.wiremock.io/runner/serve)
- [Runner environment variables](https://docs.wiremock.io/runner/environment-variables)
- [Running mock APIs locally (CLI in a container)](https://docs.wiremock.io/cli/local-playback)
- [Pulling and pushing mock APIs](https://docs.wiremock.io/cli/push-pull-mock-api)
- [wiremock.yaml reference](https://docs.wiremock.io/cli/wiremock-yaml-reference)
