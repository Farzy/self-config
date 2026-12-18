# self-config

Terraform / Ansible configuration for my servers

## GCP configuration

* Create a GCP project
* Create a Service Account and give it the **Project Owner** role
* If you are using terraform on your workstation, you will need to install the Google Cloud SDK and authenticate using [User Application Default Credentials](https://cloud.google.com/sdk/gcloud/reference/auth/application-default).
* Create a GCS bucket:
  * This first step uses a local `terraform.state` to create the Terraform backend
    for the rest of terraform playbooks.

        cd terraform/gcp-management
        terraform init
        terraform plan
        terraform apply

  * If the GCS already exists but no `terraform.state` is present, import it instead of
    running `terraform apply`:

        terraform import google_storage_bucket.farzad-infrastructure farzad-infrastructure

* Delete default VPC network called `default`
* Delete default firewall rules
* Add public SSH key to Compute Engine Metadata with the login `farzad_farid`

## Scaleway configuration

* Create a Scaleway account
* Create a project, or use Default project
* Create an API key on https://console.scaleway.com/iam/api-keys using the [documentation](https://github.com/scaleway/scaleway-sdk-go/blob/master/scw/README.md#scaleway-config)
* Put the key in `$HOME/.config/scw/config.yaml` along with organization id, project id, default region, default zone

## Terraform

* Configure GCP project name and region in `terraform/gcp/setup.tf`

        cd terraform/gcp
        terraform init
        terraform plan
        terraform apply

* AWS security baseline (GuardDuty in every region) is a separate root module,
  `terraform/aws-security`, with its own state. It needs temporary AWS
  credentials (`aws login --profile pragmatic-admin`). See
  [docs/aws-guardduty.md](docs/aws-guardduty.md), including how the existing
  detectors were adopted and how to import one in a new region.

## Ansible

### Initial configuration

* Install XCode command line tools

        xcode-select --install

* Install `tflint` (required for Terraform `pre-commit` hooks)

        brew install tflint

* Install Ansible personal key

        echo "THIS PASSWORD" > ~/.ansible-personal-key


* Install `uv`

        curl -LsSf https://astral.sh/uv/install.sh | sh

* Install dependencies with `uv`

        uv sync

* Install `pre-commit` hooks to ensure code quality

        uv run pre-commit install
* Configure Git subtrees

        git remote add -f ansible-role-nginx https://github.com/nginxinc/ansible-role-nginx.git
        git subtree add --prefix ansible/roles/nginxinc.nginx ansible-role-nginx master --squash

* Enable Touch ID for `sudo` (macOS). The `laptop_setup` role can write
  `/etc/pam.d/sudo_local` with `auth sufficient pam_tid.so` — the update-safe
  include that macOS 14+ sources from `/etc/pam.d/sudo`.

  This task is tagged `never`, so **normal runs skip it** — it needs root, and
  leaving it in every run would prompt for a password (or Touch ID) on
  unrelated `ansible-playbook` invocations. Run it explicitly, once, with
  `--ask-become-pass`:

        ansible-playbook --ask-become-pass --tags sudo playbooks/laptop.yml

  To also get the Touch ID prompt inside `tmux`/`screen`, install
  `pam-reattach` (`brew install pam-reattach`) and add
  `auth optional <brew-prefix>/lib/pam/pam_reattach.so` above the `pam_tid`
  line in `/etc/pam.d/sudo_local`.

### macOS laptop hostname

`laptop_setup` sets `ComputerName` / `LocalHostName` / `HostName` from
`laptop_hostname` in `ansible/vars/laptop.yml` (which is chosen per host by
serial number). The `scutil --set` calls need root, so a run that actually
changes the name prompts once for `sudo`:

        ansible-playbook --ask-become-pass --tags hostname --limit <host> playbooks/laptop.yml

A normal run where the name already matches skips those tasks and does **not**
prompt.

> The laptop hosts are `ansible_connection=local ansible_become=false` in
> `ansible/hosts`. An inventory variable outranks a bare `become: true` keyword,
> so both the hostname writes and the Touch-ID task re-assert escalation with a
> task/block-scoped `ansible_become: true` var (which outranks inventory). Keep
> that pattern for any other laptop task that needs root.

### Ansible Linting

To ensure code quality, `ansible-lint` is integrated into `pre-commit`. Due to internal API changes in `ansible-core`, specific versions are pinned in `.pre-commit-config.yaml` to maintain compatibility:

- **ansible-lint**: `v6.21.1`
- **ansible**: `v9.11.0` (includes `ansible-core` 2.16.x)

If you upgrade Ansible to a version with `ansible-core` > 2.16 (e.g., Ansible 10+), you may encounter a `ModuleNotFoundError: No module named 'ansible.parsing.yaml.constructor'`. In such a case, you'll need to find a newer version of `ansible-lint` that supports the new `ansible-core` internal structure.

A root `ansible.cfg` file is provided to help `ansible-lint` and other tools find the roles when running from the root of the repository.

To run the linting manually for all files:

```bash
pre-commit run ansible-lint -a
```

### Using Ansible

    uv run bash
    cd ansible

Install Galaxy modules:

    ansible-galaxy collection install -r requirements.yml

Here are some sample ansible commands:

    ansible-playbook playbooks/web.yml -v --diff
    ansible-playbook playbooks/web.yml --tags=nginx --skip-tags=deploy -v --diff
    ansible-playbook playbooks/web.yml --tags=nginx_template_config -v --diff
    ansible-playbook playbooks/web.yml -v --diff --check
    ansible-playbook playbooks/web.yml --list-tasks
    ansible-playbook playbooks/web.yml --list-tags
    ansible-playbook -v --diff playbooks/mac.yml
    ansible-playbook -v --diff --vault-id personal@~/.ansible-personal-key playbooks/mac.yml
    ansible-vault decrypt --output - vars/vault.yml
    ansible-vault encrypt_string 'XXXX' --name github_token
    ansible-vault encrypt_string --vault-id personal@~/.ansible-personal-key --encrypt-vault-id personal 'XXXX' --name github_token

**Note**: If [vault_identity_list](https://docs.ansible.com/ansible/latest/user_guide/vault.html#setting-a-default-vault-id)
is set in `ansible.cfg`, there is no need to use `--vault-id` or `--encrypt-vault-id`
on the command line.

### CLAUDE.md: check-by-default, write-on-opt-in

`~/.claude/CLAUDE.md` (professional:
`roles/laptop_setup/files/ai/CLAUDE_professional.md`; personal:
`roles/laptop_setup/files/ai/CLAUDE_personal.md`) are whole-file
vault-encrypted files installed with `ansible.builtin.copy` (not `template`
— they hold hand-edited content with no intentional Jinja, and `copy` still
auto-decrypts a vault-encrypted `src` without evaluating `{{ }}`/`{% %}`
markers in it). Because they hold hand-edited content (e.g. Claude's memory
imports), a normal apply must never silently delete anything on disk that
hasn't made it back into the file — so **a normal apply never writes either
CLAUDE.md variant**. Every run of the `laptop.yml` playbook (with or without
`--check`/`--diff` on the command line) instead runs a "Check for changes"
task per variant with `check_mode: true` and `diff: true` set directly on
the task, so the diff always prints but nothing is ever written. If a
variant would change, a follow-up debug task prints the exact command to
apply it:

    ansible-playbook --limit <host> -t ai-claude-write playbooks/laptop.yml

The install tasks behind `ai-claude-write` are tagged `never`, so they are
excluded even from `--tags all` and only run when that tag is requested
explicitly. `ai-drift` is a narrower alias that runs just the two
"Check for changes" tasks (and their debug follow-ups) without the rest of
`ai`/`configuration`:

    ansible-playbook --limit <host> -t ai-drift playbooks/laptop.yml

If a diff shows content that only exists on disk (e.g. a hand-edit to the
live file that hasn't been ported back), resolve it with `ansible-vault
edit` — and re-run `ai-drift` to confirm an empty diff — before applying
with `ai-claude-write`.

> [!IMPORTANT]
> The diff prints the vault-decrypted file content to the terminal. Only
> run `ai-drift`/`ai-claude-write` locally, never in CI or anywhere logs
> are retained — the same reasoning as the `--diff` suppression in
> [Running Ansible from GitHub Actions](#running-ansible-from-github-actions).

Note that `AGENTS_personal.md`/`AGENTS_professional.md` have no equivalent
check-before-write behavior — they are installed unconditionally to
`~/.gemini/AGENTS.md` whenever `integration_personal_laptop` /
`integration_market_pay` is true.

### Running Ansible from GitHub Actions

Ansible can also be run against remote servers from CI, currently for the
OpenClaw server (`claw.farzad.tech`). Two workflows are involved:

* **`✅ Ansible CI`** — runs on every pull request and push to `main`. Holds no
  secrets and never contacts a server: `yamllint`, `ansible-lint`,
  `--syntax-check` on every playbook, and an inventory parse.
* **`🚀 Ansible Deploy`** — the only workflow with server access. Manually
  dispatched by choosing a playbook, one per server; `apply` runs require an
  approval in the `claw-production` environment. Push to `main` and a weekly
  cron run it in `--check` mode for drift detection across every server.

Two repository secrets are required, `CI_SSH_PRIVATE_KEY` (a dedicated ed25519
key, *not* your personal one) and `ANSIBLE_VAULT_PASSWORD`.

> [!IMPORTANT]
> This repository is public, so Actions logs are world-readable. `--diff` is
> therefore **off by default** in CI even though `ansible.cfg` enables it, since
> rendered templates can contain vault-decrypted secrets.

Full setup, secret list, rotation procedure and how to add another server:
[docs/ci-ansible.md](docs/ci-ansible.md).

### Updating

* Update Python modules:

        uv sync

* Update Git subtrees:

        git fetch --all -v
        git subtree pull --prefix ansible/roles/nginxinc.nginx ansible-role-nginx master --squash

## Configuring Powerline fonts for Powerlevel10k

* Run `p10k configure` to at least download and install the fonts.
* When instructed, quit and relaunch iTerm2.

You should not need to further configure P10K because Ansible already did so.

## KinD (Kubernetes in Docker)

KinD is installed on a Scaleway server.

### SSH Setup

Sign the server host key using our SSH CA.
- Copy the CA key and certificate to `/root.ssh`
- Sign the host certificates:
```shell
cd /etc/ssh
for cert in ssh_host_*_key.pub ; do ssh-keygen -s ~/.ssh/ca_host_key -h -I k8s.farzad.tech $cert ; done
rm -f /root/.ssh/ca_host_key*
```
- Add the following lines to `/etc/ssh/sshd_config`:
```text
HostCertificate /etc/ssh/ssh_host_rsa_key-cert.pub
HostCertificate /etc/ssh/ssh_host_ecdsa_key-cert.pub
HostCertificate /etc/ssh/ssh_host_ed25519_key-cert.pub
```
- Restart SSH server
```shell
service sshd restart
```

### Setup

Set KinD configuration in [ansible/playbooks/kind-server.yml](ansible/playbooks/k8s-server.yml):
- `kind_cluster_name`
- `kind_config`: Check https://kind.sigs.k8s.io/docs/user/configuration/

Run Ansible:

```shell
ansible-playbook --diff playbooks/kind-server.yml
```

The Kubeconfig file is now available at `/tmp/kubeconfig-multi.yaml`.

### Merging the remote Kubeconfig with the local one

This can be done using the trick from the website in the references. You have to be careful when the keys already
exist in the local Kubeconfig. It will be so if you recreate the KinD cluster multiple times with the same name.

I found that inputting the configuration files in the following order works:

```shell
KUBECONFIG=/tmp/kubeconfig-multi.yaml:~/.kube/config kubectl config view --flatten > ~/.kube/config-new
# Compare config and config-new to make sure that everything is OK
mv ~/.kube/config-new ~/.kube/config
chmod 600 ~/.kube/config
```

### Accessing the KinD cluster

You need to open an SSH tunnel, for example like this:

```shell
ssh -L 46419:localhost:46419 -T root@kind.farzad.tech
```

And access the cluster with its context name which is `kind-<CLUSTER-NAME>`.

**Limitations**:

- The Kube API server cannot be directly exposed on the Internet because the domain name is not part of the X509
  certificate and `kubectl` will refuse the connection.
- My goal is to be able to shut down the server in order to save money. But KinD in HA mode (multiple control planes) does
## Minecraft servers

Two Minecraft servers run in Docker on `minecraft-01.farzad.tech`, reachable as
`minecraft-01.farzad.tech` and `minecraft-02.farzad.tech` via SRV records.
Managed by `ansible/roles/minecraft_server`:

    cd ansible
    ansible-playbook playbooks/minecraft.yml --check --diff
    ansible-playbook playbooks/minecraft.yml

Architecture, the SRV/port relationship, settings handling, and known gaps:
[docs/minecraft.md](docs/minecraft.md).

## OpenClaw Operations

The OpenClaw gateway runs on a dedicated Scaleway instance (`openclaw`) backing `claw.farzad.tech`.

For detailed architecture, SSL proxying, and complete troubleshooting, see the dedicated [OpenClaw Documentation](docs/openclaw.md).

### Scaleway Instance Management (`scw`)

Use the Scaleway CLI `scw` to view, start, or stop the server:

```shell
# List Scaleway instances
scw instance server list

# Start the OpenClaw server
scw instance server start openclaw

# Stop the OpenClaw server (to save costs when unused)
scw instance server stop openclaw
```

### SSH Access & Port 18789 Forwarding

Connect directly to the server using the SSH host alias:

```shell
ssh claw
```

The SSH host alias includes local port forwarding for OpenClaw's native Gateway RPC port (**18789**):
```sshconfig
LocalForward localhost:18789 localhost:18789
```
*Note*: If port `18789` is already bound by another active SSH session, SSH will display `bind [127.0.0.1]:18789: Address already in use`. This warning is harmless.

*Tip*: When requesting the Dashboard URL via CLI on headless Linux servers, always pass `--no-open` to prevent browser launcher timeout delays: `ssh claw "sudo openclaw-admin dashboard --no-open"`.


### Deployment with Ansible

To provision or update the server:

```shell
cd ansible
uv run ansible-playbook --diff --vault-id personal@~/.ansible-personal-key playbooks/openclaw.yml
```

### Signal Channel Setup & DM Pairing

1. On the server (`ssh claw`), link `signal-cli`:
   - `sudo -u claw signal-cli link -n "OpenClaw"` (scan the displayed QR code in Signal app under **Settings > Linked Devices**).
2. Pair your personal Signal DM:
   - Send any direct message to the bot's Signal account.
   - Note the 6-character pairing code returned by the bot.
   - Approve pairing on the server: `sudo openclaw-admin pairing approve <PAIRING_CODE>`

OpenClaw runs as the systemd user unit `openclaw-gateway.service` of `claw` and can update itself when asked;
run every `openclaw` CLI command through `sudo openclaw-admin`. See [docs/openclaw.md](docs/openclaw.md) §4.1 and §4.4.


## References

* Git Subtree: https://www.atlassian.com/git/tutorials/git-subtree
* How to merge Kubernetes config files: https://medium.com/@jacobtomlinson/how-to-merge-kubernetes-kubectl-config-files-737b61bd517d
* Fix multi-node cluster not working after restarting docker: https://github.com/kubernetes-sigs/kind/pull/2775
* HA clusters don't reboot properly: https://github.com/kubernetes-sigs/kind/issues/1689
