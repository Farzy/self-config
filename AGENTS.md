# AI Assistant Context

This file provides context to AI coding assistants (Claude Code, Gemini CLI,
etc.) to help them understand the project and provide more accurate and
relevant assistance without having to re-read the whole codebase.

## Project Overview

This is a personal infrastructure-as-code (IaC) repository for managing personal servers and development environments. It uses a combination of technologies to automate the setup and configuration of various services.

The primary tools used are:

*   **Ansible:** For configuration management and application deployment.
*   **Terraform:** For provisioning and managing cloud infrastructure.
*   **Docker:** For containerization of applications.
*   **Kubernetes (KinD & MicroK8s):** For container orchestration.

The infrastructure is hosted on:

*   **Google Cloud Platform (GCP)**
*   **Scaleway**
*   **AWS** (security baseline only: GuardDuty on the personal archive account)

The project is structured to manage different environments, including web servers, Kubernetes clusters, and personal laptops.

## Repository Layout

*   `ansible/roles/` — one role per concern: `laptop_setup` (macOS/Debian
    workstations, incl. Homebrew, dotfiles, AI assistant configs),
    `openclaw_setup` / `fastmail_mcp_setup` (the OpenClaw gateway host),
    `master_setup`, `iterm2_integration`, `docker`, `kind`, `kubectl`,
    `microk8s`, `minikube`, `minecraft_server`, `test`.
*   `ansible/playbooks/` — one playbook per inventory group in `ansible/hosts`
    (`laptops` → `laptop.yml`, `web` → `web.yml`, `openclaw` → `openclaw.yml`,
    `k8s` → `k8s-server.yml`, `minecraft` → `minecraft.yml`,
    `quassel` → `quassel.yml`), plus `test.yml`, which is not tied to a group
    and runs against `hosts: all`. The real groups are deliberately
    non-overlapping so CI's `--limit` can never target a host with two
    playbooks at once.
*   `ansible/vars/` — per-group variables loaded via each playbook's
    `vars_files` (`laptop.yml`, `openclaw.yml`, `minecraft.yml`, `web.yml`).
    All but `web.yml` also carry inline `!vault` secrets.
*   `docs/` — deep dives that AGENTS.md and README.md only summarize:
    [ci-ansible.md](docs/ci-ansible.md) (CI/CD design),
    [fastmail-mcp.md](docs/fastmail-mcp.md), [minecraft.md](docs/minecraft.md),
    [openclaw.md](docs/openclaw.md) for those services,
    [aws-guardduty.md](docs/aws-guardduty.md) (GuardDuty design, cost, adoption),
    [arm64-migration.md](docs/arm64-migration.md) (the Apple Silicon move).
*   `.claude/skills/openclaw-ops/` — a Claude Code skill for editing,
    dry-run testing, and deploying the OpenClaw/fastmail-mcp Ansible config;
    prefer it over ad hoc `ansible-playbook` invocations for that host.
*   `terraform/` — provisions the GCP/Scaleway infrastructure the servers
    above run on.
*   `terraform/aws-security/` — a separate Terraform root module (own state
    under the same GCS bucket, prefix `terraform/aws-security`) for GuardDuty
    in every region of the personal AWS account. It needs `aws login
    --profile pragmatic-admin`; see [docs/aws-guardduty.md](docs/aws-guardduty.md).

### Host targeting in `laptop_setup`

`ansible/vars/laptop.yml` fingerprints the local machine by
`system_serial_number` (via `laptop_serial_personal` /
`laptop_serial_professional`) to derive `integration_personal_laptop` and
`integration_market_pay`. Most `laptop_setup` tasks are gated on one of these
booleans instead of `ansible_facts`, so a task that looks unconditional in
one file may still be a no-op depending on which laptop it runs on.
`system_serial_number` itself is only set on macOS (`tasks/hostname.yml`, via
`system_profiler`, `when: is_macos`) — on a Debian/WSL2 laptop both booleans
evaluate to false and every gated task is silently skipped.

### Unattended upgrades (`master_setup`)

`/etc/apt/apt.conf.d/50unattended-upgrades` is rendered from
`roles/master_setup/templates/apt/50unattended-upgrades.j2` (it is deliberately
not in `files/etcfiles/`, which is rsynced verbatim). It is driven by
`master_setup_unattended_*` variables documented in the role's
`defaults/main.yml`: `..._third_party` (default `false`, set to `true` in every
playbook) adds Docker/NodeSource/GitHub CLI origins, and `..._auto_reboot`
(default `true`, `..._reboot_time: "03:30"`, `..._reboot_with_users: false`)
reboots after upgrades that leave `/var/run/reboot-required`.

The `docker` role fully manages `/etc/docker/daemon.json` from the
`docker_daemon_config` mapping (default `live-restore: true`, so a Docker
package upgrade does not stop containers, plus json-file log rotation, 3 x
10 MB), applied with a `reload`, never a restart. Reload does not apply the log
settings: they take effect at the next dockerd restart, for newly created
containers only. Keys not in the mapping are removed, so a host with hand-written
settings must list them there first. `claw` is not managed by this role (it has
its own hand-written `daemon.json`, already with `live-restore`).

