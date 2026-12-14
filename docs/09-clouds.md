# AWS, Azure and GCP

**State: blueprint.** The infrastructure code is format-checked, validated and scanned in CI. None
of it has been applied from this repository's CI, and the platform does **not** yet install onto
any managed cluster (see [instantiation](08-instantiation.md) section 4). Trying it today gets you
a network, an empty cluster, audit logging, backup storage and a teardown timer. Bug reports on
that are very welcome.

Use a dedicated account, subscription or project. It costs real money while it is up.

## Shared contract

| | AWS | Azure | GCP |
|---|---|---|---|
| Code | `infra/aws` | `infra/azure` | `infra/gcp` |
| Cluster | EKS | AKS, Cilium data plane | GKE, Dataplane V2 |
| Write-once evidence | S3 Object Lock | immutable blob container | bucket retention policy |
| Keyless CI login | IAM OIDC | federated managed identity | workload identity federation |
| Customer-managed key | yes | not yet | yes |
| Network flow logs | yes | not yet | yes |

## Azure

```bash
az login
tofu -chdir=infra/azure/persistent init
tofu -chdir=infra/azure/persistent apply -var subscription_id=<id> \
  -var budget_alert_email=<you> -var budget_start_date=<YYYY-MM-01T00:00:00Z>
export AZURE_SUBSCRIPTION_ID=<id>
make cloud-up CLOUD=azure ADMIN_CIDRS=<your-ip>/32
make cloud-down CLOUD=azure
```

Needs `kubelogin` on your PATH.

## GCP

```bash
gcloud auth application-default login
tofu -chdir=infra/gcp/persistent init
tofu -chdir=infra/gcp/persistent apply -var project_id=<id> -var billing_account=<id>
export GCP_PROJECT_ID=<id>
make cloud-up CLOUD=gcp ADMIN_CIDRS=<your-ip>/32
make cloud-down CLOUD=gcp
```

Needs `gke-gcloud-auth-plugin`.

## AWS

See [instantiation](08-instantiation.md) section 3.

## Accepted scan findings

Each cloud lists them, with reasons, in `infra/<cloud>/.trivyignore.yaml`. The ones to know: the
Kubernetes API is public but restricted to your IPs, and Azure storage is reachable from the
internet behind Entra ID.

## Reporting a bug

Open an issue with the cloud, the command, the error and your OpenTofu version. Remove account
IDs, IP addresses and e-mail addresses first.
