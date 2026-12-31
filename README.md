# Agent Sandbox

Agent Sandbox runs AI coding agents — **Claude Code**, **opencode** and
**pi** — and a plain bash shell inside isolated **krun microVMs**. Each
session gets a filtered network, a credential gateway that keeps API keys
out of the sandbox, and a dedicated `/output` directory that is the only
way files reach your own computer.

Everything is driven by a single script, `agent`, and a handful of
podman-managed user services (a squid egress proxy, an optional Caddy
credential gateway).

## How it works

```
                 +--------------------------------------------------+
   your machine  |  host user space                                 |
  +-------------+|  agent-sandbox-squid   egress proxy   (B+2)      |
  |              |  agent-sandbox-gateway credential gw  (B+3)      |
  |              +-------------------|------------------------------+
  |                                  | this launch's own network B/29
  v                                  v (shared with no other sandbox)
+--------------------------------------------------+
| sandbox microVM (krun, read-only, --dns none)    |
|  /workspace  your repo (persistent overlay)     |
|  /output     the only writable place that       |
|              reaches your computer              |
|  /home/node  sandbox home (fresh every launch)  |
|  agent runs inside tmux, no DNS,                |
|  all traffic via the squid proxy                |
+--------------------------------------------------+
```

- **Isolation.** `podman run --runtime krun` puts the sandbox in its own
  microVM: read-only root filesystem, all capabilities dropped,
  `no-new-privileges`, a pids limit and CPU/memory limits
  (`CPU_SHARES`, `CPUS`, `MEMORY`, `SWAP` environment variables set
  defaults). Optionally, a seccomp profile (default: the host's, if
  podman has one) and an AppArmor profile are applied to the
  *host-side VMM process* — crun forks it and krun boots the microVM
  from inside it. The krun guest itself applies no seccomp or AppArmor,
  so these confine the host half of the VM boundary. Probed with
  `podman info` at every start; only applied when supported.
- **No direct egress.** The sandbox has no DNS and no direct network.
  `http_proxy`/`https_proxy` point at a squid instance running as a
  quadlet user service. HTTPS to `egress_allow` domains is tunnelled
  straight through; HTTPS to `egress_readonly` domains is *decrypted by
  squid* (with a CA only the sandboxes trust) and restricted to GET/HEAD
  requests without bodies, short URLs and a whitelist of request
  headers. Private addresses and IP literals are refused, and every
  request is logged (`journalctl --user -u agent-sandbox-squid`).
- **Credential gateway.** A Caddy instance (`http://sandbox-gateway:8080`
  in the sandbox) fronts the API endpoints the agents talk to. It fetches
  the credentials from OpenBao, HashiCorp Vault or a local JSON file and
  adds them to requests; the keys never enter the sandbox. Without any
  gateway routes configured, the gateway isn't started and the agents
  have no API access. Details: [GATEWAY.md](GATEWAY.md).
- **Output directory.** `/output` is a host directory mounted writable
  into the sandbox (default `~/.local/share/agent-sandbox/output/<key>`,
  one per workspace). Sandboxes can't push to remotes, so it is where
  files leave: patches, diffs, reports. The agent is told, through
  injected instructions, to save deliverables there and to give you the
  real host path.
- **Workspace persistence.** `/workspace` is your repository, mounted
  with a per-workspace overlayfs upper/work directory, so the agent's
  changes survive between sessions without touching the real files.
  `--reset` discards the saved overlay (after you export what you want).
