# Credential Gateway

The gateway is a Caddy instance running as a podman user service
(`agent-sandbox-gateway`), attached to each sandbox's own network and
reached in the sandbox as `http://sandbox-gateway:8080` (the name is
mapped in the sandbox's `/etc/hosts`, since the address differs per
launch). It fronts the API endpoints the agents talk to
and adds the credentials itself — **the keys never enter the sandbox**.
Agent configurations in `~/.config/agent-sandbox/agents/` (and
`sandbox_env` entries) refer to it through the `@GATEWAY@` placeholder,
which becomes `http://sandbox-gateway:8080`.

With no routes configured, the gateway isn't started and the agents have
no API access.

## Configuration

All in `~/.config/agent-sandbox/config` (bash):

```sh
# Where the gateway gets the credentials it adds (they never enter the sandbox)
gateway_secrets_backend=openbao        # openbao | vault | file
gateway_secrets_addr=                  # openbao/vault: https://vault.example.com
gateway_secrets_cacert=                # openbao/vault: PEM, if privately signed
gateway_secrets_file=$HOME/.config/agent-sandbox/secrets.json   # file backend
gateway_openbao_image=quay.io/openbao/openbao:latest
gateway_vault_image=docker.io/hashicorp/vault:latest
gateway_secret_field=api_key           # default secret field for routes without field=
```

### Routes

One route per API endpoint. Each route is one list entry (it may span
several lines):

```sh
gateway_routes=(
  "name=anthropic upstream=https://api.anthropic.com
   secret=secret/data/agent-sandbox/anthropic auth=header:X-Api-Key
   allow=POST:/v1/messages,POST:/v1/messages/count_tokens,GET:/v1/models,GET:/v1/models/*"
)
```

