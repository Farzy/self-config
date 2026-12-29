# OpenClaw Architecture & Operations Guide

This guide details the deployment, configuration, operational management, and troubleshooting for the **OpenClaw** server hosted on Scaleway.

---

## 1. System Overview & Architecture

* **Cloud Provider**: Scaleway (`PRO2-XXS` instance — 2 dedicated vCPU, 8 GiB, Debian Bookworm).
* **Hostname / Domain**: `claw.farzad.tech` (IP: `163.172.189.14`).
* **Web Gateway**: Nginx reverse proxy with TLS certificate managed by Certbot (Let's Encrypt), forwarding `https://claw.farzad.tech` to `http://127.0.0.1:3000`.
* **Runtime Environment**: Node.js 26.x (`node_26.x` APT repository). OpenClaw is installed in the `claw`-owned npm prefix `/home/claw/.npm-global` and runs as the systemd **user** unit `openclaw-gateway.service` of `claw` (lingering), which is what lets it update itself on request — see [4.4](#44-self-update-on-request).
* **Dedicated System Account**: User `claw` (`/home/claw`, default shell `/usr/bin/zsh`).
* **LLM Provider**: Anthropic Claude (`anthropic/claude-sonnet-5-6`, with `anthropic/claude-opus-5-5`, `anthropic/claude-opus-5-6` and `anthropic/claude-sonnet-5-5` allow-listed for on-demand use), routed through the `claude-cli` agent runtime (reuses a Claude Code login on the host instead of a separate API key — see [6.4](#64-claude-anthropic-model-via-claude-code-cli-reuse)), with optional Scaleway Generative APIs (`https://api.scaleway.ai/5e40a076-f4e5-4328-8052-1a543614ec45/v1`, supporting GLM 5.2, Qwen 3.6 Coder, and Mistral Small 3) available as an alternate provider.
* **Embeddings Provider**: Google Gemini (`gemini-embedding-001`) is still used for `memory.search` — unrelated to the chat model, kept for semantic memory indexing (see [4.2](#42-memory-search--knowledge-configuration)).
* **API Key Management**: Dedicated Gemini API key (embeddings only) and optional Scaleway API key stored encrypted with Ansible Vault in [ansible/vars/openclaw.yml](../ansible/vars/openclaw.yml). Claude auth uses a long-lived OAuth token (`CLAUDE_CODE_OAUTH_TOKEN`), also vault-encrypted.
* **Control Channels**:
  - **Telegram**: Stock `@openclaw/telegram` plugin connected in live long-polling mode using an encrypted bot token.
  - **Signal**: Integration using `@openclaw/signal` plugin and native `signal-cli` (`v0.14.9`), enforcing Direct Message pairing policy (`dmPolicy: "pairing"`).
* **Agent Skills Integration**: Automated cloning of Addy Osmani's `agent-skills` repository with workspace symlinks in `/home/claw/.openclaw/workspace/skills/`.

---

## 2. Infrastructure Operations (Scaleway)

The Scaleway server can be stopped to save costs when not in active use.

### Server Lifecycle Commands

* **List Servers**:
  ```bash
  scw instance server list
  ```
* **Start Server**:
  ```bash
  scw instance server start openclaw
  ```
* **Stop Server**:
  ```bash
  scw instance server stop openclaw
  ```

---

## 3. SSH Access & Port Forwarding (Port 18789)

### Connecting via SSH
Connect to the host using the SSH alias configured in `~/.ssh/config`:
```bash
ssh claw
```

### SSH Config & Port 18789 Local Forwarding
The SSH configuration for `claw` includes local port forwarding for port **18789**:
```sshconfig
Host claw claw.farzad.tech
  HostName claw.farzad.tech
  User debian
  LocalForward localhost:18789 localhost:18789
```

#### Why Port 18789 is Forwarded
* **Default OpenClaw RPC / Gateway Port**: OpenClaw uses port `18789` for native WebSocket RPC communications (`ws://127.0.0.1:18789`).
* **Security Scenarios**: Binding port 18789 locally over SSH allows local developer tools and CLI commands on your workstation to interact securely with the remote OpenClaw gateway daemon without exposing port 18789 publicly over the internet.

#### Harmless Address Conflict Warning
If you open a second SSH session to `claw` while a primary SSH session is active, SSH will output:
```text
bind [127.0.0.1]:18789: Address already in use
channel_setup_fwd_listener_tcpip: cannot listen to port: 18789
Could not request local forwarding.
```
*This warning is expected and harmless*: the first SSH connection is already forwarding port 18789, and your second session connects normally.

---

## 4. Provisioning & Deployment with Ansible

To deploy or update OpenClaw configuration on the server:

```bash
cd ansible
uv run ansible-playbook --diff --vault-id personal@~/.ansible-personal-key playbooks/openclaw.yml
```

### Key Ansible Roles & Templates
* **Playbook**: [ansible/playbooks/openclaw.yml](../ansible/playbooks/openclaw.yml)
* **Encrypted Vault Variables**: [ansible/vars/openclaw.yml](../ansible/vars/openclaw.yml)
* **OpenClaw Role**: [ansible/roles/openclaw_setup/tasks/](../ansible/roles/openclaw_setup/tasks/) — `main.yml` imports one file per concern: `user.yml`, `packages.yml`, `signal-cli.yml`, `gog.yml`, `secrets-env.yml`, `install.yml`, `credential-stores.yml`, `config.yml`, `service.yml`, `nginx.yml`, `gateway.yml`, `skills.yml`. The import order is the order the tasks ran in when this was a single file, and the ordering that matters is documented in each file's header.
* **Configuration Template**: [ansible/roles/openclaw_setup/templates/openclaw.json.j2](../ansible/roles/openclaw_setup/templates/openclaw.json.j2)
* **Systemd User Unit Template**: [ansible/roles/openclaw_setup/templates/openclaw-gateway.service.j2](../ansible/roles/openclaw_setup/templates/openclaw-gateway.service.j2)
* **Admin Wrapper Template**: [ansible/roles/openclaw_setup/templates/openclaw-admin.j2](../ansible/roles/openclaw_setup/templates/openclaw-admin.j2)
* **Service Wrapper Template**: [ansible/roles/openclaw_setup/templates/openclaw-svc.j2](../ansible/roles/openclaw_setup/templates/openclaw-svc.j2)
* **Secrets Environment Template**: [ansible/roles/openclaw_setup/templates/secrets.env.j2](../ansible/roles/openclaw_setup/templates/secrets.env.j2)
* **Nginx SSL Proxy Template**: [ansible/roles/openclaw_setup/templates/nginx.conf.j2](../ansible/roles/openclaw_setup/templates/nginx.conf.j2)

### 4.1 Systemd Secrets Externalization & Security Sandboxing

To protect API tokens and sensitive credentials from unauthorized process access or shell environment leaks, OpenClaw isolates credentials into a restricted secrets file and applies Systemd process sandboxing. Both the `EnvironmentFile=` and the sandboxing directives are in the drop-in `openclaw-gateway.service.d/10-hardening.conf`, not in the unit file itself, so that OpenClaw's updater accepts the unit ([4.4](#44-self-update-on-request), "Known issue: `SERVICE_DEFINITION_UNKNOWN`"):

#### 1. Secrets File Isolation (`/etc/openclaw/secrets.env`)
- Instead of declaring inline `Environment=` lines in unit files, sensitive variables (`OPENCLAW_GATEWAY_TOKEN`, `TELEGRAM_BOT_TOKEN`, `GEMINI_API_KEY`, `CLAUDE_CODE_OAUTH_TOKEN`, `GITHUB_TOKEN`, `GH_TOKEN`, `NOTION_API_TOKEN`, `SCALEWAY_API_KEY`, `OPENCLAW_HOOKS_TOKEN`) are templated into `/etc/openclaw/secrets.env`, the only place on the host where the role keeps them in plaintext. There is deliberately **no `ANSIBLE_VAULT_PASSWORD`** — see [4.5](#45-no-vault-password-on-the-host). `gh` no longer keeps its own login (the PAT copy in `~/.config/gh/hosts.yml` is removed; see [6.3](#63-github-personal-access-token-pat-integration)).
- **OpenClaw's own credential stores hold references only.** Besides `openclaw.json`, OpenClaw keeps auth profiles in SQLite (`state/openclaw.sqlite`, and a per-agent `agents/main/agent/openclaw-agent.sqlite`) and a generated `agents/main/agent/models.json`. Ansible cannot template those, so the role audits them on every converge with `openclaw secrets audit` (read-only, so it also runs in `--check` and the drift check reports residue). On findings, it fixes them the way OpenClaw documents:
  - it logs out every profile holding a plaintext key or token, plus profiles this repo does not manage (`openai:default` — no model in the config uses that provider);
  - it recreates the Claude profile `anthropic:manual` as a `tokenRef` to `CLAUDE_CODE_OAUTH_TOKEN`, from the committed plan [`files/secrets-plan.json`](../ansible/roles/openclaw_setup/files/secrets-plan.json) (references only), applied with `openclaw secrets apply`;
  - it deletes a `models.json` still holding a plaintext key (a generated cache; the gateway regenerates it with non-secret markers);
  - it then re-audits, and **fails the play unless `secrets audit --check` is clean**.

  Scaleway needs no profile: `models.providers.scaleway.apiKey` is already an env SecretRef in `openclaw.json`, and removing the old `scaleway:default` profile also removes the `REF_SHADOWED` finding it caused. Old `openclaw.json.bak*` / `*.clobbered*` copies that still hold a credential field as a plain string are deleted. They are matched on structure, so no secret value appears in the role.
- **No plaintext credentials in `openclaw.json`**: the gateway token, Telegram bot token and Scaleway API key are written as env SecretRefs (`{"source": "env", "provider": "default", "id": "OPENCLAW_GATEWAY_TOKEN"}`, …) that OpenClaw resolves from the service environment at startup. `openclaw.json` lives in the agent-readable state dir, and OpenClaw's updater and Doctor copy it into `openclaw.json.bak.*` and rollback snapshots — plaintext there would multiply with every update. Check with `sudo openclaw-admin secrets audit --check`.
- Directory `/etc/openclaw` is `root:claw` `0750`, file `/etc/openclaw/secrets.env` is `root:claw` `0640`. **Root-owned** so the agent cannot rewrite its own credentials or endpoints, and **outside `$HOME`** so it never lands in state backups, memory indexing or anything the agent syncs. **Group-readable by `claw`** because the gateway is a systemd *user* unit: `claw`'s user manager reads `EnvironmentFile=` itself (a system unit had PID 1 read it as root), as does OpenClaw's updater when it rebuilds the service environment.
- **What this does and does not protect** (OpenClaw's own position: SecretRefs are not a process-isolation boundary — see `docs/gateway/secrets/runtime-model.md` in the package). Any process running as `claw` can read every one of these values from the gateway's `/proc/<pid>/environ` (verified on this host: `kernel.yama.ptrace_scope=2` restricts ptrace *attach*, not same-uid `environ` reads), and the agent's own exec children inherit them. So the file mode was never what kept secrets from the agent while the gateway runs. The one real delta of making it `claw`-readable: the values stay readable while the gateway is stopped or crash-looping, when there is no live process to scrape — a small difference, and one the user-unit model requires. Protecting a credential *from the agent itself* takes OS isolation, sandboxed exec, or OpenClaw's egress proxy with protected store secrets — not file permissions.
- **Notion Integration (`NOTION_API_TOKEN` & `NOTION_API_VERSION`)**: Managed securely via Ansible Vault (`openclaw_notion_api_token` in `ansible/vars/openclaw.yml`) and injected into `/etc/openclaw/secrets.env` along with `NOTION_API_VERSION=2026-03-11` for Notion API integrations.
- `claw`'s systemd user manager loads `EnvironmentFile=/etc/openclaw/secrets.env` when it starts the `openclaw-gateway.service` user unit.
- **Running manual `openclaw` admin commands: always use `sudo openclaw-admin <cmd>`**, never a plain `sudo -u claw openclaw <cmd>`. The plain form now fails outright — sudo's `secure_path` does not include `claw`'s npm prefix — and even with a full path it would see none of the service environment: Doctor misreports normal config as broken (API keys unset), and anything that talks to the gateway has no token, since `openclaw.json` only references it as an env SecretRef. The wrapper (`/usr/local/bin/openclaw-admin`, templated from `openclaw-admin.j2`) runs the command as a transient unit in `claw`'s own user manager — `systemd-run --user --machine=claw@ --pipe --wait --property=EnvironmentFile=/etc/openclaw/secrets.env …` — rather than via sudo or a bash `source`:
  - systemd's `EnvironmentFile=` parser does no shell expansion or command substitution, so a secret containing `$`, a backtick or `$(...)` is read exactly as the gateway reads it, and nothing is ever `source`d as root;
  - the command gets `claw`'s runtime dir and user bus, which OpenClaw needs to inspect its `openclaw-gateway.service` user unit;
  - it runs the absolute path in `claw`'s prefix and **never as root** — that tree is writable by `claw`, so running it with root privileges would hand the agent a privilege escalation. For the same reason nothing puts `openclaw` on root's `PATH`.

  It also sets `OPENCLAW_SERVICE_REPAIR_POLICY=external`: the unit is authored by Ansible (root-owned, "sealed" from OpenClaw's point of view), so manual Doctor runs stay diagnostic-only for the service lifecycle — no reinstalling or rewriting the unit — while state and database checks still run, and stop/start stays with us. stdin is passed through (`--pipe`), so `… | sudo openclaw-admin models auth paste-token` works. See [§8](#8-service-management--troubleshooting) for the Doctor stop/fix/start sequence.

#### 2. Threat Model Defense & Harmonized Systemd Sandboxing
The systemd user unit's drop-in ([ansible/roles/openclaw_setup/templates/openclaw-gateway-hardening.conf.j2](../ansible/roles/openclaw_setup/templates/openclaw-gateway-hardening.conf.j2)) configures harmonized process sandboxing balancing security against Node.js runtime needs.

> **Compared with upstream** (checked 2026-10-30 against the 2026.10.9 docs and [openclaw-ansible](https://github.com/openclaw/openclaw-ansible)): neither the unit `openclaw gateway install` renders nor the official Ansible installer sandboxes the gateway. openclaw-ansible's `docs/security.md` says not to assume `NoNewPrivileges`, `PrivateTmp`, `ProtectSystem`, `ProtectHome` or `ReadWritePaths`; it relies on an unprivileged user, UFW, Tailscale, Docker agent sandboxes and `openclaw security audit`. The update docs only show `ReadWritePaths=… /tmp` for a hardened *system* unit. So this unit is stricter than anything upstream tests. Each incompatibility so far was found here and has since been fixed:
> - the 2026.9.6 temp-workspace ownership check under `PrivateUsers`, fixed upstream in fs-safe;
> - the private `/tmp` splitting `/tmp/openclaw` (`BindPaths=`, `TemporaryFileSystem=`).
>
> Keep the hardening, but when an update misbehaves, check these settings first.

> **Scope of this sandbox.** It contains the gateway process and whatever runs inside it by accident; it is not a boundary against a compromised agent. `claw` has linger and therefore its own user manager, so any code running as `claw` can start an unsandboxed process with `systemd-run --user` — which is exactly how the updater escapes the gateway's lifecycle. That was already true with the old system unit, since linger was enabled then too.
>
> **User units need `PrivateUsers=true` for any of this to apply.** An unprivileged user manager cannot create mount namespaces on its own, and systemd then **silently skips** every namespace-based setting — `ProtectSystem`, `TemporaryFileSystem`, `BindPaths`, `ProtectKernelTunables`, `ProtectHostname`… Verified on this host (systemd 252): without it, the root file system stays writable inside the unit and the journal only logs `namespace setup is prohibited … ignoring`. With it, `/` and `/proc/sys` are mounted read-only as intended (writes fail with `EROFS`, not just `EACCES`), and everything the updater needs — the user bus, `systemctl --user`, `systemd-run --user --scope`, journal reads — still works. Don't remove it without re-checking `/proc/<pid>/mountinfo`.
>
> **Requires OpenClaw ≥ 2026.9.7.** 2026.9.6 (`@openclaw/fs-safe` 0.18.1) walked the whole ancestry of every temp workspace root from `/` down and required each component to be owned by the effective uid or by uid 0. Inside the user namespace root is unmapped and shows as `nobody` (65534), so every claude-cli agent turn and memory-core narrative failed with `temp workspace directory has an untrusted owner` ([openclaw/openclaw#158854](https://github.com/openclaw/openclaw/issues/158854)). From 2026.9.6 to 2026.9.8 the unit ran without `PrivateUsers` and the settings that depend on it. fs-safe 0.21.0 ([openclaw/fs-safe#693](https://github.com/openclaw/fs-safe/pull/693)), pinned at 0.21.1 since 2026.9.7, trusts the host hierarchy when an ancestor's owner is unmapped, while still enforcing ancestor modes and a process-owned private root. A bare `withTempWorkspace()` run under `PrivateUsers=yes` prints an `FS_SAFE_UNMAPPED_TEMP_ANCESTOR` warning once per process, which is expected (the gateway itself does not surface it in the journal). Check before downgrading below 2026.9.7 or bumping fs-safe: `systemd-run --user -M claw@ --wait --pipe -p PrivateUsers=yes …` running `withTempWorkspace()` against `$TMPDIR` and `/tmp/openclaw` must pass.
>
> **`/tmp/openclaw` outside the unit.** OpenClaw hard-codes `/tmp/openclaw` as a temp root (logs, claude-cli skill staging) regardless of `TMPDIR`. The gateway unit bind-mounts the host's copy over its private `/tmp` (`BindPaths=/tmp/openclaw`, see [4.4](#44-self-update-on-request)), so the gateway, `openclaw-admin` and the updater all use the host's shared `/tmp`, emptied at every boot. `openclaw-admin` and an Ansible-driven update run unsandboxed through the user manager; an update requested from chat runs in a scope that inherits the gateway's mount namespace, and reaches the same directory through the bind mount. The gateway's logs and skill staging there therefore outlive the service, until the next reboot. Another local account (`debian`, `fastmail-mcp`) could create the directory there first, and OpenClaw would then refuse it (`untrusted owner`) or write into a directory it does not control. The role therefore reserves it with `/etc/tmpfiles.d/openclaw.conf` (`d /tmp/openclaw 0700 claw claw -`), which recreates it for `claw` at every boot, before the user manager starts, and re-asserts owner and mode if it already exists.

- **`PrivateUsers=true`**: Runs the gateway in a user namespace that maps only `claw`; required for the settings below. Other users' files appear as `nobody:nogroup`, but kernel access checks are unchanged (journal reads through `systemd-journal` still work).
- **`ProtectSystem=strict`**: Mounts root `/`, `/usr`, `/boot`, `/etc` as read-only filesystem paths to prevent OS file tampering.
- **`ReadWritePaths=/home/claw`**: Restricts writes to `/home/claw`, which holds everything the gateway legitimately writes: state, config, workspace, the npm prefix, the releases the updater installs (`~/.openclaw/git-install`) and its `TMPDIR` (`~/.cache/openclaw/tmp`).
- **`ProtectHome=false`**: Set to `false` to permit user `claw` to read and write its database, configuration, and workspace files under `/home/claw/`.
- **`TemporaryFileSystem=/tmp /var/tmp`**: Provides an isolated `/tmp` and `/var/tmp` (private tmpfs mounts) preventing token leakage in shared temporary folders. OpenClaw's hard-coded `/tmp/openclaw` is the one exception: it is bind-mounted back from the host (`BindPaths=/tmp/openclaw`) so update receipts stay valid across mount namespaces. OpenClaw's `TMPDIR` is `~/.cache/openclaw/tmp` instead, which survives the service stop in the middle of an update. This replaced `PrivateTmp=true`, whose host-backed directory systemd deletes on stop, which broke chat-requested updates — see the 2026-10-14 known issue in [4.4](#44-self-update-on-request).
- **`ProtectKernelTunables=true`**: Protects `/proc/sys`, `/sys`, and kernel variables from modification.
- **`ProtectControlGroups=true`**: Mounts control group hierarchies (`/sys/fs/cgroup`) as read-only.
  - **Not delegated (agent exec isolation off).** From 2026.12, OpenClaw can move the agent's exec commands into a child cgroup of the gateway (`cpu.weight=10`, an `io.max` budget per session), so a runaway command cannot starve the gateway. Its installer then wants `Delegate=yes` and `DelegateSubgroup=gateway` in the unit, and `sudo openclaw-admin update status` lists both as `outdated` drift. The role does not set them, because claw cannot use the feature yet:
    - `DelegateSubgroup=` needs systemd 254+, and claw runs Debian 12 (systemd 252);
    - claw's user manager is only delegated the `cpu memory pids` controllers, so `io.max` is not available to a user unit;
    - `ProtectControlGroups=true` keeps `/sys/fs/cgroup` read-only, so the gateway could not create its subgroup.

    The gateway logs `Agent exec isolation unavailable … Continuing with shared sampled memory protection` at startup and runs normally. Revisit after a move to Debian 13 (systemd 257): it would take both directives, `io` delegated to `user@.service`, and a `ProtectControlGroups=` mode that keeps the delegated subtree writable.
- **`ProtectHostname=true`**: Isolates UTS namespace to prevent modifications to system hostname or domain name.
- **`MemoryDenyWriteExecute=false`**: Set to `false` because the Node.js V8 engine requires W^X JIT (Just-In-Time) compilation memory allocations to execute.
- **`NoNewPrivileges=true`**: Set to `true` to prevent child processes from gaining elevated privileges via `setuid` binaries (user `claw` is unprivileged and has zero sudo access).
- **`RestrictRealtime=true`**: Prevents the service from acquiring realtime scheduling priorities to avoid CPU starvation attacks.
- **`RestrictSUIDSGID=false`** (deliberately off since 2026.9.5): systemd enforces this option with a seccomp filter on the mode argument of `open`/`openat`/`chmod`. `openat2()` passes its mode inside a struct seccomp cannot read, so the filter blocks `openat2()` entirely with `ENOSYS`. From 2026.9.5, OpenClaw's fs-safe layer defaults to native mode, which confines file access with `openat2(RESOLVE_BENEATH)` — race-free protection against `..` and symlink escapes for the agent's file tools — and fails closed on `ENOSYS`. With the option on, the gateway could not take its state lock and crash-looped (`openat2 beneath root: Function not implemented`). For an unprivileged uid already under `NoNewPrivileges=true`, the option only stopped `claw` from creating setuid-to-`claw` files, so native path containment is the better trade.
- **`LockPersonality=true`**: Locks execution domain to prevent personality switching.
- **Dropped with the move to a user unit**: `CapabilityBoundingSet=`, `AmbientCapabilities=`, `ProtectKernelModules=`, `ProtectClock=` and `ProtectKernelLogs=` make a user unit fail with `status=218/CAPABILITIES` — a user manager cannot drop capabilities. Nothing is lost: each works by removing capabilities, which an unprivileged `claw` process never holds, and `NoNewPrivileges=true` already prevents gaining any through setuid or file-capability binaries.
- **RAM Dump Protection (`kernel.yama.ptrace_scope = 2`)**: Configures kernel YAMA ptrace scope to admin-only (root with `CAP_SYS_PTRACE`), preventing unprivileged processes from attaching debuggers (`gdb`, `strace`) or inspecting `/proc/<pid>/mem` to extract in-memory tokens.


#### 3. Automated User Privilege Verification in Ansible
Ansible automatically asserts system user isolation during playbook execution:
- **Sudoers Cleanup**: Ensures `/etc/sudoers.d/claw` is absent.
- **Group Membership Assertion**: Verifies user `claw` is NOT a member of any privileged groups (`sudo`, `root`, `wheel`, `shadow`, `adm`, `disk`).
- **Sudo Access Check**: Executes `sudo -n -l -U claw` to verify that `claw` has no sudo privileges on the host.
- **Deliberate `systemd-journal` Exception**: `claw` IS added to the `systemd-journal` group so the agent can run `journalctl -u <service>` (e.g. to debug `openclaw` or `fastmail-mcp`) without sudo. This is an accepted trade-off: `systemd-journal` grants read access to the **full system journal** — all units, including sshd/PAM auth events, sudo invocations and kernel messages — chosen over granting `sudo` or the `adm` group. The grant is applied before the group snapshot so the deny-list assertion above validates the converged state.


#### 4.2 Memory Search & Knowledge Configuration

To leverage semantic search and long-term memory, OpenClaw includes memory plugins pre-integrated into your Ansible defaults:

* **Semantic Memory Search (top-level `memory.search`)**:
  - Configures OpenClaw's vector search pipeline using Google's modern embedding API.
  - Defaults are managed in Ansible via:
    - `openclaw_setup_memory_search_provider` (default: `"gemini"`)
    - `openclaw_setup_memory_search_model` (default: `"gemini-embedding-001"`)
    - `openclaw_setup_memory_search_extra_paths` (default: `["{{ openclaw_setup_home }}/.openclaw/workspace/farzad-wiki"]` to index your professional wiki).
  - It generates the standard `memory.search` block inside `openclaw.json` (moved from `agents.defaults.memorySearch` as of the 2026.8.1 schema — see [§8](#8-service-management--troubleshooting)), allowing the agent to dynamically index and retrieve matching historical contexts during conversation turns.

* **Memory Core (`plugins.entries.memory-core`)** — Dreaming retired in 2026.12.21:
  - Dreaming (the nightly 03:00 promotion of short-term signals into `MEMORY.md`) was **retired upstream in 2026.12.21**. During the update, Doctor deletes `plugins.entries.memory-core.config.dreaming` and the managed "Memory Dreaming Promotion" automation; existing `MEMORY.md` and notes stay in place. The role therefore no longer has `openclaw_setup_dreaming_enabled` and no longer renders the key.
  - The `memory-core` entry itself stays enabled, so switching back from Knowledge (below) still works.
  - With Knowledge selected, the replacement is its weekly "Knowledge Consolidation" scribe (Sunday 03:45), which OpenClaw schedules itself (Control UI, Knowledge → Scribes); it is runtime state, not managed by Ansible.

* **Memory Wiki (`plugins.entries.memory-wiki`)**:
  - Enables OpenClaw's structured memory wiki plugin, which maintains cross-linked long-term memory pages alongside `MEMORY.md`.
  - Managed in Ansible via `openclaw_setup_memory_wiki_enabled` (default: `true`).

**Knowledge as the memory provider (`openclaw_setup_knowledge_enabled`, default `true`, from 2026.11.10).** Enabled by default; the template renders `plugins.slots.memory = "knowledge"` when the pinned version is at least 2026.11.10. [Knowledge](https://docs.openclaw.ai/plugins/knowledge) is a bundled plugin that keeps agent memory as a linked local Markdown vault (people, projects, decisions, claims with retained source evidence), browsable in the Control UI sidebar, with local Git history. Only one plugin owns the memory slot, so it **replaces `memory-core`** while selected, and the docs list what it does not provide: the `memory_search` / `memory_get` tools and the `memory.search` embeddings (Gemini) with its `extraPaths`, and the file-oriented Memory UI. Retrieval is keyword-based (FTS5), not semantic. `memory-core` data is neither migrated nor deleted, and the settings above stay in the template, so setting `openclaw_setup_knowledge_enabled` back to `false` and converging restores the previous behavior (`memory-core`). The plugin is bundled and already present on 2026.11.7 (disabled); 2026.11.10 is a conservative floor, the release that introduced Knowledge in its notes and docs, not a hard technical requirement; a slot change hot-reloads without a gateway restart. Automatic recall (`recallGate`) is left off: in shadow mode its keyword scoring would send messages to the configured Decision provider. Verify after a converge with `sudo openclaw-admin plugins inspect knowledge --runtime --json`.

---

### 4.3 Config Writes & `OPENCLAW_CONFIG_READONLY`

Since the 2026.9.4 release, OpenClaw supports `OPENCLAW_CONFIG_READONLY=1`, which blocks the process's own config writers — `openclaw setup`, `openclaw configure`, `openclaw doctor --fix`, plugin install/update/uninstall/enable/disable, and mutating `openclaw update` flows — while leaving read-only commands (`config get`, `config file`, `config schema`, `config validate`) and ordinary runtime state untouched. It's meant for deployments where config is externally managed.

**It is off by default here, because it is incompatible with self-update.** A non-dry-run `openclaw update` asserts config writability before it does anything and refuses outright while the flag is set, and the update helper inherits the gateway's environment, so `update.run` from chat would be refused too. Ansible still owns `openclaw.json` — every converge re-renders it — but between converges OpenClaw may now write it, in practice when an update's Doctor pass migrates the schema. The weekly drift check surfaces any such difference, and [4.4](#44-self-update-on-request) covers reconciling it.

- **Toggle**: `openclaw_setup_config_readonly` (`ansible/roles/openclaw_setup/defaults/main.yml`, default `false`). Setting it to `true` freezes the install at its current version: Ansible can still bootstrap an absent install, but the role then refuses to upgrade one.
- **Where it's set**: as `Environment=OPENCLAW_CONFIG_READONLY=1` directly in [`openclaw-gateway.service.j2`](../ansible/roles/openclaw_setup/templates/openclaw-gateway.service.j2)'s `[Service]` block — **deliberately not** in `secrets.env.j2`, which `openclaw-admin` also loads: manual `doctor --fix` or `models auth paste-token` runs through it must never inherit the flag.

### 4.4 Self-Update on Request

OpenClaw can upgrade itself when you ask it to — "update yourself to the latest version" over Telegram or Signal, or **Update now** in the Control UI. Background auto-updates stay off (`update.auto.enabled: false` in `openclaw.json.j2`), so it never happens unprompted. The channel is `openclaw_setup_update_channel` (default `stable`).

**What makes it possible** — three things the previous deployment prevented:

1. **`claw` owns the install.** OpenClaw lives in the npm prefix `/home/claw/.npm-global` (`openclaw_setup_npm_prefix`, set in `~/.npmrc` by Ansible) instead of root's `/usr/lib/node_modules`, so the updater, which runs as `claw`, can manage it. Since 2026.12.19 that package is only the entry point; the releases themselves are under `~claw/.openclaw/git-install/` (see "Where releases live" below).
2. **It runs as OpenClaw's native service shape**: the systemd *user* unit `openclaw-gateway.service`, with the service identity markers `openclaw gateway install` writes (`OPENCLAW_SERVICE_MARKER`, `OPENCLAW_SERVICE_KIND`, `OPENCLAW_SYSTEMD_UNIT`). OpenClaw's updater only ever drives a user unit through `systemctl --user` — its code says outright "OpenClaw does not manage system-scope units" — and it treats a system unit named `openclaw-gateway.service` *or* `openclaw.service` as a conflicting owner that blocks activation. The role therefore removes the old `/etc/systemd/system/openclaw.service`.
3. **`OPENCLAW_CONFIG_READONLY` is off** (see [4.3](#43-config-writes--openclaw_config_readonly)).

The unit file itself is deployed **root-owned** in `~claw/.config/systemd/user/`. OpenClaw reads the unit from that exact path and treats one it does not own as a *sealed* definition: during an update it still stops, restarts and verifies the service, but OpenClaw's own code never rewrites the file. That held up to 2026.12.3; 2026.12.4 to 2026.12.16 failed the update on a sealed definition (`SERVICE_DEFINITION_SEALED [foreign-owner]`, known issue below); 2026.12.17 restores it. The seal is **advisory against OpenClaw, not a boundary against `claw`**: a user manager is controlled by its user, who can replace the file (the directory is theirs) or override it with drop-ins in `~/.config/systemd/user.control` — making the directory root-owned would not change that. Ansible re-asserts the unit on every converge, and the weekly drift check reports any change in between.

**What an update does** (OpenClaw's own updater — nothing custom here): the gateway hands `update.run` to a detached helper (`systemd-run --user --scope`) that stages the new package in a temporary prefix, validates it, and boots a canary on a *copy* of the config and SQLite state while the old gateway keeps serving. Only then does it stop the service, switch to the new release (up to 2026.12.3 by swapping the npm package), run the required Doctor migrations, restart and verify (`/readyz`, version handshake, channel readiness). A failed validation leaves the old gateway untouched. A failed activation rolls back automatically *if* the database schema and config are unchanged; otherwise it stops and reports. Follow a run with `sudo openclaw-admin update status` or the helper log path it prints. **Before a release you have doubts about, take a backup**: the updater's own snapshots are disposable, not a recovery point.

**Where releases live (since the 2026.12.21 update, 2026-12-26).** The 2026.12.19 updater no longer swaps the npm package. It installs each release in `~claw/.openclaw/git-install/releases/<id>/openclaw`, points the symlink `~claw/.openclaw/git-install/openclaw` at it, and leaves a marker (`.openclaw-launcher`) in the npm package, which from then on only forwards to `git-install/openclaw-launcher.mjs`. The launcher starts the selected release, gives a new one 20 minutes and two attempts to become ready, and otherwise switches back. Consequences:

- **Do not delete the npm package** in `~claw/.npm-global/lib/node_modules/openclaw`: the unit's `ExecStart` and the `openclaw` command both go through it, and it is the rollback target of the first converted update.
- **Its `package.json` is not the running version** (it still says 2026.12.19). Use `sudo openclaw-admin --version`, which is also what the role compares with `openclaw_setup_version`.
- The gateway is two processes, the launcher and its child. That is normal.
- `npm install --global openclaw@…` (the manual hop below) replaces the package and drops the marker, so the npm package runs itself again and the releases under `git-install/` are ignored until the next update.

**Known issue: the update hangs at `activating` when the gateway has `OPENCLAW_NO_RESPAWN` set.** The role used to export `OPENCLAW_NO_RESPAWN=1` and `NODE_COMPILE_CACHE` through `secrets.env`. The 2026.12.19 → 2026.12.21 update (2026-12-26, run `7cafa089-ee24-4017-be35-014cf08dfa62`) staged and validated the release, then asked the gateway to restart; with `OPENCLAW_NO_RESPAWN` it restarted *in the same process* (`restart mode: in-process restart (OPENCLAW_NO_RESPAWN)` in the journal) and came back on 2026.12.19, which kept serving while the updater waited. After 31 minutes a real restart, `sudo openclaw-svc restart`, started the prepared release: ready in about 30 seconds, first attempt, run `succeeded`. Before doing that, check that `~claw/.openclaw/git-install/releases/.trial` says `"phase": "pending"` and names the expected version. Upstream documents the problem ([Updating § Update never finishes or rolls back after 20 minutes](https://docs.openclaw.ai/install/updating#startup-tuning-blocks-updates)) and also wants `NODE_COMPILE_CACHE` out, because it can break the new release's readiness connection to the launcher. The role now sets neither; never add them back to `secrets.env` or the unit. Per upstream, current builds refuse such an update up front with `restart-unavailable` instead of hanging. A gateway started before this change keeps both variables until it restarts, so converge once before raising `openclaw_setup_version`. **Verified on claw (2026-12-29):** the first full update without both variables, 2026.12.21 → 2026.12.23 (run `f5eebd14-1b8c-4f2b-82e4-7d96dcdd4e8a`, requested from chat), went through `activating` and `restarting` to `succeeded` in about 90 seconds with about 23 seconds of downtime and no manual restart. Afterwards the gateway answered on 2026.12.23 with `PrivateUsers=yes` and `ProtectSystem=strict`, and `fastmail-mcp` returned 200 on `/healthz`.

**Disk space.** Before staging, the updater checks free space and refuses with `preflight-insufficient-space` when the disk is short. Each update leaves its downloads in `claw`'s npm cache, so every converge removes root's and `claw`'s npm caches ([6.4](#64-claude-anthropic-model-via-claude-code-cli-reuse)). Update runtimes the updater retains (`openclaw-update-runtime-*`, about 625–650 MB each) are never reclaimed, not even by `update cleanup --yes` (upstream [openclaw/openclaw#204150](https://github.com/openclaw/openclaw/issues/204150)). They can land in either the gateway's `TMPDIR` or the npm prefix, so list both: `sudo find ~claw/.cache/openclaw/tmp ~claw/.npm-global/lib -maxdepth 1 -name 'openclaw-update-runtime-*'` (`find`, not a shell glob: the admin account cannot read `claw`'s private `TMPDIR`, so a glob would not expand). Remove old ones by exact path, as `claw`, only while no update is running (`sudo openclaw-admin update status` shows no `activeRun`) and no process uses them (`sudo lsof +D <dir>` is empty); that is how claw's five older ones, and the one left by the 2026.12.3 update, were removed in December 2026. A chat update started while a converge is running can fail (`ENOENT`/`EINTEGRITY`) when the role removes the npm cache under it; the old release keeps serving, so just retry.

**Unit drift in `update status`.** `update status` compares the unit with the one OpenClaw's own installer would write. From 2026.12, `Delegate=`/`DelegateSubgroup=` show up as `outdated` ([4.1](#41-systemd-secrets-externalization--security-sandboxing), under `ProtectControlGroups=true`, explains why they are deliberately absent): the updater exempts them during an update, so that one needs no action. A custom directive in the **unit file itself** is different: from 2026.12.4 it is an `unknown-edit` that **blocks the update** (next paragraph). All custom directives (the `EnvironmentFile=` and the hardening of 4.1) therefore live in the drop-in `~claw/.config/systemd/user/openclaw-gateway.service.d/10-hardening.conf`, where the same check reports them as exempt `unknown-edit` entries (expected, no action).

**Known issue: `SERVICE_DEFINITION_UNKNOWN` fails the update at `validating`** (`Service definition inspection or backup failed; the definition was preserved: Error: Service.EnvironmentFile: Custom systemd Service.EnvironmentFile; not changed. Service.PrivateUsers: …`, claw, 2026-12-08, CI deploy 2026.12.3 → 2026.12.5, run 48096954391; the drop-in must reach the host *before* the version bump is deployed, because the role runs the updater before it deploys the unit). Staging completes, then validation refuses because the managed unit carries directives OpenClaw's installer would not generate; the report says "failed before anything changed" and the old release keeps serving. The same refusal hits any host with a hand-added directive in the unit (upstream [openclaw/openclaw#217120](https://github.com/openclaw/openclaw/issues/217120), `IOAccounting=yes`). Up to 2026.12.3 the same unit passed, so this is a 2026.12.4 behaviour change. The reconciler exempts directives that come from a systemd drop-in, so the role keeps the unit file close to the installer's output and puts the `EnvironmentFile=` and all sandboxing in `openclaw-gateway.service.d/10-hardening.conf` (template `openclaw-gateway-hardening.conf.j2`). Rules for it: `0755` directory and `0644` file, never group/world-writable (a writable drop-in directory is itself refused with `[unsafe-permissions]`, which looks unrelated). It is currently root-owned, which works up to 2026.12.3 and again from 2026.12.17; 2026.12.4 to 2026.12.16 fail one step later on file ownership (next known issue). **After deploying it, verify before the next update:** `openclaw update status --json` must list every `unknown-edit` with a `sourcePath` ending in `10-hardening.conf` and none with `openclaw-gateway.service`, and `systemctl --user show openclaw-gateway -p PrivateUsers -p ProtectSystem -p EnvironmentFiles` (as `claw`) must still show the sandbox. If an update still fails with this code, read `openclaw update status --json` for the offending `key` and `sourcePath` first.

*Verification (claw, 2026-12-18, after PR #239):* all 14 `unknown-edit` entries come from `10-hardening.conf` (`EnvironmentFile` is no longer flagged at all), and the effective sandbox is unchanged. Only the two `outdated` `Delegate`/`DelegateSubgroup` entries still point at the unit file. They do not block: in the 2026.12.15 reconciler (`service-reconciliation-*.mjs`), only `unknown-edit` settings outside the unit's own drop-in paths refuse the update, and `Service.Delegate*` is left out of the `outdated` keys it reconciles during an update.

**Fixed upstream in 2026.12.17; reaching it from 2026.12.3 needs a manual first hop (verified on claw, 2026-12-24): `SERVICE_DEFINITION_SEALED [foreign-owner]` failed the update (2026.12.4 to 2026.12.16).** On 2026-12-18 the role's 2026.12.3 → 2026.12.15 update (run `ab7415f0`) got past the drop-in check above, then failed at `validating`: `SERVICE_DEFINITION_UNKNOWN: Service definition refresh failed; the previous definition was left unchanged: Error: SERVICE_DEFINITION_SEALED: [foreign-owner] The loaded service definition directory "~/.config/systemd/user/openclaw-gateway.service.d" belongs to another account.` Nothing changed and 2026.12.3 kept serving. In the 2026.12.15 *target* package (`systemd-definition-mutation-*.mjs`), before refreshing the service definition the updater requires every unit file, drop-in directory and drop-in file to be owned by the account running it (`claw`); anything else is "sealed", and a sealed definition fails the update. The only exemption is the shared `service.d` directory. This contradicts OpenClaw's own `cli/update/how-updates-run.md` ("sealed or unverified definition-write authority skips metadata refresh"); reported upstream as [openclaw/openclaw#227552](https://github.com/openclaw/openclaw/issues/227552). Fixed by [#227674](https://github.com/openclaw/openclaw/pull/227674) (merged 2026-12-19, first released in 2026.12.17, still present in 2026.12.21): when the unit or drop-in belongs to another account, `openclaw update` leaves the definition untouched, warns and starts the new version. **The *installed* updater decides, as upstream says.** The 2026-12-24 converge (pin 2026.12.19, CI run `51577577336`) failed the same way from a 2026.12.3 host, and the error pointed at `service-reconciliation-*.mjs` in the installed package; the earlier reading above, that the target package's code refused, was wrong. Failed validation changed nothing (`downtimeMs: null`) but left a large npm cache, which the next converge removes. **Procedure for any host on 2026.12.16 or older:** (1) take a verified backup first; (2) from the admin account, `sudo openclaw-svc stop`, then `sudo -iu claw npm install --global --prefix /home/claw/.npm-global --no-fund --no-audit --allow-scripts=openclaw openclaw@<pin>` (same flags as the bootstrap task in `install.yml`), then `sudo openclaw-admin doctor --fix < /dev/null` (it runs the migrations but, with `OPENCLAW_SERVICE_REPAIR_POLICY=external`, leaves the service stopped), then `sudo openclaw-svc start`; (3) check that the gateway is running, `openclaw --version`, and the sandbox (`systemctl --user show openclaw-gateway -p PrivateUsers -p ProtectSystem -p EnvironmentFiles`); (4) converge: the role sees the installed version equal to the pin and does not update. The manual hop has no canary run, so the migrations happen on the live database: that is why the backup comes first. **Result on claw (2026-12-24):** 2026.12.3 → 2026.12.19; Doctor upgraded the agent database v43 → v48 (the shared state database was already at v42), wrote pre-migration SQLite backups next to both databases (`*.pre-startup-migration-*.bak`) and updated the `signal` plugin; the gateway came back on 2026.12.19 with `PrivateUsers=yes`, `ProtectSystem=strict` and the secrets `EnvironmentFile`; the unit and drop-in stayed root-owned (`nobody:nogroup` as seen from `claw`'s user namespace); `openclaw update status --json` lists every `unknown-edit` under `10-hardening.conf` and none under the unit file; `fastmail-mcp` answered `/healthz` with 200. **Verified (2026-12-26, run `7cafa089-ee24-4017-be35-014cf08dfa62`):** the first update started from a 2026.12.17+ install, 2026.12.19 → 2026.12.21, passed this step with `Sealed service definition left unchanged; it starts the new release.`, and the unit and drop-in stayed root-owned and unmodified. It then hung for an unrelated reason, `OPENCLAW_NO_RESPAWN` (known issue above). `update status` also keeps listing `Service.Delegate` and `Service.DelegateSubgroup` as outdated (the installer would add `Delegate=yes` and `DelegateSubgroup=gateway`); it does not block anything so far. The fallback is to make the unit and drop-in `claw`-owned. That costs little in security, because `claw` already owns `~/.config/systemd/user/` and can add drop-ins there. But the updater would then rewrite the base unit to its own output (adding `Delegate=yes`), so the role and the updater would keep changing it back and forth. **Reading Doctor's output after the manual hop:** run from the admin shell, Doctor prints `Claude auth: not logged in` because it lacks `CLAUDE_CODE_OAUTH_TOKEN`, which the gateway reads from `/etc/openclaw/secrets.env` (`claude auth status` without the variable also says `loggedIn: false`); do not run `claude auth login`. It also warns that `plugins.entries.memory-core` is configured while the memory slot is `knowledge`; the template keeps that entry on purpose, so that switching back from Knowledge works ([4.2](#42-memory-search--knowledge-configuration)).

**Chat acknowledgements are not results.** When the agent says the update "kicked off successfully", only the handoff has started; validation and the swap follow over the next few minutes. Check the outcome with `sudo openclaw-admin update status`. A failed validation leaves the old gateway serving (`downtimeMs: null`), and the report lands in `~claw/.openclaw/logs/support/openclaw-update-failure-*.json`.

**Known issue — the 2026.9.4 updater on this host.** Before swapping, the 2026.9.4 updater fingerprints the current package tree (about 546 MB, 36k files) under a hard, non-configurable 30 s budget (`MAX_SCAN_MS` in `update-runner-*.mjs`). With a cold page cache that scan takes about 19 s with native `sha256sum` alone on this 2-vCPU instance, and Node's per-file walk goes over the budget, so the swap fails with `Package rollback verification timed out` → `global-install-failed`. The live tree is left untouched. 2026.9.5 replaced the cap with the 20-minute runner timeout, so only the 9.4 → 9.5 hop is affected. Workaround for that hop: keep the tree in the page cache while the update runs (`find ~claw/.npm-global/lib/node_modules -type f -print0 | xargs -0 cat >/dev/null` in a loop), which brings the scan down to about 2 s.

**Known issue — the 2026.9.5 updater stops the gateway and never restarts it.** On 2026-09-24 a chat-requested 9.5 → 9.6 update staged the package fine, then timed out after 315 s taking its pre-swap read-only snapshot of `state/openclaw.sqlite` while the gateway was still serving (`SQLite read-only snapshot timed out … Stop the Gateway service … then retry`). By then it had already stopped the gateway; it refused the swap, marked the run `serviceRestartSafe: false`, and exited — leaving the service `inactive (dead)` with exit 0, so `Restart=always` did not apply, and the old package intact. Signs: gateway dead, `sudo openclaw-admin update status --json` showing an `activeRun` in phase `activating` whose driver PID no longer exists, and the helper log in `~claw/.cache/openclaw/tmp/openclaw-update-run-handoff-*/handoff.log`. Recovery:

```bash
ssh debian@claw "sudo systemctl --user -M claw@ start openclaw-gateway"  # old release, untouched
ssh debian@claw "sudo openclaw-admin update repair --yes"                # reconciles the abandoned run; its
                                                                          # Doctor step fails while the gateway runs — harmless
ssh debian@claw "sudo systemctl --user -M claw@ stop openclaw-gateway"
ssh debian@claw "sudo openclaw-admin backup create --output /home/claw/backups --verify"
ssh debian@claw "sudo openclaw-admin update --tag <version> --yes"      # with the gateway stopped: snapshot succeeds,
                                                                          # and the updater starts the gateway itself
```

Then bump `openclaw_setup_version` as below. If the same thing happens through the role's own upgrade path, the recovery is identical.

**Known issue — the 2026.9.8 updater refuses the next update after a successful one.** Every successful update leaves a completed activation receipt next to the install: `~claw/.npm-global/lib/node_modules/.openclaw.package-activation-<hash>.control/operation.sqlite` (`0600`, phase `anchor-retired`). During a run, the 2026.9.8 updater's runtime-retention step hard-links that file. Its `package-swap` step then finds two links instead of the one its safety check requires, and fails with `Package publication recovery permissions are unsafe` → `global-install-failed` (upstream [openclaw/openclaw#167283](https://github.com/openclaw/openclaw/issues/167283), [#167376](https://github.com/openclaw/openclaw/issues/167376)). Permissions and umask aren't involved. The failure is harmless: candidate validation has already passed, the swap is refused before the service stops, and the gateway keeps serving the old release. 2026.9.9's updater no longer links the receipt, but the update is driven by the *installed* release, so the 9.8 → 9.9 hop needs this workaround once (claw, 2026-10-08):

```bash
ssh debian@claw "sudo openclaw-admin update status --json"   # no activeRun
ssh debian@claw "sudo fuser ~claw/.npm-global/lib/node_modules/.openclaw.package-activation-*.control/operation.sqlite"  # nothing holds it
ssh debian@claw "sudo -u claw mkdir -p /home/claw/backups/update-receipts && sudo -u claw mv ~claw/.npm-global/lib/node_modules/.openclaw.package-activation-*.control /home/claw/backups/update-receipts/"
ssh debian@claw "sudo openclaw-admin update --tag 2026.9.9 --yes"   # ~5 min downtime during the swap
```

Keep the moved receipt on the same filesystem as a backup. The successful run writes a fresh receipt, which 2026.9.9 and later handle.

**Known issue — a receipt written in one mount namespace is refused in another** (`The previous package receipt is not safely replaceable.`, `global-install-failed`, claw, 2026-10-12). Each activation receipt records its authority database, `/tmp/openclaw/managed-update-handoffs.sqlite`, by device and inode, and the path is hard-coded (no `TMPDIR` or env override). The gateway unit had `PrivateTmp=true` at the time (now `TemporaryFileSystem=`, see the next issue), so an update started from chat (`update.run`) saw its own empty `/tmp/openclaw` (inode 40), while the receipt left by the CLI-driven 9.8 → 9.9 update pointed at the host's (inode 24). `package-swap` compares the two and refuses. Validation had passed and the gateway kept serving 2026.9.9. The unit now bind-mounts the host directory (`BindPaths=/tmp/openclaw`), so every update path, gateway, `openclaw-admin` or Ansible, records and checks the same inodes. The bind has no `-` prefix on purpose: the role re-creates the directory on every run, and a missing one fails the unit loudly instead of quietly bringing the bug back. Diagnose with `sudo stat -c %i /proc/$(sudo systemctl --user -M claw@ show -p MainPID --value openclaw-gateway)/root/tmp/openclaw` against `stat -c %i /tmp/openclaw`: they must be equal. If an older release's receipt still mismatches after the unit change, run the update once from `openclaw-admin` (host namespace) or move the receipt as above. Upgrades driven by the role itself always run in the host namespace, which is why bumping `openclaw_setup_version` is the supported way to apply 2026.10.2 (applied that way on claw, 2026-10-12; afterwards the gateway's `/tmp/openclaw` was the host's, inode 24). **Confirmed in practice on 2026-10-16:** a Control UI update, 2026.10.3 → 2026.10.4, went through `package-swap` and succeeded (run `586c72be`, about 3.7 min of downtime), after the gateway-driven 10.2 → 10.3 test below. With both unit fixes (`BindPaths=` and `TemporaryFileSystem=`), updates from chat or the Control UI work again; `openclaw_setup_version` was then raised to match (see "Reconciling with Ansible afterwards").

**Known issue — a chat-requested update stops the gateway and never restarts it** (`Update executor ownership is no longer current. | service-authority-revoked | … ENOENT: no such file or directory, lstat '/tmp/openclaw'`, claw, 2026-10-14, 2026.10.2 → 2026.10.3). The chat update helper is a `systemd-run --user --scope` started by the gateway, so it inherits the gateway's mount namespace. With `PrivateTmp=true` that namespace's `/tmp` is backed by a host directory, `/tmp/systemd-private-*-openclaw-gateway.service-*/tmp`, which systemd deletes when the service stops. Deleting it also detaches the `/tmp/openclaw` bind mount inside the namespace. So when the helper stopped the gateway to swap the package, its handoff database disappeared, the helper lost its executor lease and exited with `serviceRestartSafe: false`. The gateway was left `inactive (dead)` with exit 0, so `Restart=always` did not apply, and the old package was intact (activation phase `prepared`). Reproduced with a transient unit: the scope's `/tmp` turned into `…/tmp//deleted` and `/tmp/openclaw` vanished. The `SERVICE_DEFINITION_SEALED … belongs to another account` line logged in the same run is a harmless skipped policy refresh (up to 2026.12.3 and from 2026.12.17; in 2026.12.4 to 2026.12.16 the same message fails the update, see the `SERVICE_DEFINITION_SEALED [foreign-owner]` entry above), not the cause. The unit now uses `TemporaryFileSystem=/tmp /var/tmp`, a tmpfs with no host-side directory, which lives until the last process in the namespace exits; tested the same way, the scope kept `/tmp/openclaw` (host inode 24) after the stop. Signs and recovery are those of the 2026.9.5 issue above: the helper log is `~claw/.cache/openclaw/tmp/openclaw-update-run-handoff-*/handoff.log`; start the gateway, then run `sudo openclaw-admin update repair --yes` to reconcile the abandoned run. **Verified fixed** the same day: with the new unit, a gateway-driven update (`sudo openclaw-admin gateway call update.run`, the same in-namespace path as a chat request) took 2026.10.2 → 2026.10.3 through validating, activating, restarting and verifying to `succeeded`, with about 3 minutes of gateway downtime during the swap and the gateway restarted by the updater itself. Use that command to test a self-update without going through chat. The `openclaw.json` it left behind differed from the template only in whitespace (OpenClaw pretty-prints it); the next converge restores the compact rendering, which also triggers the `Restart openclaw` handler (a brief gateway restart, about 20 s).

Upgrading from a terminal works too and is the fallback to a chat `/update`; take a verified backup first. `doctor --fix` is still worth running in a stop window afterwards, because the update Doctor skips the agent-database path repair. `CLI cleanup failed: … Cannot find module` lines at the very end are noise from the old process after the package swap (exit code 0, run `succeeded`). To upgrade: bump `openclaw_setup_version` and run the role, or run `sudo openclaw-admin update --tag <version> --yes` on the host and **then bump the pin**. Otherwise the next converge fails on the "newer than pin" assertion (see "Reconciling with Ansible afterwards"). The pin bump applies after a chat `/update` too.

**`models auth list` needs the gateway stopped since 2026.10.10.** It now refuses with `requires exclusive offline state ownership`, even though it only reads. The role therefore reads profile ids from `models status --json`, and for a manual check use `models status` too. `models auth logout` goes through the same admission code and failed the 2026-11-28 deploy (run 46160634760) on a leftover plaintext `anthropic:default` profile. The role now stops the gateway just before the logout, only when a profile has to be removed and the user unit exists, and starts it again in an `always` section, only if this play stopped it (the `Restart openclaw` handler restarts it once more after the config render). A converge that has nothing to remove never stops the gateway.

**Run `openclaw-admin` with stdin closed when it isn't interactive.** The wrapper uses `systemd-run --pipe`, which forwards stdin to the command. Over a non-interactive or backgrounded `ssh` session whose stdin stays open, `update status`, `update repair` and `doctor` can block indefinitely. Use `ssh -n` or `< /dev/null`. For long maintenance windows, run the steps detached on the host (`nohup … < /dev/null > log 2>&1 &`; `nohup` only redirects stdin when it is a terminal, so over `ssh` it must be closed explicitly) so a sleeping or disconnected client can't interrupt them midway.

Doctor never removes the retained pre-migration snapshots (`.openclaw.package-backup-*.databases` and `*.pre-startup-migration-*.bak`) or the previous package kept under `.openclaw.package-activation-*`. `openclaw update cleanup --dry-run` lists what it would retire; `--yes` deletes them permanently, so take a verified backup first.

**Known issue — 2026.11.7+ refuses automations without a recorded inference account.** (`Automation has no recorded inference account. Runtime claude-cli would run anthropic/claude-sonnet-5-5 with stored account anthropic:manual`, claw, 2026-11-24, after 2026.11.3 → 2026.11.7). The 2026.11.8 to 2026.11.11 changelogs do not announce a removal of the requirement (2026.11.10 only lets you edit an automation to pick a native Claude CLI login even when it already has a stored inference account), so confirm on the host after upgrading. Every automation (cron job) of the `main` session lane with a `systemEvent` payload failed at start with `Session event execution failed` (daily weather, e-mail triage, workspace backup, wiki sync, release watch), silently apart from a Telegram failure notice per run. The remedy the log suggests does not work for these jobs: `sudo openclaw-admin automations edit <id> --model …@anthropic:manual` rejects a `systemEvent` job (`payload.kind="agentTurn" requires message`, or `Choose at most one payload change` when the text is passed too), the `automations` tool drops `payload.model` on a `systemEvent` job, and `doctor --fix` ran cleanly but recorded nothing (run from a separate `systemd-run --user` unit with a bare `PATH`, not through the wrapper). Doctor also refuses to run from inside the gateway process tree, e.g. from an agent shell (`Doctor could not enter maintenance`); `sudo openclaw-admin doctor --fix` already runs it as a separate transient user unit with the service environment (stdin closed, see above), so use that, then start the gateway with `sudo openclaw-svc start` (Doctor leaves the service lifecycle to us). What fixed it: recreate each job as an `isolated` `agentTurn` with `payload.model = anthropic/claude-sonnet-5-5@anthropic:manual` and the same schedule, prompt and Telegram `announce` delivery, test it, then disable the old one. Jobs live in the gateway state, not in `openclaw.json`, so there is nothing to template here — and the model is now **pinned per job**: after changing `openclaw_setup_model` or renaming the `anthropic:manual` profile, edit these jobs' `payload.model` as well (list them with `sudo openclaw-admin automations list`), because the role will not flag it. Check after any update that moves the model or the account, by running one recreated job and then `ssh claw@claw "journalctl --user -u openclaw-gateway --since -1d | grep 'inference account'"` (it only shows anything when run as `claw`, so an empty result from another account proves nothing).

**Reconciling with Ansible afterwards.** `openclaw_setup_version` is a **minimum**, not an exact pin:

| Installed vs `openclaw_setup_version` | What the role does |
|---|---|
| absent | Bootstraps it with `npm install --global --prefix … openclaw@<pin>` as `claw` (first install only). |
| older | Upgrades through the same updater the agent uses — `openclaw update --tag <pin> --yes --json`, run as a transient unit in `claw`'s user manager — then **waits** for the run to finish (polling `openclaw update status --json`, up to 30 min) and fails unless it succeeded at the pinned version. The wait is required: with a managed service, `openclaw update` hands off to a detached helper even when started from a terminal and returns immediately. So bumping the pin in the repo is also a supported way to upgrade. |
| equal | Nothing. |
| **newer** | **Fails the play** with a message telling you to bump the pin. |

The last row is deliberate. After a self-update the new release may have migrated the SQLite state and the `openclaw.json` schema (the 2026.8.1 release did — see [§8](#8-service-management--troubleshooting)). Re-rendering the old template, or downgrading the package, could then crash-loop the gateway, and OpenClaw warns that downgrades across a state migration are unsafe. So after asking OpenClaw to update itself:

1. Set `openclaw_setup_version` to the new version (`sudo openclaw-admin --version`).
2. Run `ansible-playbook playbooks/openclaw.yml --check --diff -t openclaw`. Any `openclaw.json` diff is a migration the updater applied: port it into `openclaw.json.j2`. That includes new `meta.migrations.*` markers, which the template mirrors so a converge doesn't make Doctor treat completed migrations as pending again; `meta.lastTouchedVersion` follows the pin automatically. Don't use `--diff` in CI logs — see [docs/ci-ansible.md](ci-ansible.md).
3. Converge, and commit the bump.

Until step 1 is merged, the weekly drift check goes red on that assertion — which is the intended signal that the repo lags the host.

**First cutover from the old system unit** (one-time; about 30 seconds of gateway downtime). The role bootstraps the new install while the old gateway still runs, then stops and removes `openclaw.service`, starts `openclaw-gateway.service`, and finally uninstalls the old root-owned copy under `/usr/lib/node_modules`. Afterwards:

```bash
ssh claw "sudo systemctl --user -M claw@ status openclaw-gateway"
ssh claw "sudo openclaw-admin gateway status --deep"      # managed user service, owned by this install
ssh claw "sudo openclaw-admin update --dry-run --json"     # update admission works (no change made)
ssh claw "sudo openclaw-admin secrets audit --check"       # no plaintext residue
```

To back out, check out the previous revision of this repo and converge it: that reinstalls the system unit and the root-owned package. First run `sudo systemctl --user -M claw@ disable --now openclaw-gateway`, so the two don't fight over port 18789.

### 4.5 No Vault Password on the Host

Until 2026-09-19 the role injected the Ansible Vault password into the gateway environment as `ANSIBLE_VAULT_PASSWORD`, so the agent could run Ansible on the box. That was the largest leak risk on the host: a single vault ID (`personal`) protects **every** `!vault` value in this public repository — `vars/laptop.yml` (18), `vars/openclaw.yml` (13), `vars/minecraft.yml` (6) and the microk8s role defaults — including every past commit. One successful prompt-injection exfiltration of that one value would have exposed all of them, offline and permanently.

Nothing the agent does needs it any more:
- its `config-drift-checker` skill decrypted `vars/openclaw.yml` only to compare secret values inside `openclaw.json`, which holds SecretRefs since #138. The script already runs without a password;
- its `self-config-development` skill only lints and syntax-checks, which CI does with a placeholder password;
- deploys go through the approval-gated `ansible-deploy.yml` workflow, not the agent.

The role therefore no longer ships the password, and it removes the stray `~claw/.ansible-personal-key` file. That file was not the current password: a 2026-09-19 check across the repository's history decrypted none of the 35 distinct vault blobs it sampled (the first block of every version of every vault-bearing file under `ansible/`). That sample is not all 51 values present today, but a password that opens none of 35 blobs spanning the history is not a vault password for this repository.

**Rekeyed on 2026-09-20**, after this change was converged, so the new password never reached the host. All 51 vault values in the repository were re-encrypted: the 12 fully encrypted files under `roles/laptop_setup/` and the 39 inline `!vault` values in `vars/laptop.yml` (18), `vars/openclaw.yml` (13), `vars/minecraft.yml` (6) and `roles/microk8s/defaults/main.yml` (2).

Worth knowing if this is ever repeated: **`ansible-vault rekey` only handles fully encrypted files.** Inline `!vault` values have to be decrypted and re-encrypted individually, preserving each block's indentation, which is what [`scripts/rekey-vault.py`](../scripts/rekey-vault.py) does (decrypt with the old secret through `VaultLib`, re-encrypt with the new one, compare sha256 digests of the plaintext before and after, and confirm the old password no longer decrypts anything).

To rotate again:

```bash
# 1. write the new password somewhere temporary, e.g. ~/.ansible-personal-key.new
# 2. fully encrypted files:
cd ansible
uv run ansible-vault rekey --vault-id personal@~/.ansible-personal-key \
  --new-vault-id personal@~/.ansible-personal-key.new \
  roles/laptop_setup/files/ssh/* roles/laptop_setup/files/ai/* roles/laptop_setup/templates/ssh/config
# 3. inline values, or simply both steps at once (from the repository root):
uv run python scripts/rekey-vault.py --new-key ~/.ansible-personal-key.new
# 4. activate: mv ~/.ansible-personal-key.new ~/.ansible-personal-key
# 5. commit and push the rekeyed files, then immediately update the
#    ANSIBLE_VAULT_PASSWORD repository secret used by
#    .github/workflows/ansible-deploy.yml
```

Step 5 opens a failure window: pushing to `main` triggers that workflow's check-mode drift run (and the weekly `cron`), which cannot decrypt anything until the repository secret holds the new password. Re-run it once the secret is updated.

**Accepted risk:** rekeying does not protect history. The old password was present in the agent's environment and in `~claw/.zsh_history`, and the vault values in past public commits remain decryptable with it — including the SSH CA private keys, `azure-farzad.pem`, the GitHub PATs, the Telegram bot token and the Scaleway key. The owner's decision (2026-09-20) was to rekey only, judging the old password not to have left the host, and to accept that exposure rather than rotate. Rotating any individual secret later closes its exposure; the OpenClaw ones are the most exposed, since they were also present in plaintext on the host.

---


## 5. System User, Shell & Tooling Environment

### 5.1 Dedicated `claw` User & SSH Key Authorization
- The service runs under a dedicated system user `claw` (`/home/claw`).
- Personal SSH public key authorization for `claw` is managed via Ansible Vault (`openclaw_setup_ssh_key` in `ansible/vars/openclaw.yml`) and deployed using `ansible.posix.authorized_key`.

### 5.2 Zsh Shell, Dotfiles & OpenClaw Autocompletion
- **Default Shell**: `claw` user is configured with `/usr/bin/zsh` and Oh My Zsh.
- **Dotfiles**: Standard dotfiles (`.zshenv`, `.zshrc`, `.bashrc`, `.profile`, `.gitignore_global`, `.gitconfig`), templated from the `master_setup` role, are deployed to `/home/claw/` by `openclaw_setup` (`tasks/user.yml`). `.zshenv` exports `GITHUB_TOKEN`/`GH_TOKEN` for every zsh of the account (see [6.3](#63-github-personal-access-token-pat-integration)); its `~/.env` loader is a no-op here, since `claw` has no `~/.env`.
- **Zsh Autocompletion**: `.zshrc` automatically loads OpenClaw CLI completion dynamically:
  ```zsh
  if command -v openclaw &> /dev/null; then
      eval "$(openclaw completion --shell zsh)"
  fi
  ```

### 5.3 Modern CLI Tools & Short-Name Symlinks
The server includes modern CLI tools configured with standard short names:
* `bat` -> `/usr/bin/batcat` (`/usr/local/bin/bat`)
* `fd` -> `/usr/bin/fdfind` (`/usr/local/bin/fd`)
* `rg` -> `/usr/bin/rg` (`ripgrep`)

### 5.4 Python & Package Managers
* **`uv`**: Installed system-wide at `/usr/local/bin/uv` for fast Python package management.
* **`gh`**: GitHub CLI installed via official GitHub APT keyring and authenticated for user `claw`.

### 5.5 Google Workspace CLI (`gog`)
* **`gog`**: Installed via versioned GitHub release download (checksum-verified against the release's `checksums.txt`), extracted to `/opt/gogcli-<version>/`, and symlinked to `/usr/local/bin/gog` — same pattern as `signal-cli` above. The pinned version lives in `openclaw_setup_gog_cli_version` (`ansible/roles/openclaw_setup/defaults/main.yml`). OAuth account authorization is provisioned non-interactively from vault-encrypted secrets — see [6.6](#66-gog-google-workspace-cli-oauth-setup). The `skills.entries.gog.enabled` flag in `openclaw.json` (gating whether the agent actually invokes the `gog` skill) is templated on whether `openclaw_gog_refresh_token_export_json` is defined, so the skill only turns on once an account is actually authorized.

---

## 6. Control Channels & Integration Workflows

### 6.1 Telegram Control Channel Setup

1. **Create a Bot via @BotFather**:
   - Open Telegram and search for `@BotFather`.
   - Send `/newbot` and follow instructions to choose a Bot Name and Username.
   - `@BotFather` will output an HTTP API Bot Token (e.g. `123456789:ABCdefGhIJKlmNoPQRsTUVwxyZ`).

2. **Encrypt Bot Token with Ansible Vault**:
   Save the token temporarily to `/tmp/temp-telegram-bot-token` on your laptop, then encrypt it:
   ```bash
   cd ansible
   uv run ansible-vault encrypt_string --vault-id personal@~/.ansible-personal-key --name openclaw_telegram_bot_token "$(cat /tmp/temp-telegram-bot-token)"
   rm -f /tmp/temp-telegram-bot-token
   ```
3. **Append to Vault Variables & Deploy**:
   Append the encrypted block to [ansible/vars/openclaw.yml](../ansible/vars/openclaw.yml) and re-deploy:
   ```bash
   uv run ansible-playbook --diff --vault-id personal@~/.ansible-personal-key playbooks/openclaw.yml
   ```

4. **Pair Telegram DM**:
   - Open Telegram and start a chat with your new bot.
   - Send a message to the bot.
   - The bot will reply with a 6-character pairing code.
   - Approve the code on the server:
     ```bash
     ssh claw "sudo openclaw-admin pairing approve <CODE>"
     ```

5. **Allow-list**:
   `openclaw_setup_telegram_allow_from` (default `[]`, set in [ansible/vars/openclaw.yml](../ansible/vars/openclaw.yml)) is rendered as `channels.telegram.allowFrom` and `groupAllowFrom`. It holds Telegram sender ids only (`telegram:<id>`); the play fails if it holds anything else. Owners are configured separately, see [6.2](#62-signal-control-channel-setup) step 4.

---

### 6.2 Signal Control Channel Setup

1. **Link Signal CLI**:
   To link a Signal account (secondary device or new number):
   ```bash
   ssh claw "sudo -u claw signal-cli link -n 'OpenClaw'"
   ```
   Scan the displayed QR code using the Signal mobile app (**Settings > Linked Devices**).

2. **Verify Signal Channel**:
   Check channel readiness and status:
   ```bash
   ssh claw "sudo openclaw-admin channels status"
   ```

3. **DM Pairing Procedure**:
   OpenClaw enforces a pairing policy for direct messages:
   - Send an initial Direct Message to your Signal bot.
   - The bot will reply with a 6-character pairing code.
   - Approve the pairing request on the server:
     ```bash
     ssh claw "sudo openclaw-admin pairing approve <CODE>"
     ```

4. **Owners (all channels)**:
   `openclaw_setup_owner_allow_from` (default `[]`) is rendered as `commands.ownerAllowFrom`, the channel-agnostic owner list, so it mixes channels (`telegram:<id>`, `signal:<number>`). It is deliberately separate from `openclaw_setup_telegram_allow_from`: that list used to feed `commands.ownerAllowFrom` too, which is how a Signal id once ended up in the Telegram allow-lists. Being allowed to chat on a channel does not make someone an owner, so the two lists are not derived from each other.

---

### 6.3 GitHub Personal Access Token (PAT) Integration

To allow OpenClaw agents to interact securely with private GitHub repositories:

1. **Create a Fine-Grained PAT on GitHub**:
   - Go to **GitHub Settings > Developer Settings > Personal Access Tokens > Fine-grained tokens**.
   - Select your user account and choose **Only select repositories**.
   - Grant minimal necessary permissions (`Contents: Read/Write`, `Pull requests: Read/Write`, `Issues: Read/Write`).

2. **Encrypt the PAT with Ansible Vault**:
   Save the token to a temporary file on your Mac, encrypt it, and remove the temp file:
   ```bash
   cd ansible
   uv run ansible-vault encrypt_string --vault-id personal@~/.ansible-personal-key --name openclaw_github_pat "$(cat /tmp/temp-github-pat | tr -d '\r\n')"
   rm -f /tmp/temp-github-pat
   ```

3. **Append to Vault Variables & Deploy**:
   Append `openclaw_github_pat` to [ansible/vars/openclaw.yml](../ansible/vars/openclaw.yml) and deploy:
   ```bash
   uv run ansible-playbook --diff --vault-id personal@~/.ansible-personal-key playbooks/openclaw.yml
   ```
   Ansible injects `GITHUB_TOKEN` and `GH_TOKEN` into the gateway environment (`secrets.env`). `gh` — and `git`, through the `gh auth git-credential` helper in `.gitconfig` — reads `GH_TOKEN` from there, so there is deliberately **no `gh auth login`**. That command stored a second plaintext copy of the PAT in `~claw/.config/gh/hosts.yml`, and the role now removes it.

   All zsh shells for that user — interactive (`ssh claw@claw`) and non-interactive (`ssh claw@claw '<cmd>'`, or any tool's exec sandbox such as Claude Code's) — get the same credential from `.zshenv`, which reads `GITHUB_TOKEN`/`GH_TOKEN` out of `/etc/openclaw/secrets.env` at startup (guarded on the user with zsh's built-in `$USERNAME`, so other accounts pay no fork; deployed by `openclaw_setup`'s dotfiles loop). It lives in `.zshenv` rather than `.zshrc` specifically because `.zshenv` is sourced for every invocation, not just interactive ones. So `gh auth status` reports being logged in through `GH_TOKEN`, with no token written to any dotfile, in either shell mode.

---

### 6.4 Claude (Anthropic) Model via Claude Code CLI Reuse

OpenClaw's primary model runs on Anthropic Claude, routed through the bundled `claude-cli` agent runtime (`ansible/roles/openclaw_setup/templates/openclaw.json.j2` → `agents.defaults.models["{{ openclaw_setup_model }}"].agentRuntime.id`). This reuses a Claude Code login on the `claw` host and bills against your Claude subscription (Pro/Max/Team/Enterprise) instead of pay-as-you-go Anthropic API credits. `claude` (the Claude Code CLI) is installed globally via npm by the `openclaw_setup` role, resolving to `/usr/bin/claude`, so no systemd `PATH=` override is needed. The gateway resolves `claude` through its `PATH`, which lists `claw`'s own npm prefix first, so the role also **removes any Claude Code CLI installed in `~claw/.npm-global`**. One appeared on 2026-10-04 (an `npm i -g` as `claw`, most likely by the agent). It silently shadowed `/usr/bin/claude`: it wasn't covered by the update policy below and the agent could overwrite it. OpenClaw has no config key for the binary path; only a wrapper backend plugin could set one. The role always installs the **latest** release (`state: latest`): the install is root-owned and never updates itself, and a stale CLI cannot serve newer models. Claude Code 2.1.222 rejected `claude-opus-5-5` (`API Error: 400 … version 2.1.280 or newer is required`). Each converge therefore upgrades it whenever a new release is out, and the task shows up as changed in `--check` runs and in the weekly drift check. To test the installed CLI against a model directly: `ssh debian@claw "sudo systemd-run --user -M claw@ --pipe --wait -p EnvironmentFile=/etc/openclaw/secrets.env claude -p --model <model> 'Reply with exactly: OK'"`.

1. **Generate a long-lived OAuth token** (on your laptop, where you already have a browser-authenticated `claude` login):
   ```bash
   claude setup-token
   ```
   This opens a one-time browser authorization flow and prints a token (`claude_oauth_...`) to the terminal. It is **not** saved anywhere by the CLI — copy it immediately.

2. **Encrypt the token with Ansible Vault**:
   ```bash
   cd ansible
   uv run ansible-vault encrypt_string --vault-id personal@~/.ansible-personal-key --name openclaw_claude_code_oauth_token "<paste-token-here>"
   ```

3. **Append to Vault Variables & Deploy**:
   Append the encrypted block to [ansible/vars/openclaw.yml](../ansible/vars/openclaw.yml) and re-deploy:
   ```bash
   uv run ansible-playbook --diff --vault-id personal@~/.ansible-personal-key playbooks/openclaw.yml
   ```
   The role installs `@anthropic-ai/claude-code` globally and injects `CLAUDE_CODE_OAUTH_TOKEN` into `/etc/openclaw/secrets.env` (`root:claw`, `0640`), which `claw`'s user manager loads for the gateway — same pattern as `GEMINI_API_KEY` and `GITHUB_TOKEN` ([4.1](#41-systemd-secrets-externalization--security-sandboxing)). The CLI is upgraded to the latest release on every converge. Every converge then removes root's and `claw`'s npm caches (`~/.npm/_cacache`, what `npm cache clean --force` deletes): npm never prunes them, and the tarballs from the CLI upgrades (root) and OpenClaw's own updates (`claw`) had grown to several GB by December 2026, enough to make OpenClaw's updater refuse with `preflight-insufficient-space`.

4. **The auth profile (required — the env var alone is not enough; automated by the role)**:
   `agentRuntime.id: "claude-cli"` on its own does **not** give OpenClaw a usable Anthropic credential. OpenClaw's own "CLI reuse" verification path (`openclaw models auth login --provider anthropic --method cli`) needs an interactive TTY to confirm the host's `claude` login — impossible on a systemd-managed headless box, and it fails with `Error: models auth login requires an interactive TTY`. Without a registered profile, `openclaw models auth list` shows `Profiles: (none)` and every request silently falls through the whole fallback chain (Gemini, then Scaleway) — Claude is configured as primary but never actually gets called.
   The role creates that profile, `anthropic:manual`, as a **`tokenRef`** to `CLAUDE_CODE_OAUTH_TOKEN` by applying the committed plan [`files/secrets-plan.json`](../ansible/roles/openclaw_setup/files/secrets-plan.json) with `openclaw secrets apply` ([4.1](#41-systemd-secrets-externalization--security-sandboxing)). The profile stores a reference, never the token. **Don't use `models auth paste-token`** any more: it stores the token in plaintext, and the next converge would log that profile out and recreate the reference. The non-secret pointer `auth.profiles.anthropic:manual = {"provider": "anthropic", "mode": "token"}` stays templated in `openclaw.json.j2` (gated on `openclaw_setup_claude_cli_enabled`).

5. **Whitelist the token through OpenClaw's own subprocess env sanitization (required — steps 1–4 alone still silently fall back to Gemini)**:
   OpenClaw hard-codes `CLAUDE_CODE_OAUTH_TOKEN` into `CLAUDE_CLI_CLEAR_ENV` (`extensions/anthropic/cli-shared.ts` in the npm package) and strips it — along with every other Anthropic auth env var — before spawning the `claude` CLI subprocess for every `claude-cli` turn. This is deliberate: OpenClaw's docs say it "never forwards a copied token for this path," so the CLI is expected to already be natively logged in on the host via its own persisted credentials. A systemd-managed headless box has no such interactive login to reuse, so without this step every `claude-cli` turn fails with `error=FailoverError` / `detail=Not logged in · Please run /login` (visible in `journalctl _SYSTEMD_USER_UNIT=openclaw-gateway.service`) and falls straight through to Gemini — invisibly, since the gateway logs "model configured, enabled automatically" at startup regardless. There's a documented escape hatch: `OPENCLAW_LIVE_CLI_BACKEND_PRESERVE_ENV`, a comma/space-separated allowlist of env vars to preserve despite `clearEnv`. `secrets.env.j2` sets `OPENCLAW_LIVE_CLI_BACKEND_PRESERVE_ENV=CLAUDE_CODE_OAUTH_TOKEN` whenever the token is defined — no separate action needed beyond deploying.

6. **Verify — with an actual live call, not just a status check**:
   `openclaw models status` (expect an `anthropic:manual=…` profile label; `models auth list` needs the gateway stopped since 2026.10.10) and its `Runtime auth: ... status=usable` line both look green even when the subprocess env-stripping bug above is still active — they only confirm a profile *exists*, not that a `claude-cli` turn actually succeeds. Likewise `status --deep`'s "Model selection" table reflects each session's *last actual turn*, so a session shown on a fallback model may just predate a fix. The only real proof is a completed turn with no fallback:
   ```bash
   ssh claw "sudo openclaw-admin agent --session-key agent:main:verify --message 'reply with exactly: OK' --model anthropic/claude-sonnet-5-6 --json" \
     | python3 -c "import json,sys; r=json.load(sys.stdin)['result']; print(r['payloads'][0]['text']); print(r['meta']['systemPromptReport']['provider'])"
   # expect: OK / claude-cli  (not a google/* fallback)
   ```
   Or just send a real message through Telegram/Signal and check which model answered.

**Token lifecycle**: `claude setup-token` tokens are long-lived (weeks to months) but not permanent. If OpenClaw's model calls start failing with auth errors, regenerate with `claude setup-token` and redeploy steps 2–3. Because the profile is a reference to `CLAUDE_CODE_OAUTH_TOKEN`, the new value in `secrets.env` is picked up on the gateway restart the deploy triggers; nothing else needs repeating. Step 5 (`OPENCLAW_LIVE_CLI_BACKEND_PRESERVE_ENV`) is a static config value and doesn't need repeating on rotation either.

**Switching model tier**: `openclaw_setup_model` (`ansible/roles/openclaw_setup/defaults/main.yml`, default `anthropic/claude-sonnet-5-6`) can be overridden per-inventory to `anthropic/claude-opus-5-6` for higher-quality/slower responses, or any other `anthropic/claude-*` id — the `claude-cli` `agentRuntime` mapping in the template follows whatever `openclaw_setup_model` is set to, as long as `openclaw_setup_claude_cli_enabled` stays `true`.

**Allow-listing an extra model without switching the primary**: `openclaw_setup_extra_claude_cli_models` (same file, default `["anthropic/claude-opus-5-5", "anthropic/claude-opus-5-6", "anthropic/claude-sonnet-5-5"]`) adds entries to both the `claude-cli` `agentRuntime` mapping and `modelPolicy.allow`, so a session can be switched to Opus on demand (e.g. for a harder task) without making it the standing primary or fallback. Both additions only take effect when `openclaw_setup_claude_cli_enabled` is `true` — with it `false`, these entries are omitted from both, so nothing ends up allow-listed without a runtime able to serve it.

**Reverting to Gemini as primary**: set `openclaw_setup_model: "google/gemini-4-carbon"`, `openclaw_setup_claude_cli_enabled: false`, and override `openclaw_setup_model_fallbacks` (e.g. `["scaleway/glm-5.2"]`, or `[]` for none; otherwise the only fallback is the primary itself), then redeploy. `GEMINI_API_KEY` and the `google` plugin stay wired regardless (needed for `memory.search` embeddings).

### 6.5 Model Fallback Chain & Reasoning Config

`agents.defaults.model` failover order and the per-model reasoning tuning are template-driven from `ansible/roles/openclaw_setup/defaults/main.yml`:

* **`openclaw_setup_model_fallbacks`** (default: `["google/gemini-4-carbon"]`, since `gemini-4-argon` is served as Carbon from 2026-12-15 and `openclaw doctor` flags it; the Scaleway models were dropped from the chain and stay selectable on demand, so a Google failure leaves no automatic fallback) — ordered failover list rendered into `agents.defaults.model.fallbacks`, tried in order if the primary Claude model errors or rate-limits. Empty list omits the `fallbacks` key entirely.
* **`agents.defaults.models`** is built in the template (`openclaw.json.j2`, via a Jinja `namespace`/`combine`) rather than hand-authored, so it never has to choose between the Claude `agentRuntime` entry and the Scaleway reasoning params — both are merged in:
  - The primary model and every id in `openclaw_setup_extra_claude_cli_models` get `{"agentRuntime": {"id": "claude-cli"}}` when `openclaw_setup_claude_cli_enabled` is `true`.
  - `openclaw_setup_extra_claude_cli_models` defaults to Opus 5.5, Opus 5.6 and Sonnet 5.5: selectable per session with `/model`, while the primary is Sonnet 5.6 (5.6 models are supported since OpenClaw 2026.12.18). Keep Sonnet 5.5 in the list while automations on the host still pin it as their own model.
  - An `"anthropic/*"` catch-all gets the same `claude-cli` runtime (also gated on `openclaw_setup_claude_cli_enabled`). `openclaw models auth login --provider anthropic --method cli` writes it, so the template keeps it and a converge stays a no-op. It only supplies the runtime: the allow-list stays narrow, so a Claude model still has to be added to `openclaw_setup_extra_claude_cli_models` to be selectable.
  - Every id in **`openclaw_setup_scaleway_reasoning_model_ids`** (default: `glm-5.2`, `qwen3.6-35b-a3b`) gets `{"params": {"extra_body": {"thinking": {"type": "enabled"}, "reasoning_effort": "high"}}}` when `openclaw_setup_scaleway_enabled` is `true`. `mistral-small-3.2-24b-instruct-2506` is deliberately excluded (no extended-thinking support).
* **`openclaw_setup_reasoning_default`** (default: `"stream"`) — rendered as `agents.defaults.reasoningDefault`.
* **`openclaw_setup_scaleway_api`** (default: `"openai-responses"`) — rendered as `models.providers.scaleway.api`, alongside the existing `baseUrl`/`apiKey`/`models` fields.
* **`openclaw_setup_telegram_thread_bindings_enabled`** (default: `true`) — rendered as `channels.telegram.threadBindings.enabled`.
* **`openclaw_setup_telegram_rich_messages`** (default: `true`) — rendered as `channels.telegram.richMessages`: native Telegram tables, headings and plan checkboxes. The 2026.10.5 Doctor migration turned it on, and the template follows so a converge doesn't revert it.
* **`openclaw_setup_telegram_native_skill_commands`** (default: `false`) — rendered as `channels.telegram.commands.nativeSkills`. Telegram's command menu holds at most 100 entries; with one entry per command-visible skill (55 on claw) on top of the ~48 built-ins (`/new`, `/model`, `/status`, …), the gateway logged `limits bots to 100 commands. 103 configured` at every start, dropped the overflow and shortened descriptions to fit the menu's size budget. With this off, the menu keeps the built-ins only (48 entries on claw), including `/skill` ("Run a skill by name"): use `/skill <name>` to start any skill from Telegram. Skills also still run when typed as their own command or requested in plain language. Signal has no command menu and is unaffected. Set it to `"auto"` or `true` to list skills again, after trimming skills so the total stays under 100.
* **`openclaw_setup_browser_relay_allow_legacy_auth`** (default: `false`) — rendered as `browser.extensionRelay.allowLegacyAuth` (only for `openclaw_setup_version` >= 2026.11). The 2026.11 Doctor flags legacy Browser Relay auth (Bearer/Basic/token-subprotocol), which OpenClaw keeps enabled for one migration window. No Chrome extension or external CDP client is paired on this host; before pairing one, move it to Relay Authentication v2, or set this variable to `true` if it only speaks the legacy scheme.
* **`agents.defaults.modelPolicy.allow`** — no dedicated variable for the derived part: computed in `openclaw.json.j2` as the primary model, plus `openclaw_setup_model_fallbacks`, plus every id in `openclaw_setup_extra_claude_cli_models` (when `openclaw_setup_claude_cli_enabled` is `true` — matching the `agentRuntime` gating above, so an extra model is never allow-listed without a runtime able to serve it), plus every id in `openclaw_setup_scaleway_models` (when `openclaw_setup_scaleway_enabled` is `true`) prefixed `scaleway/`, plus `openclaw_setup_extra_allowed_models` (default `[]`: for a model that must be allowed without being a fallback, e.g. one only an automation names; `gemini-4-argon` was listed for the Dreaming automation until 2026.12.21 retired it), deduplicated (`openclaw_setup_extra_allowed_models` only *adds* entries, so the derived part cannot drift). Including every configured Scaleway model — not just the fallback chain — matters because `models.providers.scaleway.models` registers all of them (including `mistral-small-3.2-24b-instruct-2506`, which isn't a fallback) as selectable in the Control UI; leaving one out of the allow-list would silently block a model this same config otherwise advertises as available. A separate allow-list variable existed briefly and was removed after it drifted out of sync with the fallback chain (missing `google/gemini-3.1-pro-preview`) the first time `openclaw doctor --fix` touched it — deriving it removes the possibility of that drift rather than requiring the lists to be kept in sync by hand.

These settings previously existed only as manual drift on the live server (set outside Ansible) and were wiped by a plain redeploy; they're now first-class template inputs so `ansible-playbook --diff` stays a true no-op when nothing has actually changed.

---

### 6.6 `gog` (Google Workspace CLI) OAuth Setup

`gog`'s account authorization normally requires an interactive browser OAuth
flow, but `gog auth credentials set`/`gog auth tokens import` accept the OAuth
client JSON and a refresh-token export as files (or stdin), so the whole thing
can be done headlessly by reusing a login already authorized on your laptop —
no browser or TTY needed on the server. This mirrors the [6.4](#64-claude-anthropic-model-via-claude-code-cli-reuse)
pattern (laptop-side secret → `ansible-vault encrypt_string` → deploy):

1. **Authorize the account on your laptop first** (one-time, interactive —
   this is the only step that needs a browser), if you haven't already:
   ```bash
   gog auth setup                      # OAuth client / Google Cloud project
   gog auth add you@gmail.com --services calendar,contacts,docs,drive,gmail,sheets
   ```
   The OAuth client's consent screen must be in **Production/published**
   status, not Testing — Google auto-expires refresh tokens after 7 days for
   apps still in Testing, regardless of how the token is used. Publishing an
   unverified app is safe for single-user personal use: it only changes who
   can *start* a consent flow against your client, not what they can access —
   OAuth grants scopes against the consenting account's own data, never the
   app owner's.

2. **Export the refresh token and grab the OAuth client credentials**:
   ```bash
   gog auth tokens export you@gmail.com --out /tmp/gog-token-export.json
   ```
   This produces a self-contained JSON blob (refresh token, granted services/scopes,
   client name) designed to round-trip into `gog auth tokens import` on another
   machine. Separately, get the OAuth client JSON (client_id + client_secret) from
   **Google Cloud Console → APIs & Services → Credentials → your OAuth client →
   Download JSON** — `gog auth credentials set` splits this into `credentials.json`
   (client_id) plus the keyring (client_secret) on first use, so the original
   downloaded file (not gog's local copy) is what's needed here; re-downloading
   doesn't rotate anything.

3. **Encrypt both blobs, plus a keyring password, with Ansible Vault**:
   ```bash
   cd ansible
   uv run ansible-vault encrypt_string --vault-id personal@~/.ansible-personal-key \
     --name openclaw_gog_oauth_client_json "$(cat /path/to/downloaded-client-secret.json)"
   uv run ansible-vault encrypt_string --vault-id personal@~/.ansible-personal-key \
     --name openclaw_gog_refresh_token_export_json "$(cat /tmp/gog-token-export.json)"
   uv run ansible-vault encrypt_string --vault-id personal@~/.ansible-personal-key \
     --name openclaw_gog_keyring_password "$(openssl rand -hex 32)"
   rm -f /tmp/gog-token-export.json
   ```
   `openclaw_gog_keyring_password` protects `gog`'s on-disk token store: the
   server has no OS keychain or D-Bus secret service, so `gog`'s `auto` keyring
   backend falls back to its encrypted-file backend, which needs a password on
   every invocation (there's no TTY to prompt for one). It's an arbitrary secret
   you generate once, not something Google issues.

4. **Append the three encrypted blocks to
   [ansible/vars/openclaw.yml](../ansible/vars/openclaw.yml)
   and deploy**:
   ```bash
   uv run ansible-playbook --diff --vault-id personal@~/.ansible-personal-key playbooks/openclaw.yml
   ```
   The role writes the client JSON and token export to short-lived 0600
   temp files under `/home/claw`, feeds them to `gog auth credentials set` /
   `gog auth tokens import` as the `claw` user, then deletes the temp files.
   These calls (`tasks/gog-auth.yml`, run after `secrets-env.yml`) go through
   `openclaw_setup_gog_argv`: a transient unit in `claw`'s user manager with
   `EnvironmentFile=/etc/openclaw/secrets.env`, so the keyring password is read
   from that file and **never appears on a command line**. Do not pass it with
   `environment:` on a `become` task: Ansible puts the variable on the `sudo`
   command line, and sudo logs the full line to the journal in clear text
   (`no_log` only hides it from Ansible's own output). Until this was fixed, every
   run wrote the password to the host's journal (2026-09-19 onwards). Check for
   leaked lines with a count, not a grep that would print the secret itself:
   ```bash
   sudo journalctl _COMM=sudo --grep 'GOG_KEYRING_PASSWORD=[0-9a-f]' -q -o cat | wc -l
   ```
   The pattern matches only an actual `NAME=<hex value>` assignment. A bare
   `--grep GOG_KEYRING_PASSWORD` also counts the check itself, since sudo logs
   the `journalctl` command line too. Add `-o short-iso | cut -c1-25` instead of
   `-o cat | wc -l` to list when leaks happened without printing them. Any run
   of the role from a revision without this fix (a branch not yet rebased on
   it, or CI's check-mode drift runs) still leaks: `gog auth list` runs in
   `--check` too. A non-zero result means old lines are still there. Those old lines survive
   until the journal is vacuumed, so rotate the password (see **Rotating the
   keyring password** below) and then `sudo journalctl --vacuum-time=1s --rotate`
   if you want them gone — **this discards all archived journal history on the
   host** (sshd, sudo, every other unit's logs), not just the leaked lines, so
   only run it if you're fine losing that audit trail.
   The token-import step is skipped on repeat runs once `gog auth list`
   already shows `openclaw_setup_gog_account_email`. The client-credentials
   step is skipped the same way once
   `openclaw_setup_gog_credentials_path` exists, which keeps a converged
   host at `changed=0`. Both guards key on presence, not content, so
   **rotating to a different OAuth client or token requires clearing the
   existing keyring entry first** — otherwise the new value is written to
   the vault but never applied to the host. `GOG_KEYRING_PASSWORD`
   is also injected into `/etc/openclaw/secrets.env`, so the openclaw
   service's own `gog` subprocess calls (and manual verification below) can
   unlock the store. `GOG_ACCOUNT` is injected the same way (from
   `openclaw_setup_gog_account_email`) so `gog` invocations that omit
   `-a/--account` — including the agent's own tool calls — default to the
   authorized account instead of falling back to whichever account was
   authorized most recently. `skills.entries.gog.enabled` in `openclaw.json`
   turns on automatically once `openclaw_gog_refresh_token_export_json` is
   defined.

5. **Verify**:
   ```bash
   ssh claw "sudo bash -c '
     set -a; source /etc/openclaw/secrets.env; set +a
     sudo -u claw -E gog auth list
     sudo -u claw -E gog calendar list
   '"
   ```

**Rotating the keyring password**: `openclaw_gog_keyring_password` is an
arbitrary secret you generate yourself (step 3), not something Google issues,
so rotating it is a local procedure that never touches Google:
1. Generate a new password and store it in Ansible Vault: re-run the
   `ansible-vault encrypt_string --name openclaw_gog_keyring_password` command
   from step 3 with a fresh `openssl rand -hex 32`, and replace the existing
   `openclaw_gog_keyring_password` block in
   [ansible/vars/openclaw.yml](../ansible/vars/openclaw.yml) with the new
   output.
2. Remove the existing gog credentials and token entries on the host so
   nothing is left encrypted under the old password:
   ```bash
   ssh claw "sudo bash -c '
     set -a; source /etc/openclaw/secrets.env; set +a
     sudo -u claw -E gog auth remove you@gmail.com --force
     sudo -u claw rm -f /home/claw/.local/share/gogcli/credentials.json
   '"
   ```
   (the path is `openclaw_setup_gog_credentials_path`; adjust the account for
   each one `gog auth list` shows).
3. Redeploy, right after step 2 (the agent has no working gog in between).
   From `ansible/`:
   ```bash
   uv run ansible-playbook playbooks/openclaw.yml --check --diff -t openclaw
   uv run ansible-playbook playbooks/openclaw.yml -v --diff -t openclaw
   ```
   With the old entries gone, the presence guards described in setup step 4
   ("Append the three encrypted blocks") no longer find them, so `gog auth credentials set` / `gog auth tokens import` re-run
   and gog re-authenticates under the new password. The new value also reaches
   `/etc/openclaw/secrets.env`, followed by a gateway restart. That task has
   `diff: false`, so `--diff` reports it as changed without printing the old
   or new secrets.
4. Verify with the setup step 5 commands above, then merge the vault change
   promptly: until `main` has it, CI's check-mode drift runs use the old
   password against the new store.

Last rotated 2026-10-09, after the old password had leaked into the sudo
journal (see setup step 4 above). After the rotation those lines hold a dead
password. Clearing them is optional and only possible wholesale, with the
`journalctl --vacuum-time=1s --rotate` command and the warning in setup step 4.

**Token lifecycle**: with the OAuth client published, the refresh token
doesn't expire on a fixed schedule — it lasts until revoked, unused for 6
months, or invalidated by a Google account security event (e.g. a password
change). If `gog` calls start failing with auth errors, redo step 1 on your
laptop (`gog auth add` re-authorizes in place) and step 2 to get a fresh
export, then re-encrypt `openclaw_gog_refresh_token_export_json` (step 3) and
redeploy. The import task only runs when `gog auth list` on the server does
**not** yet show the account, so redeploying alone won't pick up a rotated
token — first remove the stale one so the task's guard clears:
```bash
ssh claw "sudo bash -c '
  set -a; source /etc/openclaw/secrets.env; set +a
  sudo -u claw -E gog auth remove you@gmail.com --force
'"
```
then redeploy.

### 6.7 Inbound HTTP Hooks (iPhone Siri Shortcut)

Gateway HTTP hooks let an iOS Shortcut send a dictated message straight to the agent over HTTPS (`POST https://claw.farzad.tech/hooks/agent`), without going through the Telegram app. The agent runs an isolated turn and replies on Telegram.

1. **Generate and vault a dedicated token** (never reuse `OPENCLAW_GATEWAY_TOKEN`):
   ```bash
   cd ansible
   openssl rand -hex 32 > /tmp/openclaw-hooks-token
   uv run ansible-vault encrypt_string --vault-id personal@~/.ansible-personal-key --name openclaw_hooks_token "$(cat /tmp/openclaw-hooks-token)"
   ```
   Append the block to [ansible/vars/openclaw.yml](../ansible/vars/openclaw.yml), keep the plaintext file until the smoke test (step 3) has passed and the token is pasted into the Shortcut (step 4).

2. **Deploy**. When `openclaw_hooks_token` is set (non-empty), the role:
   - writes `OPENCLAW_HOOKS_TOKEN` to `/etc/openclaw/secrets.env` ([4.1](#41-systemd-secrets-externalization--security-sandboxing));
   - renders `hooks` in `openclaw.json` with `token: "${OPENCLAW_HOOKS_TOKEN}"`. `hooks.token` does not accept SecretRef objects, only a whole `${NAME}` env reference;
   - restricts targets to `openclaw_setup_hooks_allowed_agent_ids` (default `[main]`) and keeps `allowRequestSessionKey: false`, so callers cannot pick a session.

   Without the variable, nothing is rendered and hooks stay disabled. nginx always rate-limits `/hooks/` (10 requests/minute per IP, burst 5, then `429`).

3. **Smoke test** from any machine:
   ```bash
   curl -i https://claw.farzad.tech/hooks/agent \
     -H "Authorization: Bearer $(cat /tmp/openclaw-hooks-token)" \
     -H 'Content-Type: application/json' \
     --data '{"message":"Hook smoke test, reply OK.","agentId":"main","channel":"telegram","to":"<telegram-chat-id>"}'
   ```
   Expect `200 {"ok":true,"runId":"..."}`, then the reply on Telegram.

4. **iOS Shortcut**: *Dictate Text* → *Get Contents of URL* (`POST`, headers `Authorization: Bearer <token>` and `Content-Type: application/json`, JSON body `message` = Dictated Text, `agentId` = `main`, `channel` = `telegram`, `to` = the Telegram chat id) → optional *Speak Text* "Sent". Name the shortcut after the Siri phrase. Once the token is in the Shortcut, delete the plaintext copy:
   ```bash
   rm -f /tmp/openclaw-hooks-token
   ```

**Rotation**: re-run step 1, redeploy, and update the token in the Shortcut. Each request runs in a fresh isolated session (`hook:<uuid>`), without the main conversation history.

---

## 7. Agent Skills Ecosystem

OpenClaw workspace skills are automatically provisioned via Ansible:
1. **Repository Clone**: Clones Addy Osmani's `agent-skills` repository to `/home/claw/src/agent-skills`.
2. **Workspace Symlinks**: Automatically creates symlinks for all available skills under `/home/claw/.openclaw/workspace/skills/`.

---

## 8. Service Management & Troubleshooting

> **Note on the `claw` SSH alias:** The commands below connect through the `ssh claw`
> host alias, which logs in as the **`debian`** account (an administrator with `sudo`),
> *not* the unprivileged `claw` service user. That is why `sudo` is used here for
> system-level operations. The `claw` service user itself has zero sudo; it reads the
> journal directly via its `systemd-journal` group membership (see §3).
>
> The gateway is a systemd **user** unit of `claw`, so root reaches it through that
> user's manager: `systemctl --user -M claw@ …`. A plain `sudo systemctl status
> openclaw-gateway` asks the system manager and answers "could not be found". The
> root-only wrapper **`sudo openclaw-svc <command>`** (`/usr/local/sbin/openclaw-svc`,
> templated from `openclaw-svc.j2`) does it for you: `status` (the default), `start`,
> `stop`, `restart`, `is-active`, `show [-p …]`, `cat` (the unit file and its drop-ins) and
> `logs [journalctl args]` (last 100 lines by default); extra arguments go to
> `systemctl` or `journalctl`. It only drives the service; `openclaw-svc help` lists
> the commands, without root. Every `openclaw` CLI command goes
> through `sudo openclaw-admin …` (see [§4.1](#41-systemd-secrets-externalization--security-sandboxing)) —
> a plain `sudo -u claw openclaw …` no longer finds the binary or the service environment.

* **Check Systemd Status**:
  ```bash
  ssh claw "sudo openclaw-svc status"
  ```
  Same as `sudo systemctl --user -M claw@ status openclaw-gateway`.
* **View Live Gateway Logs**:
  ```bash
  ssh -t claw "sudo openclaw-svc logs -f"
  ```
  It shows the gateway's own lines and the user manager's lines about the unit (`Started`, `Main process exited`, `Failed with result`, `Scheduled restart job`, which you need when debugging a crash loop), both pinned to `claw`'s uid: `sudo journalctl _UID=$(id -u claw) _SYSTEMD_USER_UNIT=openclaw-gateway.service + _UID=$(id -u claw) USER_UNIT=openclaw-gateway.service -f`. That is what `journalctl --user-unit=…` does for the calling user, but as root it filters on root's own uid and shows nothing, and `journalctl -M claw@` needs `systemd-machined`, which isn't installed. As `claw` itself, `journalctl --user -u openclaw-gateway -f` works.
* **Run OpenClaw Deep Diagnostics**:
  ```bash
  ssh claw "sudo openclaw-admin status --deep"
  ```
* **`[diagnostics/memory] memory pressure: level=warning reason=rss_threshold` in the journal**:
  OpenClaw samples its memory and warns, at most every 5 minutes while the gateway is busy, when RSS crosses `max(1.5 GiB, V8 heap limit / 2)` (capped at half the RAM); critical starts at `max(3 GiB, heap limit × 0.75)`. There is no `openclaw.json` setting for these thresholds. With Node's default heap limit (2144 MiB on this 8 GiB host) the warning sat at the 1.5 GiB floor, below the gateway's normal plateau of about 1.85 GiB RSS (JS heap ~350 MiB, the rest worker isolates and native memory), so the line repeated all day. The unit therefore sets `NODE_OPTIONS=--max-old-space-size=5120` (`openclaw_setup_node_max_old_space_mb`), which moves the warning to ~2.5 GiB and critical to ~3.8 GiB. If the warning comes back, check the trend before raising the limit again; a steadily rising RSS or heap is a leak, not noise:
  ```bash
  ssh claw@claw "journalctl --user -u openclaw-gateway --since -1d | grep -oE 'level=\w+ reason=\w+ rss=[0-9.]+ \w+ heap=[0-9.]+ \w+'"
  ```
* **Restart OpenClaw Gateway**:
  ```bash
  ssh claw "sudo openclaw-svc restart"
  ```
* **Display Dashboard URL on Headless Servers (`--no-open`)**:
  Running `openclaw dashboard` on a remote server attempts to invoke desktop GUI helpers (`xdg-open`) and will delay ~10–12 seconds on headless systems. Pass `--no-open` to output the Gateway URL and token details instantly:
  ```bash
  ssh claw "sudo openclaw-admin dashboard --no-open"
  ```
* **Recovering from an `openclaw.json` schema migration crash-loop**:
  An OpenClaw version bump can ship a breaking `openclaw.json` schema change (e.g. the 2026.8.1 release moved `agents.list` → `agents.entries`, `agents.defaults.memorySearch` → top-level `memory.search`, and flattened `channels.<name>.cliPath` under a `transport` object). If the live config still uses the old shape, the gateway can crash-loop on startup. `openclaw doctor --fix` auto-migrates the on-disk config to the new schema and writes timestamped `openclaw.json.bak.*` snapshots before each rewrite — diff those against `ansible/roles/openclaw_setup/templates/openclaw.json.j2` to confirm the Ansible template matches. **Stop the systemd unit first**: `doctor --fix` refuses to touch the shared state database while it detects the gateway still owns it (`Doctor could not enter maintenance. Error: Gateway service ownership or shutdown could not be verified.`) — a bare `kill`/crash-loop restart loop doesn't count as a clean stop in its eyes, only `systemctl stop` does:
  ```bash
  ssh claw "sudo openclaw-svc stop"
  ssh claw "sudo openclaw-admin doctor --fix"
  ssh claw "sudo openclaw-svc start"
  ```
  Run the repair itself through `openclaw-admin` (see [§4.1](#41-systemd-secrets-externalization--security-sandboxing)), not a bare `sudo -u claw openclaw doctor --fix` — the bare form sees none of the service's environment and `doctor` misreports perfectly normal config as broken (missing API keys, ...). This still works normally even with `openclaw_setup_config_readonly: true` ([§4.3](#43-config-writes--openclaw_config_readonly)): `OPENCLAW_CONFIG_READONLY` is only set on the systemd unit's own `Environment=` line, never in `secrets.env`, so `openclaw-admin` never inherits it — no need to toggle anything off first.

  Update `openclaw.json.j2` (and `ansible/roles/openclaw_setup/defaults/main.yml: openclaw_setup_version`) to match so the next Ansible deploy doesn't regenerate the old schema and re-trigger the same migration. When the new version arrived through a self-update, the updater normally runs these Doctor migrations itself; the reconciliation steps are in [4.4](#44-self-update-on-request).
