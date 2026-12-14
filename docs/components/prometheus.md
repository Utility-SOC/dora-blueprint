# Prometheus

> **In one sentence:** The numbers about the platform: resource use, restarts and application health.

| | |
|---|---|
| **Category** | Observability and detection |
| **Tier** | core |
| **Pinned version** | chart 31.2.0 |
| **Where it lives** | [`apps/core/prometheus.yaml`](https://github.com/Utility-SOC/dora-blueprint/blob/main/apps/core/prometheus.yaml) |

## What it is, in plain English

**Prometheus** asks each component for its current numbers every minute or so and keeps the history. You query it with **PromQL**.

## Why it is here

Logs say what happened. Metrics say how much and how often: memory, restarts, and whether Argo CD thinks each application is healthy.

## How this repository uses it

- Deployed by `apps/core/prometheus.yaml`, with kube-state-metrics, seven days of history.
- Scrapes named targets only, matching its network policy.
- Two alert rules: an application unhealthy for 15 minutes, and a pod restarting repeatedly. They show in the Prometheus and Grafana interfaces; nothing is sent anywhere.
- node-exporter is off, so there are no host-level metrics.

## Controls and evidence

| Supports | How | Evidence |
|---|---|---|
| DORA Art. 10; NIST SI-4 | Continuous monitoring (proposed mapping) | Not yet generated: needs a live cluster |

## If it fails

Metric dashboards and these two alerts go blank. Log-based detection is unaffected.

## What we learned the hard way

Nothing yet: it has not run on a cluster.

## Official documentation

- [Prometheus documentation](https://prometheus.io/docs/introduction/overview/)