`master_setup_sshd_password_auth` (default `null` = unmanaged; `false` in
`quassel.yml`) writes the drop-in `/etc/ssh/sshd_config.d/10-password-auth.conf`
and reloads sshd; never set it to `false` on a host without a working key.
`master_setup_sshd_login_grace_time` / `..._max_startups` (default `null`; set in
`quassel.yml`) write `20-connection-limits.conf` to keep scanners from
exhausting sshd's unauthenticated-connection slots.

`master_setup_journald_max_use` (default `null` = unmanaged; `200M` in
`minecraft.yml`) caps the persistent systemd journal through
`/etc/systemd/journald.conf.d/10-size-limit.conf`.

`master_setup_locales` (default `["en_US.UTF-8 UTF-8"]`; `quassel.yml` adds
`"fr_FR.UTF-8 UTF-8"`) is the list of `<locale> <charset>` entries recorded in
debconf. It must list every locale enabled in the host's `/etc/locale.gen`, which
the role does not manage.

`master_setup` also installs fail2ban and manages `/etc/fail2ban/jail.local` from
`templates/fail2ban/jail.local.j2` (systemd backend, incremental bans) plus
`fail2ban.local` (`dbpurgeage`, so the ban history lasts as long as the longest
ban): an `sshd` jail (`mode = normal`) for real authentication failures and a
separate, more tolerant `sshd-ddos` jail for pre-auth noise, which health checks
and aborted `ssh` sessions also produce. Driven by `master_setup_fail2ban*`
variables (default on). It replaced the hand-written file `claw` had.

### Vault-encrypted whole-file AI assistant configs

`roles/laptop_setup/files/ai/{CLAUDE,AGENTS}_{personal,professional}.md` are
not ordinary templates: each whole file is Ansible Vault ciphertext
(`ansible-vault encrypt`, vault-id `personal`), installed with
`ansible.builtin.copy` (not `template`, since they hold hand-edited content
with no intentional Jinja — `copy` still auto-decrypts a vaulted `src` but
never evaluates `{{ }}`/`{% %}` in it). Never hand-edit the ciphertext
directly — use
`ansible-vault view|edit --vault-id personal@~/.ansible-personal-key <path>`.

