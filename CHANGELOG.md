# Changelog

Detailed, phase-by-phase build notes: what shipped, and the real bugs found and fixed by
actually running each phase against the live cluster — not assumed from a clean `kubectl apply`
or a passing sync. `README.md` keeps only a compact status table and roadmap; this file is where
the "how do I know this is real" detail lives. Evidence artifacts referenced below live in
`docs/evidence/samples/`.


## Secrets no longer ship in the repository

Removed the seven `*.enc.yaml` files (the original lab's credentials, encrypted to the author's age key) and the LDAP
password hashes from the tree; `*.enc.yaml` is git-ignored. `make init` is the only source of secrets and now refuses to
overwrite existing ones. Preflight says "run make init" when none exist. History still contains the old encrypted files.

## Phase 1 — Talos + Cilium + Argo CD + SOPS

`make lab-core` brings up a pinned Talos v1.13.7 cluster (Docker provisioner, k8s v1.36.2),
Cilium v1.19.6, and Argo CD v3.4.5, with a scoped AppProject and a working app-of-apps syncing
from this repo. Three real bugs found and fixed by actually running it, documented in
`platform/talos/README.md`: Talos has no chrony, Kubernetes Secrets encryption at rest is a
Talos default (hand-configuring it crashes cluster creation), and Cilium on Talos-in-Docker
needs an explicit, narrower capability set than its bare-metal defaults assume.

## Phase 2 — Canary workload + drill record schema + log sink

