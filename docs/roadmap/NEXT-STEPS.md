# Next steps: from one-person lab to team reference architecture

Ordered. Each block depends on the one above it. Task-level detail for much of this is in the
[roadmap](README.md).

## 1. Make it run somewhere that is not the author's LAN
- [x] Replace the hard-coded `192.168.1.106` and `Utility-SOC` values with one settings file
      (`platform.env`, `make configure`, `make init`).
- [x] Every stand-up generates its own age key, CA and tokens.
- [x] Cloud lab for AWS, Azure and GCP (validated only; never applied).
- [ ] Replace the MinIO image, which can no longer be pulled.
- [ ] Make the canary image package public, or have each instance build its own.
- [ ] Install the platform, not just an empty cluster, on the managed clouds.
- [ ] `e2e` workflow green. So far `core` on 4 CPU/16 GB: 15 of 19 applications, about 6 GB used.
- [ ] Record needs for the `full` tier.

## 2. Prove what is already claimed
- [ ] Run all five drills; regenerate evidence.
- [ ] Confirm sync waves wait, Prometheus targets are up, and each network policy still allows what it should.
- [ ] Check the DORA reporting deadlines against the Official Journal.

## 3. Make it reusable
- [ ] Split into `modules/` (one folder per capability: values, policy, network policy, docs) and
      `environments/` (only what differs). Use Kustomize overlays or an ApplicationSet.
- [ ] Opinionated OpenTofu modules with secure defaults, inputs documented, and their own tests.
- [ ] A "new tenant" template: namespace, default deny, quotas, RBAC, backup schedule.
- [ ] Versioned releases with upgrade notes; Renovate or Dependabot for charts and images.

## 4. Harden
- [x] Triage Semgrep findings and make it blocking.
- [ ] Same for the repository-wide Trivy misconfiguration scan.
- [ ] Restrict Kyverno egress to the registry and Sigstore hosts (today: anything on 443).
- [ ] Exercise the rerun guard on a real cluster; extend it to `cloud.sh`.
- [ ] Explain or fix the `kyverno` application showing OutOfSync.
- [ ] Images by digest only, from an allow-listed set of registries; signatures required.
- [ ] Argo CD: narrow the AppProject, verify commit signatures, replace the upstream install with a pinned, vendored one.
- [ ] Service identity between workloads (Cilium mutual authentication); default deny in every namespace.
- [ ] Tetragon from observing to blocking for unexpected processes.
- [ ] Certificate and secret expiry alerts.

## 5. Monitor and scan
- [ ] Alert delivery (Alertmanager), dashboards, node-exporter with a written exception.
- [ ] kube-bench on a schedule; Trivy findings with an age limit.
- [ ] DAST against the ephemeral cloud lab.

## 6. Make it a team's
- [x] CONTRIBUTING, SECURITY, CODEOWNERS, bug report template.
- [ ] A licence (without one, others may not legally reuse the code), and decision records.
- [ ] Turn on private vulnerability reporting (`SECURITY.md` relies on it).
- [ ] Branch protection with required checks and one review (deferred by choice today).
- [ ] An onboarding path a new engineer can finish in a day, tested by someone who has not seen the repo.