Only the two `CLAUDE.md` variants are check-by-default: a normal apply never
writes `~/.claude/CLAUDE.md` — it only runs a diff-only "Check for changes"
task per variant (`check_mode`/`diff` forced on the task itself) — and
installing for real requires the explicit `ai-claude-write` tag (`ai-drift`
runs just the checks, without the rest of `ai`/`configuration`).
`AGENTS_personal.md`/`AGENTS_professional.md` have no such gate and are
installed unconditionally to `~/.gemini/AGENTS.md`. Full procedure:
[README.md § CLAUDE.md: check-by-default, write-on-opt-in](README.md#claudemd-check-by-default-write-on-opt-in).

## Building and Running

### Python Environment

The project uses Python with dependencies managed by `uv`. The required Python version is specified in the `.python-version` file.

To set up the environment:

1.  Install `uv` if you haven't already.
2.  Install the dependencies:

    ```bash
    uv pip install -r requirements.txt
    ```

### Ansible

The Ansible configuration is in the `ansible/` directory.

*   **Configuration:** `ansible/ansible.cfg`
*   **Inventory:** `ansible/hosts`
*   **Roles:** `ansible/roles/`
*   **Playbooks:** `ansible/playbooks/`

- You **must** change directory to `ansible/` before running any playbook.
- Always test the playbook with `--check` flag first.
- Always test the playbook with `--diff` flag.

To run a playbook, for example `laptop.yml`:

```bash
cd ansible
ansible-playbook playbooks/laptop.yml
```

### GitHub Actions

Ansible also runs from CI. See [docs/ci-ansible.md](docs/ci-ansible.md) for the
full design; the essentials for making changes:

*   `.github/workflows/ansible-ci.yml` — lint and syntax validation. Runs on
    every pull request **including forks**, so it must never be given a secret
    or made to contact a managed host.
*   `.github/workflows/ansible-deploy.yml` — the only workflow with server
    access. Manually dispatched; `apply` runs are gated by the
    `claw-production` environment. `push`/`schedule` runs are check-mode only.
*   Deploys are refused unless every host matched by `--limit` has a pinned SSH
    host key in `ansible/known_hosts`. Adding a server means adding its host key
    there first.
*   **This repository is public**: workflow logs are world-readable. `--diff` is
    off by default in CI (overriding `ansible.cfg`) because rendered templates
    can contain vault-decrypted secrets. Never echo a secret into a log or a job
    summary.
*   The Claude workflows (`.github/workflows/claude*.yml`) authenticate to
    Anthropic through workload identity federation (GitHub OIDC, no secret);
    `anthropic-wif-test.yml` checks that exchange on demand.
*   Workflows are linted by `actionlint` and audited by `zizmor` via
    `pre-commit`. Pin third-party actions to a commit SHA with a
    `# ratchet:owner/repo@vX` comment.

### Terraform

The Terraform configuration is in the `terraform/` directory.

*   **Backend:** Google Cloud Storage (GCS)
*   **Providers:** Google Cloud, Scaleway

To apply the Terraform configuration:

```bash
cd terraform
terraform init
terraform plan
terraform apply
```

## Development Conventions

*   **Python:**
    *   Uses `uv` for dependency management.
    *   The main dependencies are listed in `pyproject.toml`.
*   **Ansible:**
    *   Roles are used to structure the configuration.
    *   The inventory is split into groups for different types of hosts.
    *   Vault is used for managing secrets.
*   **Terraform:**
    *   The configuration is modularized.
    *   A GCS backend is used for storing the state.

## Security & Secret Handling

> [!CAUTION]
> **No Secrets in Prompts**: Under no circumstances should raw API tokens, passwords, private keys, or other credentials be copied or pasted directly into a chat prompt or agent message.

> [!CAUTION]
> **No Plaintext Secrets in Ansible Vars**: NEVER store secrets (SSH keys, API tokens, passwords, private keys) in plain text in Ansible vars or role default files. They MUST always be encrypted using the default Ansible Vault key (`ansible-vault encrypt_string --vault-id personal@~/.ansible-personal-key ...`).


### Prompt Leak Warning & Invalidation Rule
If the user ever copies or pastes a raw private key, password, or token into a prompt:
1. **Warn the User immediately**: Alert the user that a secret was shared in plain text.
2. **Request Invalidation**: Instruct the user to immediately revoke/invalidate the exposed secret on the provider's platform (e.g., GitHub, AWS, etc.).
3. **Instruct Safe Transmission**: Guide the user to transmit the secret safely by saving it to a temporary local file (e.g., under `/tmp/` or a gitignored path) and pointing the agent to its location.

### Renewing Personal GitHub Keys
The Ansible configuration stores personal GitHub tokens encrypted with Ansible Vault.
The two relevant tokens are:
*   `github_token` (Regular and MCP key; rendered into `.gitconfig`'s `[github] token`. `.zshrc` no longer exports it: `GITHUB_TOKEN` now comes from `~/.env`, loaded by `.zshenv`)
*   `github_homebrew_token` (Homebrew API key; **currently unused**: `.zshrc` no longer exports `HOMEBREW_GITHUB_API_TOKEN`, which now comes from `~/.env`)

#### Safe Encryption and Update Procedure:
> [!CAUTION]
> **Avoid Vault Typos**: When copying the encrypted vault string from the command output to the YAML file, do not manually edit, retype, or format any hex characters. Make sure the lines are copied exactly as-is and aligned with 2 spaces of indentation. Valid hex characters are only lowercase `[0-9a-f]` and lines must have an even length (no odd-length hex strings).

1. Save the new keys temporarily to local files (e.g., under `/tmp/` or a gitignored path):
   * Regular key: `/tmp/temp-regular-key` (or similar)
   * Homebrew key: `/tmp/temp-homebrew-key` (or similar)
2. Run `ansible-vault encrypt_string` to encrypt the keys using the vault key stored at `~/.ansible-personal-key` and the vault ID `personal`:
   ```bash
   uv run ansible-vault encrypt_string --vault-id personal@~/.ansible-personal-key --name github_token "$(cat /tmp/temp-regular-key | tr -d '\r\n')"
   uv run ansible-vault encrypt_string --vault-id personal@~/.ansible-personal-key --name github_homebrew_token "$(cat /tmp/temp-homebrew-key | tr -d '\r\n')"
   ```
3. Update the encrypted values under `github_token` and `github_homebrew_token` in [laptop.yml](file:///Users/ffarid/src/personal/self-config/ansible/vars/laptop.yml).
4. Update the live copies:
   * `~/.env` (Ansible does not manage it): set `GITHUB_TOKEN=` and `HOMEBREW_GITHUB_API_TOKEN=` from the same files (no `export`, no quotes; keep the file `0600`).
   * `~/.gitconfig` (managed by Ansible): re-render it from a dry run, then a real run. **Always pass `--limit` with the current machine** (`serenity` or `FRMPTMACFH396`, replace `<this-laptop>` below): both `[laptops]` entries use `ansible_connection=local`, so without it the other laptop's entry writes this machine's dotfiles too. The task has `diff: false`, so the default `--diff` (`ansible.cfg`) never prints the token.
     ```bash
     uv run ansible-playbook playbooks/laptop.yml --limit <this-laptop> --check -t zsh
     uv run ansible-playbook playbooks/laptop.yml --limit <this-laptop> -t zsh
     ```
5. Verify from a **fresh** shell: `gh auth status` and `gh api user`. Shells, terminal tabs, tmux panes and GUI apps (Claude.app included) started before the change keep the old `GITHUB_TOKEN`: `.zshenv` loads `~/.env` once per process tree (`DOTENV_LOADED`). Restart them, or test with `env -u GITHUB_TOKEN -u DOTENV_LOADED zsh -c 'gh auth status'`.
6. **Delete the temporary key files immediately** from local storage:
   ```bash
   rm -f /tmp/temp-regular-key /tmp/temp-homebrew-key
   ```