The canary (`canary/`) writes one hash-chained SQLite row/sec, verified live —
`kubectl exec deploy/canary-writer -n canary -- python3 /scripts/verify.py` reports
`integrity_check: pass`. `drills/schema/drill-record.schema.json` and the dependency-free
`drills/lib/emit.py` give a drill record its shape ahead of any scenario producing one. Log
sink: Loki (SingleBinary) + Grafana Alloy (`loki.source.kubernetes`, not host-path tailing —
sidesteps Talos's `/var/lib/docker/containers` not existing). First real GitOps rollout:
everything in `apps/` deployed by Argo CD, no manual `kubectl apply` beyond `bootstrap/`. Talos
ships no CSI driver, so `local-path-provisioner` had to be added first for a default
StorageClass — docs.siderolabs.com's example host path doesn't work without a Talos user-volume
declaration this repo doesn't make; used a plain `/var` path instead.

## Phase 3 — Velero + MinIO + ns-restore drill (thesis proven)

The ns-restore scenario runs as an Argo Workflow: capture the canary's live counter, delete its
namespace, restore the most recent Velero backup into a *freshly-named* namespace (never in
place — "restoring in place proves nothing"), wait for Ready, verify the hash chain, compute
RTO/RPO from real timestamps and an exact record count. Real blocker: `local-path-provisioner`'s
PVs are `hostPath`-typed, and Velero's File System Backup doesn't support that type — a full
drill run completed with zero errors and silently restored an *empty* volume before this was
caught by checking the restored data directly, not trusting "Completed" status. Fixed with a
second, narrowly-scoped provisioner (OpenEBS localpv, `local`-typed PVs) used only for the
canary's volume. That needed an explicit `machine.kubelet.extraMounts` bind — Talos's kubelet
runs in its own isolated mount namespace, and `local`-typed PVs do their own path-visibility
check that `hostPath` doesn't. Separately: the Docker provisioner's 2GiB-per-node memory default
starved `kube-controller-manager` into an hours-long crash loop that looked like an RBAC bug
until `docker stats` showed 93% memory usage — `bootstrap/install.sh` now sets explicit, larger
per-node memory limits.

Evidence: [`ns-restore-20260728152755.json`](docs/evidence/samples/ns-restore-20260728152755.json)
— RTO 110s, RPO 71 records, `integrity_check: pass`.

## Phase 4 — Kyverno PSS enforcement + API audit logging

Kyverno enforces PSS `restricted` cluster-wide, in `Enforce` from the start — every
currently-privileged workload already had a scoped, documented exception (`docs/exceptions/`)
verified before enforcement went live. Two exceptions ended up as `exclude` blocks on the
ClusterPolicy rather than `PolicyException` objects, after hitting a confirmed open Kyverno bug
([kyverno/kyverno#12888](https://github.com/kyverno/kyverno/issues/12888)) where a `podSecurity`
PolicyException can't suppress a pod-level violation. API audit logging needed Alloy switched
from a Deployment to a control-plane-pinned DaemonSet (the audit log is a *file*, not stdout),
an explicit `machine.kubelet.extraMounts` bind, and a 10MB `max_line_size` bump on Loki after its
256KB default silently dropped `RequestResponse`-level entries — exactly the secrets/RBAC-change
entries this policy exists to capture. Re-running `make drill SCENARIO=ns-restore` after all of
the above surfaced a fresh admission failure (Argo's emissary executor injects init/wait
containers with no `securityContext`, uncoverable at the WorkflowTemplate level), fixed with
`executor.securityContext` in `apps/argo-workflows.yaml`.

Evidence: [`kyverno-admission-20260728202845.txt`](docs/evidence/samples/kyverno-admission-20260728202845.txt),
[`ns-restore-20260728204154.json`](docs/evidence/samples/ns-restore-20260728204154.json) (RTO 147s).

## Phase 5 — Platform/tenant reframing

Docs-only: restructured `docs/00-scope.md` from a single "Meridian Pay is the lab" framing into
a platform/tenant model, updated `docs/03-control-matrix.md`'s reading notes, rewrote
`BUILD-SPEC.md` §12's table. No cluster-facing changes, so the verification discipline was a
proofreading/consistency pass rather than a runtime check.

## Phase 6 — Network segmentation

`infrastructure/cilium/` went from an empty directory to a full default-deny-plus-explicit-allow
policy set across all 8 core platform namespaces, built one at a time, lowest-risk first
(`canary` → `observability` → `velero` → `argo-workflows` → `openebs`/`local-path-storage` →
`kyverno` → `argocd` → `kube-system`), each audit-mode-verified against real Hubble traffic then
enforced and re-verified with a functional test. `kyverno` was the highest deliberate-risk step
— its webhook runs `failurePolicy: Fail` — and turned up a non-obvious finding: the real webhook
call and the local kubelet probe arrive as two different Cilium identities (`remote-node` vs.
`host`) despite looking like one flow. `kube-system` found two real bugs live: an early coredns
ingress rule (`fromEndpoints: [{}]`) broke cluster DNS outright — Cilium scopes an empty
`fromEndpoints` to the *same namespace as the policy*, the same gotcha as native K8s
NetworkPolicy's `podSelector: {}` without a `namespaceSelector` — and coredns also needed egress
to Talos's own per-node link-local DNS resolver for external names. Unrelated find: Velero's
Kopia repository-maintenance CronJobs had been failing continuously against MinIO, missed by the
original velero-namespace pass. `kube-system`'s policies are applied out-of-band (the AppProject
already excludes that namespace from its destinations) — see
`infrastructure/cilium/kube-system/README.md`.

Evidence: [`cilium-network-segmentation-20260729015300.txt`](docs/evidence/samples/cilium-network-segmentation-20260729015300.txt).

## Phase 7 — PKI foundation

Real offline-root/online-intermediate PKI, not a flat `selfSigned` `ClusterIssuer`. Root CA (RSA
4096, 10yr) and Intermediate CA (RSA 4096, 5yr) generated in a network-isolated Docker container
on appserv (`--network none`, confirmed — only a loopback interface) standing in for a literal
throwaway VM, since appserv has no hypervisor tooling. Real gotcha: a first attempt bind-mounted
the Root CA's private key into the "isolated" container, meaning it sat in a plain
host-readable directory the whole time — fixed by moving it into the container's own filesystem
layer before extracting anything. cert-manager's chart defaults leader-election RBAC to
`kube-system` for legacy reasons, caught by a real sync failure and fixed with
`global.leaderElection.namespace`. Real leaf certs for Argo CD and Grafana surfaced two more
bugs: Grafana's chart's generic `extraVolumes` silently falls back to `emptyDir` for a plain
`secret:` volume source (confirmed via `helm template`; the dedicated `extraSecretMounts` key is
what actually works), and switching `server.protocol` to `https` breaks Grafana's default
liveness/readiness probes, which don't parameterize scheme by protocol.

Runbook: `docs/runbooks/pki-root-ca-issuance.md`. Evidence:
[`pki-chain-verification-20260729025500.txt`](docs/evidence/samples/pki-chain-verification-20260729025500.txt).

## Phase 8 — IAM (Keycloak + OpenLDAP + OIDC SSO + RBAC)

OpenLDAP (bare Deployment, `osixia/openldap`, no maintained free Helm chart exists) seeded with
two toy users in two groups (`alice`/platform-admins, `bob`/platform-viewers), federated into
Keycloak (`codecentric/keycloakx`) via `configure-realm.sh`'s `kcadm.sh`-scripted setup — chosen
over a hand-written realm-export JSON because LDAP federation's component-based schema is fragile
to get right by hand. Four real bugs: OpenLDAP's own init framework needs root, not just an
LDAP-specific chown step, confirmed by an A/B test (root boots cleanly; non-root prints one line
and dies); OpenLDAP's seed script wasn't idempotent across restarts, fixed with a real PVC;
Keycloak crash-looped three separate ways (a `startupProbe` override in the wrong shape, missing
`securityContext` fields, no default start command); and the exact cross-namespace-`matchLabels`
Cilium bug from Phase 6's coredns work recurred **twice** — OpenLDAP's ingress rule, then
Keycloak's egress rule to OpenLDAP, the second time despite being documented in the first file's
own comment. Argo CD's `argocd-cm`/`argocd-rbac-cm` were patched directly (no Helm values path —
Argo CD installs from upstream manifests) with `oidc.config` and a real `policy.csv`; Grafana got
an equivalent `auth.generic_oauth` block. Both keep local admin accounts active alongside OIDC,
deliberately, rather than a one-shot cutover. Verification hit an environment limit, not a code
bug: neither the sandboxed browser pane nor the Chrome extension could drive an actual browser
login, so RBAC was verified via real OIDC ID tokens presented as Bearer credentials against Argo
CD's own `can-i` API — the identical server-side validation path a browser login would exercise.

Evidence: [`keycloak-ldap-oidc-verification-20260729043900.txt`](docs/evidence/samples/keycloak-ldap-oidc-verification-20260729043900.txt),
[`argocd-rbac-verification-20260729045300.txt`](docs/evidence/samples/argocd-rbac-verification-20260729045300.txt).

## Phase 9 — Detection layer (Grafana Alerting, real `t_detect`)

A real Grafana Alerting rule watches the kube-apiserver audit log — shipped to Loki since Phase
4, no audit-policy change needed — for the exact real signal the ns-restore drill's own fault
injection produces. This finalizes the Grafana-vs-Elastic technology trial flagged back in
Phase 6/7: Grafana was already the most integrated option, and building the platform's actual
detection engine on it settled the comparison rather than standing up a second stack. `t_detect`
— "first alert fired," not something a drill self-reports — is captured by polling Grafana's own
live Alerting API immediately after fault injection, authenticated via a Viewer-scoped
service-account token and verifying the platform's real CA chain.

Five real bugs found and fixed by actually running drills, none assumed from a clean
provisioning apply: a bare `| json` LogQL parse tripped Loki's "maximum number of series (500)
reached" (fixed with explicit field extraction); pinning an explicit `uid` on the already-live
Loki datasource conflicted with Grafana's persisted SQLite state, crash-looping new pods (fixed
by wiping Grafana's PVC — its DB was never meant to be durable, same reasoning as Keycloak's
`dev-mem`, confirmed with the user first since it's destructive); the alert rule's threshold
expression rejected `queryType: range` results ("only reduced data can be alerted on," fixed
with `queryType: instant`); even after that fix, a 60-second lookback window was too tight
against real shipping+ingestion+evaluation latency (a genuine ~66-second gap, confirmed via the
rule's own `/api/prometheus/.../rules` status), widened to 3 minutes; and a plain wrong-port URL
(`https://` defaulting to 443 when Grafana's Service only listens on 80). Two of three real
drill runs in this pass genuinely failed to detect anything and left `t_detect` unset rather
than fabricated — the third succeeded with a 6-second detection latency. Also closed a
long-flagged gap: Grafana's ingress had zero Cilium restriction until this phase.

Unrelated finding, flagged not fixed: `measured_rpo_records_lost` came back strongly negative in
all three runs, violating the schema's own `minimum: 0` — a pre-existing bug in the ns-restore
workflow's counter-capture logic, spawned as its own follow-up task
(`task_a45b9f18`), out of this phase's scope.

Evidence: [`detection-latency-20260729135024.txt`](docs/evidence/samples/detection-latency-20260729135024.txt),
[`ns-restore-20260729135024.json`](docs/evidence/samples/ns-restore-20260729135024.json).

## Phase 10 — Scenario breadth (node-kill, pvc-corruption-restore, network-partition) + trend dashboard

Three new drill scenarios, build-spec §6.3 scenarios 1/3/5. Scenario 4 (control-plane/etcd loss)
was deliberately deferred to its own future phase after discussion: this lab has exactly one
Talos control-plane node, so that fault takes down the entire platform, not just the canary
tenant — a categorically different risk than the other three, which stay scoped to the canary
namespace or a bounded, self-healed network policy.

`node-kill` taints the canary's own worker node with the exact
`node.kubernetes.io/unreachable:NoExecute` taint the real node-lifecycle-controller applies,
protected by a new standing PodDisruptionBudget that taint-based eviction deliberately doesn't
consult (accurate to real unreachable-node behavior). `pvc-corruption-restore` corrupts the
canary's data in place without touching the pod — the "restore succeeded but the data is wrong"
failure mode the hash chain exists to catch — then restores via Velero's file-level backup/restore
(no CSI VolumeSnapshot support exists in this lab's storage stack). `network-partition` applies a
temporary, drill-owned Cilium deny to a real live path, then removes it, proving enforcement
works in both directions rather than just declaring it. All three feed the same
classification/clocks/GLPI pipeline `ns-restore` already uses, plus a new RTO/RPO trend dashboard
in Grafana querying the same Loki pipeline the Phase 9 alerting rule already reads from.

Five real bugs found running these live, not assumed from a clean apply: `open-incident.py`'s
runbook link was hardcoded to `ns-restore-incident.md` regardless of which scenario actually ran
(would have silently mis-linked every new scenario's ticket); `pvc-corruption-restore`'s own
detection step aborted the whole workflow, since `verify.py --field` intentionally exits 1
whenever `integrity_check` is "fail" and the container runs under `bash -ceu` — but this scenario
*expects* fail at that point (fixed with `|| true` on the calls that can legitimately see it); a
real RBAC Forbidden error during that same scenario's recovery, since the ClusterRole never
granted `persistentvolumeclaims`/`deployments` delete at all; `network-partition`'s own probe
function double-counted curl's "no response" placeholder (`-w '%{http_code}'` already prints
"000" on failure, and the function's own `|| echo "000"` fallback fired too, producing "000000"
that never matched the comparison — a real, working deny got reported as `verdict: fail`); and
the trend dashboard's LogQL used a bare `| unwrap` with no range-vector aggregation, which Loki
rejects outright (fixed to `max_over_time(... | unwrap <field> [<range>]) by (scenario)`,
verified against real matrix results from the live instance).

A genuine, unplanned finding surfaced running `node-kill` for real: a freshly-scheduled
replacement pod landed right back on the *same* tainted node within 15 seconds, because
Kubernetes' `DefaultTolerationSeconds` admission plugin gives every pod a default 300-second
toleration against exactly this taint — tainting a node alone doesn't prevent a new pod from
returning to it. Recorded honestly (`docs/04-limitations.md`, the runbook itself) rather than
silently corrected to match the plan's original guess.

Evidence: [`scenario-breadth-20260730021814.txt`](docs/evidence/samples/scenario-breadth-20260730021814.txt).

## Phase 11 — Incident response (classification, clocks, self-hosted GLPI ticket automation)

Closes out `drills/lib/classify.py` and `drills/lib/clocks.py`, both named in build-spec since
Phase 0 but never built. `classify.py` combines real measured fields (duration, data loss) with
a synthetic per-scenario severity profile (`classification-profiles.json`, reusing Meridian
Pay's established numbers) to approximate DORA's Art. 18 RTS classification logic — documented
as a simplification, not a verbatim transcription. `clocks.py` implements the exact
`t_notify_due_dora`/`t_notify_due_nis2` formulas from `docs/00-scope.md` §0.4, omitting both if
`t_detect` is missing rather than fabricating a basis. `drills/lib/enrich.py` runs this
host-side (not inside the workflow pod) and re-validates the result through `emit.py`'s own
schema check.

Original design used GitHub Issues for ticket delivery; mid-setup, the PAT-creation friction
prompted reconsidering *why* GitHub specifically — the honest answer was "zero new
infrastructure," not "the right tool." Pivoted to a real self-hosted ITSM tool instead: **GLPI**,
deployed on this same cluster (bare Deployment/Service/PVC for both GLPI and MariaDB — no
official Helm chart exists, same shape of problem OpenLDAP already hit; MariaDB uses the
official `mariadb` image, explicitly not `bitnami/mariadb`, whose free-tier images have moved to
an unmaintained "Legacy" repo — the same instability class already avoided for
`bitnami/openldap`).

Seven real bugs found and fixed deploying GLPI, none assumed from a clean apply: the official
image's `/opt/startup.sh` has no execute permission for non-root (`-rwxr--r-- root root`,
confirmed via `docker run --entrypoint sh`), so GLPI runs without a restricted `securityContext`,
with a Kyverno exclude scoped to the `glpi-*` name pattern only (MariaDB needed no such
exception, verified reaching `1/1 Running` under unmodified `restricted` first); the image bakes
`GLPI_SKIP_AUTOINSTALL=false` as a literal string, defeating an empty-string check, fixed with an
explicit `value: ""` override; `GLPI_DB_PORT` was silently empty in the container's own command
line (confirmed via `ps aux` inside the pod); `bin/console` crashed on a missing
`/var/glpi/marketplace` directory; the REST API needs both `enable_api` and
`enable_api_login_credentials` opted in (confirmed via a real `ERROR_LOGIN_WITH_CREDENTIALS_DISABLED`);
GLPI's own `_reset_api_token` mechanism regenerates a user's token server-side but never returns
it in the API response (confirmed by reading GLPI's own `User.php` source), so the token is read
directly from the `glpi_users` table via the `mariadb` client (not `mysql` — the official image
ships the newer binary name); and a manual `kubectl scale` to debug a crash-loop fought Argo CD's
own `selfHeal` and left a PVC stuck `Terminating`, resolved by scaling to zero and letting Argo
CD's own sync recreate everything rather than continuing to fight it by hand.

Two more real bugs surfaced verifying the wired-up drill end-to-end, both confirmed via an actual
failing run rather than code review: `open-incident.py` (like `enrich.py`) runs host-side on
appserv, invoked by `run-drill.sh` *after* the workflow pod has already exited — unlike Phase 9's
Grafana-detection-poll, which runs *inside* the pod — so it had no route to GLPI's in-cluster
Service DNS name and needed the same LAN port-forward address already used for human access to
every other service (`socket.gaierror` confirmed live); and the workflow template's own record
emission reassigns the JSON through plain `jq` whenever `t_detect` is captured — the normal,
successful-detection case — which pretty-prints and silently broke `run-drill.sh`'s single-line
grep extraction for every detected drill (`jq -c` fixes it).

Verified end-to-end with a real drill: classification `non-major` (criteria `data_losses`), both
notification deadlines hand-checked against `docs/00-scope.md` §0.4's formulas, and a real GLPI
ticket fetched directly from GLPI's own API (not assumed from the creation call's 2xx response)
with correct name, urgency, classification, both deadlines, all three artifact links, the runbook
reference, and the post-incident-review section. Evidence:
[`incident-response-20260729210627.txt`](docs/evidence/samples/incident-response-20260729210627.txt).

## Phase 13 — Endpoint runtime security (Tetragon, `credential-compromise` scenario)

Picked ahead of Phase 12 (supply chain) by explicit choice. Tetragon — Cilium's own eBPF-based
runtime security project — chosen over Elastic Defend for a real resource reason, not just
preference: this host's confirmed-tight free RAM budget already shares with an unrelated
Elastic Fleet container from a different project, and standing up a second Elastic Agent+Fleet
stack here would both strain the host and reopen the Grafana-vs-Elastic trial Phase 9 already
settled. No custom `TracingPolicy` was needed for the "detect a shell spawn" use case — Tetragon
observes every real `execve` by default, and its stdout-export sidecar (the chart's own default)
feeds this repo's existing Alloy → Loki pipeline with zero new shipping config.

Real, live-confirmed admission denial before any exception was added (not pre-added
speculatively): the cluster's own built-in PSS `baseline` controller rejected the DaemonSet for
`hostNetwork`/`privileged`/hostPath, architecturally required for eBPF process visibility with
no config-surface workaround. Fixed with the same dual mechanism `velero`'s node-agent exception
already established: a native PSS namespace label (`bootstrap/install.sh`) plus a Kyverno
exclude scoped to `tetragon-*` pods
(`infrastructure/kyverno/policies/require-pod-security-restricted.yaml`,
`docs/exceptions/tetragon.md`). The `tetragon-operator` Deployment hit a second, separate denial
— Kyverno's own policy, for a missing `seccompProfile` — fixed via chart config
(`tetragonOperator.podSecurityContext` in `apps/tetragon.yaml`) rather than folded into the
exception, since it had a real fix and the DaemonSet doesn't.

A new Grafana Alerting rule (`canary-shell-spawn-detect`) watches Loki for a shell binary
executed inside the canary namespace, matching Phase 9's own explicit-field-extraction
discipline (not a bare `| json`, given process-exec telemetry's higher volume than the audit
log). Verified in order, each against real state rather than assumed: the DaemonSet and operator
reached `Running` under the new exception; a real `kubectl exec`-produced `process_exec` event
was queried straight back out of Loki; the new Alerting rule reached a genuine `firing` state
against that real event, checked via its own live rules API. The `credential-compromise`
scenario (`drills/templates/credential-compromise-workflowtemplate.yaml`) execs into
`canary-writer`, reads its own mounted ServiceAccount token, then spawns `/bin/sh` — a real,
anomalous process for a container that normally only runs `python3 writer.py`. Shaped like
`network-partition` (nothing is actually broken; `measured_rto_seconds` doubles as detection
latency) rather than a break/recover scenario.

A real end-to-end run: detection latency 11s, classification `non-major` (criterion
`reputational_impact` — the one synthetic input bumped to `medium` for this scenario, tripping
on its own but not enough alone to force `major`), both regulatory deadlines computed, and a
real GLPI ticket (#7) fetched directly from GLPI's own API with the correct
`credential-compromise-incident.md` runbook reference. Regression-checked by re-running
`ns-restore` for real against the same shared `apps/grafana.yaml` `rules.yaml` block the new
rule was added to — confirmed the existing `canary-ns-delete-detect` rule and detection pipeline
were unaffected. Evidence:
[`credential-compromise-20260730044858.txt`](docs/evidence/samples/credential-compromise-20260730044858.txt).

## Phase 12 — Supply chain (apko, cosign keyless signing, `verifyImages`, generated RoI)

`canary-writer` rebuilt from a declarative Wolfi/apko spec (`images/canary-writer/apko.yaml`) —
writer.py/verify.py use only stdlib, so no pip layer at all. A new GitHub Actions workflow
(`.github/workflows/build-images.yaml`) builds, smoke-tests, signs keylessly (GitHub OIDC →
Fulcio → Rekor — a deliberate choice, confirmed with the repo owner, to accept a public
transparency-log entry disclosing the repo path for a private repo, in exchange for real
third-party-verifiable signatures), generates and attests an independent CycloneDX SBOM (via
syft, not apko's own bundled SBOM output), and verifies both before declaring success.

Six real bugs found and fixed via actual failed runs, not guessed: apko's Go module path is
`chainguard.dev/apko`, not the GitHub-URL-shaped import path; GHCR repository names must be
lowercase (`github.repository_owner` for this org is mixed-case); the built image's own
entrypoint is `python3.13` directly, so the smoke test's own args duplicated it; `crane digest`
immediately after a fresh push hit real GHCR propagation lag (worked once, 404'd the next run) —
fixed by parsing the digest from apko's own clean final stdout line instead, dropping crane
entirely; the minimal image had no `/bin/sh` at all until `busybox` was added — a real gap for
`credential-compromise`'s entire fault-injection design; and the GHCR package defaulted private,
blocking the cluster's own pull, resolved by making it public after confirming — both via a
targeted repo secret-pattern scan and by construction (apko.yaml has no file-copy mechanism at
all) — that the image contains nothing sensitive.

New `infrastructure/kyverno/policies/verify-image-signatures.yaml`: requires the real signature
and SBOM attestation (exact workflow identity) for any `ghcr.io/utility-soc/canary-writer*` pod,
plus digest-only/no-`:latest`, scoped to this repo's own built image rather than cluster-wide (a
few dozen third-party images here have no comparable signature to check). `images/generate-roi.py`
generates a DORA Art. 28-30-style Register of Information from the real chart/image inventory in
`apps/`/`infrastructure/` — a real Windows stdout-encoding bug (print() following the console
codepage, not UTF-8) found by actually running it and reading the file back, not assumed from a
clean exit code. Evidence:
[`docs/evidence/samples/credential-compromise-20260730044858.txt`](docs/evidence/samples/credential-compromise-20260730044858.txt)
also documents the real Tetragon fixes bundled into this same pass (see Phase 13 above).

## Follow-ups: Keycloak persistence, dashboard suite (post-Phase-16)

**Real infrastructure audit, requested directly**: checked every stateful component's actual
persistence config rather than assuming. Grafana, Loki, MinIO, GLPI, MariaDB, and OpenLDAP all
already had real PVC-backed persistence. Keycloak's `dev-mem` (in-memory H2 — every realm/user/
credential lived only in the pod's JVM heap) was the one real gap.

Fixed with a real Postgres instance (`infrastructure/keycloak/postgres.yaml`, bare manifests
mirroring GLPI's own MariaDB pattern). Re-provisioning the realm on the fresh database caught a
real bug in `configure-realm.sh`: a components lookup used `parent=platform` (the realm name)
when `parent` actually means the parent *component's own id* — the create itself succeeded, but
the lookup silently matched nothing, producing a literal `mappers//sync` 404 on the next line.
**Verified with the only test that matters: restarted the Keycloak pod for real and confirmed
the platform realm and the bootstrap admin's password both survived** — the actual failure mode
`dev-mem` had.

Operator credentials (bootstrap admin, master-realm `utility`, platform-realm/LDAP `utility`)
made deterministic and re-runnable via a new `infrastructure/keycloak/persist-operator-credentials.sh`,
sourced from `infrastructure/keycloak/secrets/iam-secrets.enc.yaml` (same SOPS file every other
credential here lives in — a plaintext `.env` was considered and deliberately rejected). Caught
live while building it: an intermediate `sops --encrypt` on an extensionless temp file skipped
YAML auto-detection and silently wrapped the whole secret under a bogus `data:` key — caught by
decrypting and inspecting the result before trusting it, fixed with explicit
`--input-type`/`--output-type` flags before anything was committed.

Also added a basic Grafana dashboard suite (`platform-overview`, `security-detection`) alongside
the existing drill-trends one — reusing established LogQL queries and conventions, no new query
patterns invented. Caught live: Argo CD reported the app `Synced` while serving a stale rendered
ConfigMap (the live Application spec had the new dashboards; the actual `grafana-dashboards-default`
ConfigMap didn't) — worked around by deleting the ConfigMap and letting `selfHeal` recreate it
fresh, confirmed via the real Grafana API afterward.

## Test suite, documentation site, and compliance mapping

Offline test suite (`tests/`, `make test`, `.github/workflows/tests.yaml`): classification, notification clocks,
drill-record schema, canary and evidence hash chains, OSCAL export, manifest hygiene, GitOps invariants, secrets
hygiene, shell syntax, and every relative Markdown link. Documentation site (`mkdocs.yml`,
`.github/workflows/docs.yaml`): executive guide, one page per tool with official-documentation links, article-level
DORA / NIS2 / ISO 27001 / NIST 800-53 mappings, and a gaps register.

Real problems found by writing the tests, not by running a cluster: `images/generate-roi.py` found zero Helm
components after the tier split and missed multi-source Applications (alloy); `configure-service-groups.sh` had a
stray quote and did not parse; `drills/lib/clocks.py` returned an already-passed deadline when an incident was
classified more than 24h after detection (Delegated Regulation (EU) 2025/301 restarts the 4h window from
classification); two historical evidence samples violate the drill-record schema, one with a negative
`measured_rpo_records_lost` (-34657), now pinned as known deviations (not edited, since the evidence is hash-chained).

Also surfaced, not fixed (needs a live cluster to verify): the ns-restore verdict does not compare measured RTO to
`target_rto_seconds`; `docs/01-risk-assessment.md` and `docs/02-statement-of-applicability.md` were referenced but
never written. See `docs/compliance/gaps.md`.

## Bug fixes — negative RPO, offline checks, switchable MFA

**Negative `measured_rpo_records_lost` (`task_a45b9f18`) — root-caused and fixed, not yet re-run
live.** Two separate causes in `ns-restore` (and, identically, `pvc-corruption-restore`):
`MAX_AFTER` was read after the restored writer had already resumed appending, so rows written
*after* recovery counted as recovered; and every `ns-restore` deletes `canary`, which Argo CD's
`selfHeal` recreates on a fresh, empty PVC (counter back to 1) — so the next drill's latest
backup can predate that and hold a different chain entirely, which is what produced -34657.
`canary/verify.py` gained `--before <t_inject>` (`max_counter_before`: rows that predate the
fault only) and `first_hash` (the chain's lineage fingerprint). Both drills now compare lineage
first: a mismatch counts every live record as lost and fails the drill, rather than subtracting
counters from two unrelated histories. The two affected committed samples are left exactly as
emitted — they're hash-chained evidence — and declared via a new `known_defect` field in
`docs/evidence/manifest.yaml`, which `report.py` now lists.

**`make test` + `.github/workflows/offline-checks.yaml`** — the checks that need no cluster:
`verify.py`'s RPO arithmetic, every committed drill record against its own schema (with
`known_defect` declarations that fail if they go stale), the evidence chain, and `bash -n` over
every repo script and every WorkflowTemplate's embedded script. Its first run caught a stray
`"` that made `infrastructure/openldap/configure-service-groups.sh` unparseable — the script
could not have run as committed.

**`infrastructure/keycloak/configure-mfa.sh`** — `MFA_MODE=optional|groups|all` (default
`all`, `MFA_GROUPS` default `platform-admins`), rebuilt idempotently from the stock browser
flow on every run. Verified against a standalone Keycloak 26.3.3 container with the same realm,
group and client shape, driving a real authorization-code login per mode: `groups` forced the
admin into TOTP enrolment (`required-action?execution=CONFIGURE_TOTP`) while the viewer logged
straight in; `all` forced both; `optional` forced neither. **Not yet run against this
platform's live Keycloak** — no evidence sample until it is, so NIS2 21(2)(j) stays unclaimed.

## Instantiable by anyone + AWS cloud lab

**`make init`** (`bootstrap/init.sh`, `platform.env`). Until now a fork couldn't get past
cluster creation: every secret was encrypted to the original author's age key, Argo CD needed
their deploy key, and their host IP was in 29 files. `make init` generates a new age key (or uses
yours), a fresh offline Root and Intermediate CA (same extensions as the PKI runbook, Root key
kept outside the repo), and every credential, with matching LDAP seed hashes. It then rewrites
the repo URL and UI host across config and scripts, but never under `docs/` or in the changelog.
`install.sh` now reads `platform.env` and needs no credential at all for a public https repo.
`tests/test_init.sh` runs `make init` end to end in CI and fails on any leftover old identity.
Two deliberately broken versions of `init.sh` were both caught.

**`infra/aws/`**, the AWS lab, in OpenTofu/Terraform:

- **`persistent/`** (once per account): the state bucket, an Object Lock evidence bucket (the
  write-once storage Phase 20 named but didn't build), the backups bucket, a KMS key, a budget
  alarm, and an optional GitHub OIDC deploy role.
- **`cluster/`** (ephemeral): VPC with flow logs, EKS 1.36 with all five control-plane log types,
  3 × m7i.xlarge, and Pod Identity for the EBS CSI driver and Velero.
- **`cloud.sh`** drives both `make cloud-up/down` and `.github/workflows/cloud-lab.yaml`, which
  also reaps any lab past its `expires-at` tag every hour.

Both stacks validate against the real pinned modules. `trivy config` reports nothing at MEDIUM
or above except two written risk acceptances (`docs/exceptions/aws-cloud-lab.md`). Getting the
persistent stack clean meant restructuring buckets into a per-bucket module: with a `for_each`
loop, the scanner couldn't see the hardening, so all 15 findings were false positives. CI now
runs fmt, validate and the scan on every PR.

**Not yet run against a real AWS account.** The platform itself (Argo CD's app set) doesn't sync
onto EKS yet. `docs/08-instantiation.md` §4 maps every component across EKS, AKS and GKE, with
its decision and status.

## Follow-ups spawned, not yet resolved

- **Re-run `ns-restore` and `pvc-corruption-restore` live** to produce a post-fix RPO sample,
  and `configure-mfa.sh` against the live realm (plus an evidence sample of an enforced login).
- **GHCR package visibility** — `ghcr.io/utility-soc/canary-writer` still returns `401
  Unauthorized` on anonymous pull, confirmed live as of this entry. The `canary-writer` pod has
  been stuck `ImagePullBackOff` since Phase 12 as a result. Blocks verifying Kyverno's
  `verify-image-signatures.yaml` policy admits the real signed image live (it can already be
  confirmed rejecting an unsigned one) -- the repo owner needs to either make the GHCR package
  public or this needs to move to an imagePullSecret-based approach instead.
- **Integration-work report** — the write-up connecting this repo's actual implementation work
  back to the control citations (originally scoped in Phase 0) has never been written. Not a
  phase in its own right, but a real outstanding deliverable.

## T09: drill verdict honours RTO/RPO targets (gap G3)

The workflow templates set `verdict: pass` whenever recovery and the hash-chain check succeeded,
even though every record carries `target_rto_seconds`/`target_rpo_seconds`. A restore taking 20
minutes against a 5-minute target would still have said pass. New `drills/lib/verdict.py`
re-derives the verdict host-side, where it is unit-tested. It fails on a broken integrity check,
an RTO over target, or an RPO over target. RPO uses `measured_rpo_seconds` when present, otherwise
records lost x the canary's 1 s write interval. Equal to a target is a pass. A missing target is
reported as "not assessed" rather than passing silently. `enrich.py` keeps the template's own
verdict as `recovery_verdict` and adds `verdict_reasons`. `run-drill.sh` prints both.

Found while building it: the schema already forbids a negative `measured_rpo_records_lost`, so the
one sample with RPO -34657 (gap G15) would have made `enrich.py` *exit with a schema error* rather
than produce a failed drill record. Enrichment now moves an impossible value to
`measured_rpo_records_lost_raw`, marks the integrity check failed, and fails the verdict with a
reason, so the fault is preserved and loud. Re-evaluating the committed samples: the two good
ns-restore samples still pass, and `ns-restore-20260729135024.json` now fails. The root cause of
the negative value is T12. 16 new tests; the suite is at 517 passed.

## T12: negative-RPO root cause (gap G15)

`ns-restore` and `pvc-corruption-restore` chose "the newest Completed Velero backup", whatever
namespace it covered and whenever it was taken. Every `ns-restore` drill deletes the canary
namespace, and Argo CD recreates it with a fresh volume whose counter restarts at 1. A drill run
before the hourly Schedule had backed up the new volume therefore restored the *previous* volume
and computed before-minus-after across two unrelated counters. That is consistent with the
committed sample's RPO of -34657; the code path is certain, and the live confirmation is T19.

Fix, in both templates: the backup must be Completed, cover the canary namespace (or all
namespaces), and have **started after the canary PVC's creationTimestamp**. If none qualifies, the
drill stops with a clear message, and it refuses to choose at all if the PVC timestamp can't be
read. Independently, the drill now records the canary's genesis row hash before and after. A
mismatch means a different incarnation was restored, so it fails the integrity check loudly
instead of producing a nonsense number. The selection logic stays shell (the drill pod is a
kubectl image with no Python), between marker comments. `tests/test_select_backup.py` extracts
that exact snippet and runs it against a fake `kubectl`, so the tests exercise the shipped code;
it also `bash -n`s every drill step script. A mutation check (removing the timestamp condition)
fails the tests as intended. The first draft of the test didn't catch it, because an old-volume
backup is never *newer* than a new-volume one. The bug only bites when no new-volume backup exists
yet, and that is the case the test now models. 19 new tests; the suite is at 538 passed.

## T10: intermediate and final reporting deadlines (gap G12)

`drills/lib/clocks.py` gains `compute_report_deadlines()`. It covers DORA's intermediate report
(72 h from submission of the initial notification), DORA's final report (one month from the latest
intermediate report), NIS2's incident notification (72 h from awareness), and NIS2's final report
(one month from the notification). Later reports run from the *submission* of the earlier one, so
recorded submission times (`t_initial_submitted`, `t_intermediate_submitted`,
`t_notification_submitted_nis2`) are used when present. Otherwise on-time submission is assumed and
`deadline_basis` says exactly what was assumed. "One month" is calendar-month addition clamped to
month end (31 Jan → 28/29 Feb), documented in the code. `compute_clocks()` is unchanged, and its
pinned tests still pass. The GLPI ticket now shows a DORA-vs-NIS2 table for initial, intermediate and
final reports, plus the legal basis of every deadline.

**Not verified against the primary text.** The build environment's egress policy blocks EUR-Lex and
every other EU institution site, so the DORA rules were written from a reading of Delegated
Regulation (EU) 2025/301 that could not be checked here. Each rule sits in `clocks.LEGAL_BASIS` with
`verified: False`, and the ticket prints "not yet verified against the Official Journal" next to
each one until someone checks the OJ text and flips the flag. No weekend or holiday relief is
implemented: if the RTS has one, it depends on entity type and national calendars, and the
unextended deadline is the conservative reading. 15 new tests; the suite is at 554 passed.

## T07: CI tooling pinned by commit SHA (gap G18)

Every `uses:` in `.github/workflows/` is now pinned to a full 40-character commit SHA, resolved
from the latest release within the major version already in use and peeled to the commit (a tag
can be moved, a commit can't), with a `# vX.Y.Z` comment. `build-images.yaml` dropped
`actions/setup-go` + `go install chainguard.dev/apko@latest`. The job that builds and signs the
image was the one place in the repo with a floating version. It now downloads apko v1.4.8 from the
GitHub release and checks it against a sha256 pinned in the workflow, taken from the release's own
`checksums.txt` and verified locally before committing, along with the archive layout and a dry run
of the step. `.github/dependabot.yml` bumps the pins weekly through reviewed PRs. cosign and syft
versions follow their pinned installer actions' own defaults, so they're fixed per pinned action
release. `tests/test_ci_pinning.py` enforces SHA pins, version comments, no floating versions, and
top-level `permissions` in every workflow.

