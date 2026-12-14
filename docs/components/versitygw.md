# Versity S3 Gateway

> **In one sentence:** An in-cluster service that offers the Amazon S3 API over an ordinary volume, to hold the backups.

| | |
|---|---|
| **Category** | Backup and storage |
| **Tier** | core |
| **Pinned version** | v1.12.0, by digest |
| **Where it lives** | [`apps/core/versitygw.yaml`](https://github.com/Utility-SOC/dora-blueprint/blob/main/apps/core/versitygw.yaml), [`infrastructure/versitygw/`](https://github.com/Utility-SOC/dora-blueprint/tree/main/infrastructure/versitygw) |

## What it is, in plain English

**Object storage** keeps files as named blobs behind an HTTP API, popularised by Amazon S3. The gateway provides that API and stores each object as a file on a volume.

## Why it is here

Velero needs an S3 target that works without a cloud account. It replaced MinIO, whose repository is archived and whose images were removed from Docker Hub.

## How this repository uses it

- One replica in the `velero` namespace, non-root, read-only root filesystem, root key pair from SOPS.
- Only Velero's pods can reach it (network policy).

## Controls and evidence

| Supports | How | Evidence |
|---|---|---|
| DORA Art. 12; ISO A.8.13; NIST CP-9 | Backup storage target | Backup and restore smoke test in the `e2e` workflow. Older drill samples were measured with MinIO. |

## If it fails

Backups cannot be written or read, and restores fail.

## Limits and honest caveats

- Durability is that of the single volume underneath. A copy off the cluster is still needed.
- No object lock configured, so backups are not immutable.
- No web console and no single sign-on, which the MinIO setup had.

## Official documentation

- [versitygw](https://github.com/versity/versitygw)

## Related pages

- [Velero](velero.md)
