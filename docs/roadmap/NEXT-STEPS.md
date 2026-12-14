# Next steps: from one-person lab to team reference architecture

Ordered. Each block depends on the one above it. Task-level detail for much of this is in the
[roadmap](README.md).

## 1. Make it run somewhere that is not the author's LAN
- [ ] Replace the hard-coded `192.168.1.106` and `Utility-SOC` values with one settings file
      (the `claude/clever-ride-mph2bj` branch has a start: `platform.env`, `bootstrap/init.sh`).
- [ ] Every stand-up generates its own age key, CA and tokens.
- [ ] Decide on and reconcile the AWS cloud lab from that branch.
- [ ] Full bring-up on a real host; record memory and CPU needs per tier.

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
- [ ] Triage Semgrep and Trivy findings, then make both blocking.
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
- [ ] CONTRIBUTING, CODEOWNERS, an architecture decision record for each major choice, a licence.
- [ ] Branch protection with required checks and one review (deferred by choice today).
- [ ] An onboarding path a new engineer can finish in a day, tested by someone who has not seen the repo.