- **Sandbox home.** Ephemeral by default: every launch gets a fresh home
  seeded from the home template, deleted on exit — nothing the agent
  plants in its own home (dotfile hooks, saved state) survives a
  session. `--persistent` or `ephemeral_home=false` uses the persistent homes
  under `~/.local/share/agent-sandbox/homes/<name>` instead (per named
  sandbox or per workspace). Home subpaths listed in `ephemeral_home_persist`
  persist across launches. The default keeps only the agents' session
  history, so resuming works: `.pi/agent/sessions`, `.claude/projects`
  (Claude Code's transcripts) and `.local/share/opencode/db` (opencode's
  database, which the sandbox points `OPENCODE_DB` at; besides sessions
  it holds opencode's remembered permissions and any logins made in the
  sandbox). Each entry is kept in
  `~/.local/share/agent-sandbox/keep/<home key>/<hash>-<path>` and
  appears in the home as a symlink to it, so tools keep their normal
  paths. Entries may not overlap. Pick and choose — add other tools'
  state dirs, or `()` to keep nothing. **Trade-off:** anything persisted
  can carry what the agent planted into later sessions; e.g. `.pi/agent`
  would keep pi's logins and packages, but also its settings and
  extensions, which pi runs at start. The template is the
  global skel (`~/.config/agent-sandbox/skel`), with per-sandbox
  overrides from `~/.config/agent-sandbox/home-overrides/<home key>/`
  layered on top; both are scanned for things that look like credentials
  before use. The template is copied into the home at every launch
  without overwriting existing files: a fresh ephemeral home gets all of
  it, while a persistent home (`--persistent`, `--home`) and the persisted subpaths
  keep their own copies of files that are already there.
- **Instructions.** Every agent receives sandbox instructions (output
  rules, proxy behaviour) via a read-only mount: a managed CLAUDE.md in
  `/etc/claude-code` for Claude Code, the `instructions` list in
  opencode's config, and a managed block in pi's AGENTS.md. Override the
  text with `~/.config/agent-sandbox/instructions.md` (keep it free of
  shell syntax, `<tags>`, `..` and backticks — it travels inside model
  requests that gateways inspect).
- **Safety rails.** Writable mount points may not be (or overlap) your
  `$HOME` or anything the host trusts (`~/.config`, `~/.ssh`,
  `~/.npmrc`, ...), the output dir must not overlap the workspace,
  environment entries named like credentials or proxies are refused,
  and directories are scanned for token patterns before they are made
  readable from the sandbox.

## Requirements

- `podman` (with systemd quadlet user services and linger enabled)
- `krun`, and `crun` compiled with krun support (`crun --version`
  shows `LIBKRUN`)
- `flock`
- For the default base image: archlinux container base; the
  archlinux and debian templates are built-in
  (`AGENT_CONTAINER_BASE`)

## Usage

```
usage: agent [Options] [agent_short_options] [workspace] [agent_options]
```

Options are long only, so short options can go to the agent:

- `--help` — help
- `--version` — print the version
- `--name NAME` — name the sandbox; persistent homes are then shared per
  name at `~/.local/share/agent-sandbox/homes/NAME`, and the home
  template is `~/.config/agent-sandbox/home-overrides/NAME` layered over
  the global skel (names starting with `ephemeral.` are reserved)
- `--home HOME` — use this HOME directory for the sandbox (default: an
  ephemeral home, seeded from the template on every launch)
- `--persistent` — use the persistent home for this launch
- `--output DIR` — directory to save output (default:
  `~/.local/share/agent-sandbox/output/<workspace key>`)
- `--output-path [DIR]` — print the output folder of DIR (default: the
  current directory) or of the nearest folder above it that has one, and
  fail when there is none. Must be the first option
- `--zsh` / `--bash` — print shell code that keeps `~o` (zsh) or `$o`
  (bash) pointing at the output folder of the project you're in; see
  [Output folder shortcut](#output-folder-shortcut)
- `--update-containerfile` — (re-)install
  `~/.config/agent-sandbox/Containerfile` from template (your copy is
  kept with a timestamp)
- `--update-network` — (re-)install the network definition files from
  template
- `--update-squid` — rebuild and restart the squid egress proxy (egress
  config changes apply on their own at the next launch)
- `--reset` — discard the agent's saved changes to the workspace (asks
  first; `--yes` skips the question)
