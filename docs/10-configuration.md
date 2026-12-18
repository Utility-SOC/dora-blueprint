# Configuring it for your environment

```bash
make configure                                  # answer what you can; rerun for the rest
make init REPO_URL=<your fork> PLATFORM_HOST=<address>   # once: your own keys, CA and passwords
make lab-core
```

`make configure` stores no secrets. `make init` generates them and **replaces all of them each time**,
so run it once per instance, not to change a setting.

## Settings (`platform.env`)

| Setting | Required | What it controls |
|---|---|---|
| `REPO_URL` | yes | The Git repository Argo CD deploys from |
| `PLATFORM_HOST` | yes | Address of the web interfaces and sign-in redirects |
| `PKI_ORG`, `PKI_COUNTRY` | yes | Names in your certificates (used by `make init`) |
| `ADMIN_SIGNERS` | recommended | Public keys allowed to approve changes to a running cluster |
| `ADMIN_CIDRS` | cloud only | Who can reach the Kubernetes API |
| `ALERT_EMAIL` | cloud only | Budget alerts |

## The security controls you should set up

| Control | What you do | Default if you do nothing |
|---|---|---|
| Rerun approval | Create signer keys, below | Anyone with access to the cluster can rerun the installer |
| Signed images | Build with your own workflow, then set your identity in `infrastructure/kyverno/policies/verify-image-signatures.yaml` | Only the original author's image is accepted |
| Pod security | Add exceptions only with a written reason in `docs/exceptions/` | Restricted profile enforced |
| Network policy | Add each new service's traffic to `infrastructure/cilium/` | Only listed paths are meant to be open |
| CI gates | Keep `tests`, `security`, `iac`; require them with branch protection | They report but do not block a push |
| Cloud API access | `ADMIN_CIDRS` | Cloud lab refuses to start |

## Rerun approval

There is no admin password. The cluster stores **public** keys; each rerun is signed with a private one.

```bash
ssh-keygen -t ed25519-sk -f ~/.ssh/dora-admin        # hardware key: needs a touch every time
# no hardware key: ssh-keygen -t ed25519 -f ~/.ssh/dora-admin   (give it a passphrase)
echo "alice $(cat ~/.ssh/dora-admin.pub)" > admin-signers      # one line per admin
python3 bootstrap/configure.py --set ADMIN_SIGNERS=admin-signers
make lab-core                                        # first install records the keys
APPROVAL_KEY=~/.ssh/dora-admin make lab-core         # every later run
```

Leave `APPROVAL_KEY` unset to have a second person sign the printed request on their own machine.

**Limits.** This stops the installer, not `kubectl`. Anyone, human or agent, holding a
cluster-admin kubeconfig can change the cluster or delete the key list directly. Do not hand that
kubeconfig out; give day-to-day users read-only access. A passphrase-less key, or one loaded in an
agent's `ssh-agent`, gives that agent approval rights: use a touch-required key.

To change the signer list, an existing signer must first run the installer (to prove access), then
replace the `platform-admin-signers` ConfigMap in `kube-system`.

## Where secrets live

Nothing secret ships in this repository. `make init` generates, for your instance only: a new age key, a new Root and
Intermediate CA, and every password, then writes them as SOPS-encrypted `*.enc.yaml` files. Those files are
**git-ignored**, so a public fork cannot publish them by accident.

| What | Where it is kept | Back it up to |
|---|---|---|
| age private key | `~/.config/sops/age/keys.txt` | A password manager. Without it nothing else can be read |
| Root CA key | `~/.dora-blueprint/pki/` | Offline storage |
| Generated `*.enc.yaml` files | Your checkout, git-ignored | A **private** repository or secret manager. In a private fork you may delete the `*.enc.yaml` line in `.gitignore` to keep them in git |
| Grafana and GLPI API tokens | Created by `configure-*.sh` once those services run | Same as above |

`make init` refuses to run in a checkout that already has secrets, because rerunning replaces all of them. Use a fresh
clone for a new instance. Rotating an existing instance also means changing passwords inside the running services
(Keycloak, GLPI, the backup store), so it is not just a rerun.

**If you ran the original author's lab from this repository:** an earlier version published that lab's secrets,
encrypted to the author's age key. They were never readable without that key, but they remain in git history. Treat
them as exposed-if-the-key-leaks and rotate them when the lab is next rebuilt. To keep your local copies when you pull
the commit that removed them, copy `infrastructure/*/secrets/*.enc.yaml` and `bootstrap/secrets/*.enc.yaml` aside first;
or restore afterwards with `git show <commit-before-removal>:<path> > <path>`.