| Key | Meaning |
|---|---|
| `name=NAME` | Route name: lowercase letters, digits, `-`. In the sandbox the route lives at `http://sandbox-gateway:8080/NAME/...` |
| `upstream=URL` | `http(s)://host[:port][/path prefix]` of the real service |
| `secret=PATH` | Where the credential lives (see [Secrets](#secrets)); required with `auth=` |
| `field=FIELD` | Field holding the value (default: `gateway_secret_field`) |
| `auth=...` | How to send it: `bearer`, `header:NAME`, `header:NAME:SCHEME` (e.g. `header:Authorization:Bearer`), `basic:USER` (user is literal, password is the field), `basic-field:USERFIELD` (both from the secret). `secret=` and `auth=` must be set together |
| `allow=M:/path,...` | **Required.** Methods and paths the sandbox may use; everything else is refused with 403. `M` is `GET`, `HEAD`, `POST`, `PUT`, `PATCH`, `DELETE` or `ANY`; `*` is a wildcard. May be repeated |
| `cacert=FILE` | PEM file to trust for a privately signed HTTPS upstream |
| `git=PREFIX,...` | URL prefixes git should send through this route, as `GIT_CONFIG url.<gateway>/NAME/.insteadOf=<prefix>` (takes precedence over the repo's own git config, since the sandbox has no network of its own) |

Path prefixes are handled transparently: `/NAME` is stripped from the
sandbox URL, and an upstream path prefix (if the `upstream=` URL has one)
is added. Requests are logged with Caddy's `log`; the Caddy admin API is
bound to `localhost` inside the gateway container, unreachable from the
sandbox.

## Secrets

### file backend (`gateway_secrets_backend=file`)

`gateway_secrets_file` is a JSON object of named secrets, each an object
of fields, owned and readable only by you (`chmod 600`):

```json
{
  "anthropic": { "api_key": "sk-ant-..." },
  "github":    { "token": "ghp_...", "username": "mike" }
}
```

`secret=` names an entry, `field=`/`auth=` name fields inside it. The
gateway renders the Caddyfile from this file with `jq`; the file is
polled every 5 seconds and the config re-rendered on change (a bad edit
keeps the last good config). The file is checked on the host at every
agent start: ownership, mode, JSON shape, and that every route's
`field=`/`basic-field:` value exists and is non-empty — so a typo fails
now, not as a 502 later. It must not live inside the agent config or home
template folders.

### openbao / vault backend (default)

The gateway image bundles the OpenBao or Vault *agent* binary, which
logs in to `gateway_secrets_addr` with AppRole:

- `~/.config/agent-sandbox/approle/role_id` and `secret_id` (the
  directory is created `0700` by the agent)
- `secret=` is the KV v2 path, e.g. `secret/data/agent-sandbox/anthropic`
  — the agent reads the secret at `secret/<path>`; `field=` is a key in
  its `data` map
- `gateway_secrets_cacert` is used when the server has a private CA

The agent re-renders the Caddyfile from its template every 5 minutes
(`static_secret_render_interval`) and exits on retry failure, which makes
the systemd service restart the container. If the renderer or Caddy dies,
the container exits and is restarted; while the rendered config is
missing, the gateway is not considered up and agent launches wait up to
30 seconds for it.

## Claude subscription through the gateway

A Claude subscription (Pro/Max) can go through the gateway like an API
key, so the sandbox never holds your login: it sends a placeholder, and
the gateway replaces it with the real token. Unlike `--subscription`,
the sandbox needs no direct tunnel to Anthropic, and the agent cannot
read the token.

1. Create a long-lived token (valid for a year) with `claude setup-token`
   (on this machine, or in `agent --subscription --shell`). It prints
   `sk-ant-oat01-...`.
2. Store it in your secrets backend, e.g. in `secrets.json`:

   ```json
   "claude-subscription": { "token": "sk-ant-oat01-..." }
   ```

   (OpenBao/Vault: a KV v2 secret with a `token` field.)
3. Add a route that sends it as a Bearer token:

   ```sh
   gateway_routes+=(
     "name=claude upstream=https://api.anthropic.com
      secret=claude-subscription field=token auth=header:Authorization:Bearer
      allow=POST:/v1/messages,POST:/v1/messages/count_tokens,GET:/v1/models,GET:/v1/models/*"
   )
   ```

4. In `~/.config/agent-sandbox/agents/claude-managed-settings.json`,
   **remove `apiKeyHelper`**, point `ANTHROPIC_BASE_URL` at the route and
   set a placeholder token:

   ```json
   {
     "allowedProviders": ["customEndpoint"],
     "env": {
       "ANTHROPIC_BASE_URL": "@GATEWAY@/claude",
       "CLAUDE_CODE_OAUTH_TOKEN": "agent-sandbox-placeholder",
       "CLAUDE_CODE_DISABLE_NONESSENTIAL_TRAFFIC": "1"
     }
   }
   ```

5. Launch without `--subscription` (`claude_subscription=false`, the
   default). If you saved the token with `agent --claude-token` before,
   remove that copy: run `agent --claude-token` and enter nothing.

Why each piece matters:

- The placeholder makes Claude Code act as a subscription client: it
  sends `Authorization: Bearer <placeholder>` and the subscription's
  `anthropic-beta: oauth-...` header, which the gateway passes on. The
  placeholder can be any text; `sk-ant-...` values would trip the
  secret scan of the agents folder.
- `apiKeyHelper` must go: with it, Claude Code acts as an API key client
  and leaves out that header, so Anthropic would refuse the token.
- Set the placeholder in these managed settings, not in `sandbox_env`:
  from the managed settings `env`, Claude Code makes no direct calls to
  `api.anthropic.com` (from the process environment it tries a few
  profile lookups, which the proxy refuses; it still works).
- Features that need your account profile rather than the API (such as
  Claude in Chrome) don't work with a setup token, gateway or not.

## What the sandbox sees

- The route URL `http://sandbox-gateway:8080/NAME/...` — via `@GATEWAY@` in
  `~/.config/agent-sandbox/agents/*` and in `sandbox_env` entries.
  `no_proxy` includes the gateway's name and address, so it never goes
  through the egress proxy. The gateway answers only addresses from the
  sandbox networks' pools; anything else is dropped.
- Whatever credentials the client sends (`Authorization`, `X-Api-Key`,
  `Proxy-Authorization`, `Cookie`) are stripped before the upstream,
  except the one header the route's `auth=` sets — so the agent can
  bring its own keys to nothing.
- `X-Forwarded-*` headers are stripped, so upstreams never learn the
  request came from the sandbox network.
- Server-sent events stream without buffering (`flush_interval -1`).
- Requests outside `allow=` get `403`; `..` path segments (raw or
  `%2e`-encoded) are refused with `400`.
- If `egress_allow`/`egress_readonly` include the route's upstream host,
  the agent prints a warning at start: the sandbox could reach that
  service directly, bypassing the gateway's allowlist.

## Operations

- The gateway rebuilds and restarts automatically when anything it is
  built from changes (routes, backend, AppRole files, CAs): a checksum of
  the generated files is compared at every agent launch. `--update-gateway` forces a
  full rebuild and restart.
- Logs: `journalctl --user -u agent-sandbox-gateway`
- Generated state (image, config, Caddyfile template):
  `${XDG_STATE_HOME:-$HOME/.local/state}/agent-sandbox/gateway/`
- Quadlet: `~/.config/containers/systemd/agent-sandbox-gateway.container`
  (read-only rootfs, no-new-privileges, 128M memory)
- When routes are removed from the config, the gateway service is stopped
  and disabled at the next agent launch.