- `--update-gateway` — rebuild and restart the credential gateway (route
  changes apply on their own at the next launch)
- `--web` — read-only web: GET/HEAD to any public HTTPS site (decrypted
  and filtered; small amounts of data can still leave in URLs)
- `--subscription` — subscription mode: Claude Code uses your own
  claude.ai login (Pro/Max) instead of the gateway; the agent can read
  that login. Needs the default ephemeral home. `claude_subscription=true`
  in the config makes it the default for Claude Code launches
- `--gateway` — use the gateway for Claude Code (overrides
  `claude_subscription`)
- `--claude-token` — save a long-lived token from `claude setup-token`
  so every `--subscription` sandbox shares one login; empty input
  removes it. See [One login for all subscription sandboxes](#one-login-for-all-subscription-sandboxes)
- `--build` — (re-)build the sandbox container and exit
- `--update-all` — run `--update-containerfile`, `--update-network`,
  `--update-squid` and `--update-gateway`, then `--build`, and exit
- `--claude` — run with Claude Code · `--opencode` — opencode · `--pi` — pi
- `--shell` — run a bash shell in the sandbox
- `--root` — run a bash shell **as root** in the sandbox
- `--tmux` / `--no-tmux` — run inside tmux / do not (default: tmux,
  without a prefix; see [Keys in tmux mode](#keys-in-tmux-mode))
  In both modes the agent runs as a job of an interactive shell:
  **Ctrl+Z** suspends it and leaves you at a shell prompt in the sandbox,
  `fg` brings it back, and the sandbox still ends when the agent exits.
  The agent is paused while you're in that shell (tmux mode's popup
  shell, `C-F11`, keeps it running). Tested with Claude Code and pi;
  opencode is untested.
- `--new` — start a new session even with `agent_continue=true`
- `--image LAYER` — add the extra image layer
  `~/.config/agent-sandbox/images/LAYER` for this launch; see
  [Extra packages for some sandboxes](#extra-packages-for-some-sandboxes)
- `--loopback-fix` — make servers that listen on port 0 work in the
  sandbox (Gradle's daemons and test workers). `loopback_fix=true` in the
  config turns it on for every launch, `loopback_fix_workspaces=(...)` for
  the listed workspaces only; `--no-loopback-fix` turns it off

Options with a value also take the `--name=NAME` form.

What goes to the agent:

- short options (`-c`, `-x`) given before the workspace;
- everything after the workspace;
- everything after `--` (use it when there is no workspace argument).

An agent option that takes a value (`--model opus`, `-m opus`) must come
after the workspace or `--`, or its value would be taken as the
workspace. An unknown long option before the workspace is an error, so
a mistyped option isn't passed on silently. With no agent option, the
`default_agent` from the config runs (default: claude).

With `agent_continue=true` in the config, claude, pi and opencode get
`--continue` and pick up their most recent session in the workspace
(the sessions are kept across ephemeral homes by
`ephemeral_home_persist`). It isn't added when the agent options already
choose a session (`-c`, `-r`, `--resume`, `--session`, ...), when
`--new` is given, or for claude when the workspace has no session yet.

When `agent` runs inside tmux on your machine, it names the tmux window
after the project (the workspace's directory name) and records the
workspace in the window options `@agent_project` and `@agent_mode`
(`tmux` or `none`), which agent-tmux uses to find open projects. When the
sandbox ends, the options are removed and tmux names the window again.
`tmux_window_name=false` turns this off.

Examples:

```sh
agent                                  # claude in the current directory
agent --claude -c ~/Projects/proj      # claude --continue in ~/Projects/proj
agent --pi ~/dev/proj                  # pi in ~/dev/proj
agent --shell --persistent --name mybox  # bash in the persistent home of sandbox mybox
agent --home ~/work/home --name mybox  # home at ~/work/home (overrides still from home-overrides/mybox)
agent --output ~/drop --web --opencode # opencode with read-only web, output to ~/drop
agent --claude . --model opus          # claude in the current directory with extra options
agent --claude -- --model opus         # the same
agent -h                               # just see the agent's own help
```

### Extra packages for some sandboxes

To give only some sandboxes extra packages, without changing the shared
image, put Containerfile lines in `~/.config/agent-sandbox/images/LAYER`.
They run as root on top of the shared image, for example
`~/.config/agent-sandbox/images/niri`:

```dockerfile
RUN pacman -Syu --noconfirm niri && rm -rf /var/cache/pacman/pkg
```

A launch uses a layer when:

1. `--image niri` is given, or else
2. it is a `--name niri` sandbox (a layer with the sandbox's name), or else
3. its workspace is listed in the config:
   `image_workspaces=(~/Projects/niri-config=niri)`

The layer is built as `localhost/agent-sandbox-layer-LAYER` the first
time it is used, and rebuilt automatically when its file changes or the
shared image is rebuilt (`--build`, `--update-all`). Only the layer's
own lines are built, not the shared image. Other sandboxes are not
affected.

### One login for all subscription sandboxes

By default a `--subscription` sandbox gets a copy of the last kept
Claude Code login and saves it back when it exits. Copies drift apart
when several sandboxes run at once: a sandbox refreshing its login
leaves the others' copies stale, and you end up running `/login` again.

The safest way is to not put your login in the sandbox at all: send the
subscription through the credential gateway, which swaps a placeholder
for your token, so the agent can't read it. See
[Claude subscription through the gateway](GATEWAY.md#claude-subscription-through-the-gateway).

Or, keeping subscription mode, log in once for all of them with a
long-lived token:

```sh
agent --subscription --shell   # or on this machine, if Claude Code is installed
claude setup-token             # log in in the browser; it prints sk-ant-...
exit
agent --claude-token           # paste it (hidden); saved to ~/.config/agent-sandbox/claude-token
```

Every `--subscription` sandbox then gets it as `CLAUDE_CODE_OAUTH_TOKEN`
(passed through podman's environment, never on a command line) instead
of a login copy; nothing is kept or saved back. As with the copied login,
the agent can read it. It stays valid much longer than a login, so if
it may have leaked, revoke it in your claude.ai account and save a new
one. `agent --claude-token` with empty input removes it, and the kept
login is used again.

### Output folder shortcut

Add one line to your shell's startup file:

```sh
eval "$(agent --zsh)"    # ~/.zshrc:  ~o is the current project's output folder
eval "$(agent --bash)"   # ~/.bashrc: $o is the current project's output folder
```

Then, anywhere in a project (or a subfolder, or the output folder
itself): `ls ~o`, `git am ~o/repo/*.patch`, `cd ~o`. Both ask
`agent --output-path`, so they always match where the sandbox writes.

- zsh updates `~o` on every `cd`. Where there is no output folder, `~o` is
  removed, so using it is an error ("no such user or named directory").
- bash has no named directories, so it is a variable, updated before each
  prompt (`cd proj && ls $o` on one line still sees the old value). Where
  there is no output folder, `$o` is `/nonexistent/no-agent-sandbox-output-here`,
  so commands using it fail instead of acting on `/`.
- A project's output folder only appears at its first launch. If you were
  already in the project, `cd` out and back in to pick it up.

### Keys in tmux mode

The sandbox's tmux has no prefix key, so every key (`C-a`, `C-b`, ...)
reaches the agent, and no status bar. It takes only three keys nothing
else uses:

| Key | Does |
|---|---|
| `C-F10` | copy mode: scroll back (the mouse wheel works too), select with `v`, copy with `y`, leave with `q` |
| `C-F11` | toggle a popup shell in the sandbox; the agent keeps running, the shell keeps its state between toggles |
| `C-F12` | emergency prefix: `C-F12` then any usual tmux key |

Detach (`d`, `D`) and suspend (`C-z`) are unbound: either would end or
freeze the sandbox. The config is generated at every launch
(`/opt/sandbox-config/tmux.conf`); a `.tmux.conf` in the home template
replaces it.

## Configuration

`~/.config/agent-sandbox/config` (bash; created with commented defaults
on first use). Generated state lives in
`$XDG_STATE_HOME/agent-sandbox` (default `~/.local/state/agent-sandbox`):
the squid image/config/CA, the gateway image/config, the sandbox config
mount, and Claude's managed settings. Your files under `~/.config` are
never overwritten.

```sh
# --- basics -----------------------------------------------------------
# default_agent=claude           # claude | opencode | pi | bash
# use_tmux=true
# tmux_window_name=true         # inside tmux, name the window after the project
# agent_continue=false           # true: continue the last session (--new skips it)
# ephemeral_home=true            # false: persistent homes (--persistent does it per launch)
# ephemeral_home_persist=(.pi/agent/sessions .claude/projects .local/share/opencode/db)
#                                # home subpaths that persist across launches
# AGENT_CONTAINER_BASE=archlinux # archlinux | debian

# --- credential gateway ----------------------------------------------
# gateway_secrets_backend=openbao   # openbao | vault | file
# gateway_secrets_addr=https://vault.example.com
# gateway_secrets_cacert=           # PEM, if privately signed
# gateway_secrets_file=$HOME/.config/agent-sandbox/secrets.json
# gateway_openbao_image=quay.io/openbao/openbao:latest
# gateway_vault_image=docker.io/hashicorp/vault:latest
# gateway_secret_field=api_key      # default field for routes

# Routes: one entry per API. With none, the gateway isn't run and the
# agents have no API access. Keys:
#   name=NAME         path prefix in the sandbox: http://sandbox-gateway:8080/NAME/...
#   upstream=URL      http(s)://host[:port][/path prefix]
#   secret=PATH       OpenBao KV v2 path (secret/data/...) holding the credential
#   field=FIELD       field in that secret (default: gateway_secret_field)
#   auth=...          bearer | header:NAME | header:NAME:SCHEME |
#                     basic:USER | basic-field:USERFIELD
#   allow=M:/path,... methods/paths the sandbox may use (everything else
#                     is refused); M = GET HEAD POST PUT PATCH DELETE ANY, *
#                     is a wildcard. May be repeated.
#   cacert=FILE       PEM to trust for a privately signed upstream
#   git=PREFIX,...    URL prefixes git should send through this route
#                     (becomes GIT_CONFIG url.insteadOf, takes precedence
#                     over the repo's own config)
gateway_routes=(
  "name=anthropic upstream=https://api.anthropic.com
   secret=secret/data/agent-sandbox/anthropic auth=header:X-Api-Key
   allow=POST:/v1/messages,POST:/v1/messages/count_tokens,GET:/v1/models,GET:/v1/models/*"
)

# --- internet access (HTTPS only; host.example or .example) ----------
#   egress_allow:    full access, tunnelled (squid sees only the host name)
#   egress_readonly: downloads only — decrypted, GET/HEAD, no bodies,
#                    URLs up to egress_max_url chars, common headers only.
#                    git clone over HTTPS needs POST, so use egress_allow
#                    or a gateway route for it.
# --web gives one sandbox the readonly rules for every public HTTPS site.
egress_allow=( )          # e.g. .github.com .githubusercontent.com
egress_readonly=( )       # e.g. registry.npmjs.org pypi.org
# egress_max_url=2048     # 256..16384

# --- extra environment for the sandbox --------------------------------
# NAME=value; @GATEWAY@ becomes the gateway's URL. Never credentials:
# names that look like secrets or proxies are refused.
sandbox_env=( )

# --- container security options (host-side VMM process) ---------------
# sandbox_apparmor_profile=          # a loaded profile name; needs rootful
#                                    # podman (rootless refuses profiles)
# sandbox_seccomp_profile=default    # default | path | unconfined | ""
```

With `sandbox_seccomp_profile` unset or `""`, podman's own default
seccomp behaviour applies; `"default"` resolves to the host's default
profile (usually `/usr/share/containers/seccomp.json`); a path is used
as-is (`"default"` is not a valid path — podman treats the value as a
file).

With `gateway_secrets_backend=file`, the credentials live in
`secrets.json` on your machine (`{"name": {"field": "value"}}`,
readable only by you) and are re-loaded on change. With openbao/vault,
the gateway logs in with AppRole using `~/.config/agent-sandbox/approle/{role_id,secret_id}`
and keeps the keys out of the sandbox.

### Agent configuration and home template

- `~/.config/agent-sandbox/agents/` — the agents' own configs, edited by
  you, with `@GATEWAY@` replaced by the gateway URL:
  `claude-managed-settings.json` (managed settings, mounted to
  `/etc/claude-code`), `claude-managed-mcp.json` (optional),
  `opencode.json`, `pi-models.json`. Starter files are written once
  when missing and never overwritten; the Anthropic entries expect a
  route named `anthropic`.
- `~/.config/agent-sandbox/skel/` — home template copied into new
  sandbox homes (scanned for credentials).
- `~/.config/agent-sandbox/instructions.md` — replaces the built-in
  sandbox instructions (see above).
- `~/.config/agent-sandbox/Containerfile` — the sandbox image
  definition (archlinux or debian base, pre-installed with podman,
  claude-code, pi, opencode, git/vim/tmux/toolchains, user `node`,
  workdir `/workspace`). `--update-containerfile` regenerates it from the template.

### Plugins and extensions

Install agent add-ons (pi packages and extensions, Claude Code plugins)
through the home template, not `ephemeral_home_persist`. Every fresh
home then starts with them installed, and anything the agent changes
in them is discarded at exit. Persisting `.pi/agent` or `.claude`
instead would also keep whatever the agent planted there, and the
agents run that code at start.

- **pi:** in `skel/.pi/agent/`, a `settings.json` with
  `"packages": ["git:github.com/obra/superpowers"]` and the package
  cloned into `git/github.com/obra/superpowers`.
- **Claude Code:** in `skel/.claude/`, `settings.json` with
  `"enabledPlugins": {"superpowers@claude-plugins-official": true}`, and
  in `skel/.claude/plugins/`: `installed_plugins.json`,
  `known_marketplaces.json`, `cache/<marketplace>/<plugin>/<version>/`
  and `marketplaces/<marketplace>/.claude-plugin/marketplace.json`.
  Copy just the marketplace's `.claude-plugin/` directory, not the whole
  marketplace clone: the clone contains `.npmrc` files and examples that
  look like tokens, so the template's credential check refuses it, and
  installed plugins run from `cache/` without it. Leave out
  `cache/.../.in_use/`, which holds run-time markers.

To add or update a plugin or package, install it in a sandbox and copy
the files above to `/output`. Refresh the template from there. Paths
inside `installed_plugins.json` point at `/home/node/...`, which is the
same in every sandbox.

Claude Code's transcripts persist like pi's sessions only when
`.claude/projects` is in `ephemeral_home_persist`, next to
`.pi/agent/sessions`. It is in the default list; a config that sets the
list itself must include it.

### Environment variables

| Variable | Default | Effect |
|---|---|---|
| `CPU_SHARES` | 512 | podman cpu-shares of the sandbox |
| `CPUS` | 1 | podman `--cpus` |
| `MEMORY` | 512m | podman `--memory` |
| `SWAP` | 512m | podman `--memory-swap` |
| `AGENT_CONTAINER_BASE` | archlinux | archlinux or debian Containerfile |

### Where things live

| Path (host) | What |
|---|---|
| `~/.config/agent-sandbox/config` | your config (sourced as bash) |
| `~/.config/agent-sandbox/agents/` | agent configs with `@GATEWAY@` |
| `~/.config/agent-sandbox/approle/` | AppRole credentials for openbao/vault |
| `~/.config/agent-sandbox/skel/` | sandbox home template (global) |
| `~/.config/agent-sandbox/home-overrides/<home key>/` | per-sandbox template overrides (win over the global skel) |
| `~/.config/agent-sandbox/Containerfile` | sandbox image definition |
| `~/.config/agent-sandbox/secrets.json` | credentials for the `file` backend |
| `~/.config/containers/systemd/agent-sandbox-*` | generated quadlets (squid, gateway, networks) |
| `~/.local/state/agent-sandbox/` | generated state: images, config, CAs |
| `~/.local/share/agent-sandbox/homes/<name>` | persistent sandbox homes (`--persistent` / `ephemeral_home=false`); `ephemeral.*` are per-launch homes |
| `~/.local/share/agent-sandbox/keep/<home key>/` | persisted home subpaths for ephemeral homes (`ephemeral_home_persist`); one `<hash>-<path>` directory per entry, surfaced in the home as a symlink. With `--persistent` the home itself persists, so this is unused |
| `~/.local/share/agent-sandbox/workspaces/<key>/` | workspace overlay upper/work |
| `~/.local/share/agent-sandbox/output/<key>` | default output directories |

(`home key` = the `--name NAME` when given, else the workspace key — the same
key as the persistent home.)

## Networking

Every launch gets its own internal podman network, a `/29` shared only
with squid and the gateway, so sandboxes can't reach each other. squid
and the gateway are attached to it for the launch (`podman network
connect`) and detached when it ends; the network is then removed.

| | pool | at once |
|---|---|---|
| normal sandboxes | `192.0.2.0/24`, `203.0.113.0/25` | 48 |
| `--subscription` sandboxes | `203.0.113.128/25` | 16 |
| `--web` sandboxes | `198.51.100.0/25` | 16 |
| `--subscription --web` sandboxes | `198.51.100.128/25` | 16 |

In a network with base address B: B+1 is the bridge, B+2 squid, B+3 the
gateway, B+4 the sandbox. The pools are documentation ranges, which no
DNS answer points into. squid tells the kinds of sandbox apart by source
pool: read-only web access for the `--web` pools, the direct tunnel to
`subscription_hosts` for the `--subscription` pools. The gateway only
answers addresses from the pools.

The sandbox reaches squid by address (`http_proxy`, set per launch) and
the gateway by name: `sandbox-gateway` is mapped in the sandbox's
`/etc/hosts`, because the gateway's address differs per launch while the
agent configs that hold its URL are shared.

If squid or the gateway restarts, an `ExecStartPost` helper
(`~/.local/state/agent-sandbox/connect-networks.sh`) attaches it to every
running sandbox's network again. Networks left behind by a launch that
didn't exit cleanly (SIGKILL, crash, reboot) are removed at the next
launch. Networks are labelled `agent-sandbox.launch`:
`podman network ls --filter label=agent-sandbox.launch`.

## Notes

- A sandbox killed with SIGKILL may leave its `homes/ephemeral.*`
  directory behind; it is safe to remove.
- Up to 48 concurrent normal sandboxes, plus 16 each of `--subscription`,
  `--web` and `--subscription --web` sandboxes (one launch network each;
  see Networking).
- Sandboxes sharing a name (`--name NAME`) can't run at once while they keep
  state (`ephemeral_home_persist`): the second launch is refused, since
  both would write the same `keep/` directory.
- Two sandboxes can't use the same workspace at once (flock on the
  overlay).
- A container name collision is resolved automatically (a suffix is
  added); the first name is preferred.
- Logs: `journalctl --user -u agent-sandbox-squid` (egress),
  `agent-sandbox-gateway` (API calls).
