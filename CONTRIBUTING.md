# Contributing

1. `make test` needs Python 3.10+ (`pip install -r requirements-dev.txt -r requirements-docs.txt`). No cluster needed.
2. Work on a branch and open a pull request. `tests`, `security`, `iac` and `docs` should pass; nothing enforces that yet.
3. A security exception needs a written reason: `docs/exceptions/`, or the cloud's `.trivyignore.yaml`.
4. Claim only what runs. If something has not been exercised on a cluster, say so.
5. Never commit an unencrypted secret. Secrets are SOPS-encrypted `*.enc.yaml` files.

Changes reach a running cluster from `main` through Argo CD, so treat a merge as a deployment.
