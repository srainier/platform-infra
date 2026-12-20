# platform-infra

Shared infrastructure foundation for all projects. Provisions DigitalOcean managed Postgres and Valkey (Redis-compatible), a custom VPC, and a DigitalOcean Project using Pulumi (Python SDK). All resources are exported as stack outputs for per-app Pulumi stacks to consume via Stack References.

---

## Roles

This platform is operated by two roles. Today one person may hold both, but the
boundaries are real and enforced by Pulumi + DigitalOcean RBAC.

- **Infra-admin** — owns this repo (`platform-infra`). Pulumi org admin and
  DigitalOcean team Owner. Runs the one-time onboarding for each new app.
- **App-owner** — owns an app repo scaffolded from `platform-app-template`.
  Can self-serve deploy their app but **cannot** modify shared infra (firewall,
  clusters, VPC) or read **privileged** platform secrets — notably the Postgres
  `doadmin` password, which is never exported. They have Pulumi **Admin** on their
  own stack and **Read** on `platform-infra/prod`, plus a scoped DigitalOcean
  token (see "Granting a new app-owner").

  > **Note on shared Valkey:** The threat model here is accidents + isolation of
  > *privileged admin* secrets among *trusted* users — not multi-tenant isolation.
  > Valkey has no per-app credential, so its password/URL (`redis_password`,
  > `redis_url`) is a **deliberately shared** secret: every app-owner can read it
  > via `StackReference` and all apps share one Valkey instance. If you need cache
  > isolation between apps, that is a future per-app-cache story, not something the
  > current outputs provide.

---

## Prerequisites

**Accounts required:**
- [DigitalOcean](https://cloud.digitalocean.com) — cloud provider
- [Pulumi Cloud](https://app.pulumi.com) (free tier) — state backend; org name: `srainier`
- [GitHub](https://github.com) — CI/CD via Actions

**Tools required (local):**
- [uv](https://docs.astral.sh/uv/) — Python toolchain (`curl -LsSf https://astral.sh/uv/install.sh | sh`)
- [Pulumi CLI](https://www.pulumi.com/docs/install/) — IaC runner (`brew install pulumi/tap/pulumi`)

---

## First-Time Bootstrap

```bash
# 1. Clone and install dependencies
git clone https://github.com/srainier/platform-infra
cd platform-infra
uv sync

# 2. Authenticate
pulumi login                         # opens browser → Pulumi Cloud
export DIGITALOCEAN_TOKEN=<your-token>

# 3. Create and configure the prod stack
pulumi stack init srainier/prod
# Non-secret config is already in Pulumi.prod.yaml — no manual steps needed.

# 4. Deploy
pulumi up --stack prod
```

Once complete, all stack outputs are available via `pulumi stack output --stack prod`.

---

## SaaS Setup

See [`scripts/setup-saas.md`](scripts/setup-saas.md) for one-time account setup for Clerk, Flagsmith, Honeycomb, Sentry, and Pulumi Cloud, including where to store API keys.

---

## Shared SaaS defaults

Experiment apps share one Clerk Development application, one Sentry project,
one Honeycomb ingest key and one Flagsmith server-side key, so starting an app
needs no vendor UI. Create them once by following
[`scripts/setup-saas.md`](scripts/setup-saas.md#shared-defaults-for-experiment-apps),
then store them on this stack (copy each value, then run its line):

```bash
pbpaste | pulumi config set --stack prod default_clerk_publishable_key          # pk_test_…
pbpaste | pulumi config set --stack prod --secret default_clerk_secret_key      # sk_test_…
pbpaste | pulumi config set --stack prod --secret default_flagsmith_api_key     # ser.…
pbpaste | pulumi config set --stack prod --secret default_sentry_dsn            # https://…@…sentry.io/…
pbpaste | pulumi config set --stack prod --secret default_honeycomb_api_key     # hcaik_…, 64 chars
```

Commit `Pulumi.prod.yaml` (values are encrypted) and merge; CI's `pulumi up`
publishes them as the `default_*` outputs. Apps scaffolded from
`platform-app-template` fall back to these and can override any of them with
their own Pulumi config when they outgrow the shared set. Rotating a shared key
means updating it here and then running `pulumi up` in each app that uses it.

## Capacity

The `db-s-1vcpu-1gb` Postgres node hands out about 22 pooled connections. Each
app's pool reserves 3, so roughly **7 apps** fit. Tear experiments down when
they're done, or resize the node (`postgres_size`) before going past that.

---

## Adding a New Environment / Stack

```bash
pulumi stack init srainier/<env-name>
# Edit or copy Pulumi.prod.yaml → Pulumi.<env-name>.yaml with desired config values
pulumi up --stack <env-name>
```

---

## Onboarding a new app (admin)

App Platform apps are not VPC members, so each app must be registered as a
trusted source on the shared clusters, and its DB user must be granted schema
privileges (PG15+). App-owners cannot do this (by design). Run this once per
app, **after** the app-owner's first `pulumi up`:

```bash
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"   # psql, if installed via Homebrew libpq
export DIGITALOCEAN_TOKEN="$(cat ~/.config/platform/do-admin.token)"
pulumi preview --stack prod --refresh   # optional: confirm no drift first
./scripts/onboard-app.sh <app-name>
```

The script (idempotent) resolves the app's UUID, adds it to `trusted_app_ids`,
runs `pulumi up` to reconcile the firewalls, then grants the app's DB user
`CREATE` on schema `public`. Re-running it is safe.

This is the **one sanctioned exception** to "changes reach prod only via `main`"
(see [CI/CD](#cicd)): the script edits `Pulumi.prod.yaml` and applies it directly.
To keep `main` in sync with production, it requires a clean `Pulumi.prod.yaml` to
start and, on a config change, prints the exact commit commands to run
afterwards. **Merge that `trusted_app_ids` change immediately** — otherwise the
next CI `pulumi up` from `main` will drop the new app from the firewalls and
lock it out. If direct pushes to `main` are blocked, create a short-lived branch,
open a PR, wait for preview checks, and merge it right away.

Prerequisites: `pulumi login`, `psql` installed, and a write-scope DO token.

**What the app-owner sees.** Apps generated from `platform-app-template` after
its PR #9 come up on their first `pulumi up` with `/api/health` reporting
`"database": "waiting"`, and connect by themselves within about a minute of
onboarding, so no redeploy is needed. Older apps crash on startup until
onboarded and then need an explicit redeploy:
`doctl apps create-deployment <app-uuid>` (or a push to their `main`). A plain
`pulumi up` does **not** redeploy them, because nothing in the spec changed.

> **Harmless drift you'll see on refresh.** `onboard-app.sh` re-PUTs the whole
> firewall rule list for its temporary admin IP, so the rules get new `uuid`s
> and `createdAt`. `pulumi preview --refresh` shows that as output-only changes
> while planning `0 to update`.

## Offboarding an app (admin)

The `app-deployer` token can't delete an app's database, user or pool: DELETEs
return **403**, since it has no `database:delete` scope. Run the app's destroy with
the admin token, from the app repo:

```bash
cd <app-repo>/infra
DIGITALOCEAN_TOKEN="$(cat ~/.config/platform/do-admin.token)" pulumi destroy
pulumi stack rm prod
```

Then, **after** the destroy, open a PR here that removes the app's UUID from
`trusted_app_ids`. CI's `pulumi up` on merge drops it from both firewalls.
(Note: `pulumi preview --destroy` doesn't exist. Use `pulumi destroy --preview-only`.
It makes no API calls, so it can't tell you whether a token is allowed to delete.)

---

## Granting a new app-owner

Do this once per person. It gives them self-serve deploy of their own apps
without admin rights to the platform.

### Pulumi Cloud
1. Go to https://app.pulumi.com/srainier → **Settings → Teams**.
2. Create (or open) a team named `app-owners`. Add the person as a member.
3. Go to the `platform-infra` project → `prod` stack → **Settings → Permissions**.
4. Grant the `app-owners` team **Read** on this stack (needed so their app's
   `StackReference` can read outputs). Do **not** grant Write/Admin.
5. The app-owner creates their own app stack; whoever creates a stack is
   automatically its Admin, so no further grant is needed for their app.

### DigitalOcean
1. Go to https://cloud.digitalocean.com → **Settings → Team → Roles** (or
   **Members**) and create a **custom role** named `app-deployer` with:
   - App Platform: **Create, Read, Update, Delete** (`app:*`)
   - Databases: **Create** and **Read** only (so they can create their per-app
     db/user/pool but cannot change firewalls or resize/delete clusters)
   - Networking/VPC: **no write** (Read at most)
   - Everything else: none
2. Invite the person to the DigitalOcean team with the `app-deployer` role.
3. Have them generate a Personal Access Token (API → Tokens). With the custom
   role applied, the token inherits those scopes. They use it as
   `DIGITALOCEAN_TOKEN` locally and as a GitHub Actions secret in their app repo.

**If you are both admin and app-owner** (one DO account), you can't hold a second
role on your own team. Instead create a **custom-scoped** Personal Access Token
(API → Tokens → Generate New Token → *Custom Scopes*) with exactly:

- `app`: **create, read, update, delete**
- `database`: **create, read**

Pulumi reads the token only from `DIGITALOCEAN_TOKEN`. doctl contexts don't
carry over to Pulumi, and doctl can't display a saved token again. So when you
generate each token, save it to a private file as well as (optionally) a doctl
context:

```bash
mkdir -p ~/.config/platform && chmod 700 ~/.config/platform
(umask 077; pbpaste > ~/.config/platform/app-deployer.token)   # app-owner work
(umask 077; pbpaste > ~/.config/platform/do-admin.token)       # onboard-app.sh only
doctl auth init --context app-deployer                         # optional, for doctl
```

Use it per command: `DIGITALOCEAN_TOKEN="$(cat ~/.config/platform/app-deployer.token)" pulumi up`.
Keep the full-access token for `onboard-app.sh` and offboarding only.

> **Verified (2026-10, `hello-walkthrough`).** The scopes above were validated
> end to end with a real custom-scoped token: creating the per-app database,
> user, and connection pool on the shared cluster, creating and deploying the
> App Platform app, `pulumi refresh`, and the app repo's CI `pulumi up` all
> succeed. As intended, it got **403** on account info, VPC reads, and a
> `database:update` call (the `PUT` described below). Firewall and cluster
> changes require that same `database:update` scope.
>
> One caveat: DO populates a `DatabaseUser`'s `settings` on the server side, which
> appears as a diff on the next `pulumi up`. Applying it is a `PUT` that needs
> `database:update` and fails with 403. Apps scaffolded from
> `platform-app-template` set `ignore_changes=["settings"]` on the user to avoid
> this. If an older app hits it, run `pulumi refresh` and add that option rather
> than widening the token. Expect the `up` after any app-stack refresh to
> rewrite every service env var and redeploy once: DO returns env vars in its
> own order, which differs from the code.
>
> **Re-verified (2026-10, `hello-verify`)** on a fresh app with the same token:
> create, deploy, refresh, CI `pulumi up` and a no-change second run all
> succeed. DELETE on the app's db, user and pool returns **403**, so teardown
> needs the admin token (see "Offboarding an app").

---

## How App Repos Consume Outputs

App repos reference this stack's outputs via Pulumi Stack References. Example:

```python
import pulumi

platform = pulumi.StackReference("srainier/platform-infra/prod")

# Use the PUBLIC host from App Platform (apps are not VPC members).
postgres_host = platform.get_output("postgres_host_public")
postgres_port = platform.get_output("postgres_port")
postgres_admin_user = platform.get_output("postgres_admin_user")

redis_url = platform.get_secret_output("redis_url")  # public URI

vpc_id = platform.get_output("vpc_id")
do_region = platform.get_output("do_region")
```

> `get_secret_output()` is used for values marked secret (passwords, URLs containing credentials).

### Available Stack Outputs

| Output | Description |
|---|---|
| `postgres_cluster_id` | Managed Postgres cluster ID |
| `postgres_host` | Private hostname — **VPC only** (Droplets, not App Platform) |
| `postgres_host_public` | Public hostname — **use this from App Platform apps** |
| `postgres_port` | Port (usually 25060) |
| `postgres_admin_user` | Admin username |
| `redis_host` | Valkey private hostname — **VPC only** |
| `redis_host_public` | Valkey public hostname — **use this from App Platform apps** |
| `redis_port` | Valkey port |
| `redis_password` | Valkey auth password **(secret, shared across all apps)** |
| `redis_url` | Full Valkey connection URL, public URI **(secret, shared across all apps)** — App Platform apps use this |
| `redis_url_private` | Full Valkey connection URL, private/VPC URI **(secret)** |
| `vpc_id` | VPC ID for app resource placement |
| `do_region` | DigitalOcean region (`nyc3`) |
| `dns_zone` | Root domain (null — not yet configured) |
| `default_clerk_publishable_key` | Shared `experiments` Clerk Development app, publishable key |
| `default_clerk_secret_key` | Same Clerk app, secret key **(secret, shared)** |
| `default_flagsmith_api_key` | Shared Flagsmith server-side environment key **(secret, shared)** |
| `default_sentry_dsn` | Shared `experiments` Sentry project DSN **(secret, shared)** |
| `default_honeycomb_api_key` | Shared Honeycomb ingest key **(secret, shared)** |

> **`default_*` outputs** exist only once their config is set (see
> [Shared SaaS defaults](#shared-saas-defaults)). Apps use them unless they set
> their own value, so a new app needs no SaaS setup.

> **No cluster-level connection pool.** Each app creates its own PgBouncer pool
> (DO pools are per-database). The `postgres_connection_pool_host*` outputs were
> removed along with the unused `platform-pool`.

> **`postgres_admin_password` is intentionally not exported.** App-owners have Read on this stack via StackReference; no admin secret may be exported. The admin onboarding script reads `doadmin` credentials directly from the DO API in `onboard-app.sh`.

> **App Platform apps must use the `*_public` variants** — App Platform services are not VPC members and cannot reach private hosts.

> **Note on `redis_*` outputs:** The underlying engine is DigitalOcean Managed Valkey (Redis 8, Redis-compatible). Output keys use `redis_*` naming so app repos don't need changes.

---

## Running Locally

```bash
# Set env vars (copy .env.example → .env and fill in)
export DIGITALOCEAN_TOKEN=...
export PULUMI_ACCESS_TOKEN=...

# Preview changes without applying
pulumi preview --stack prod

# Apply changes
pulumi up --stack prod
```

---

## CI/CD

| Event | Workflow | Action |
|---|---|---|
| Pull request to `main` | `pulumi-preview.yml` | Lint + type-check + `pulumi preview`, posts output as PR comment |
| Push to `main` | `pulumi-up.yml` | Lint + type-check + `pulumi up --yes` |

Merging to `main` is the normal way to apply changes to production. The one
exception is admin app onboarding (`scripts/onboard-app.sh`), which applies the
`trusted_app_ids` config change directly; the admin must then merge that change
back to `main` so future CI runs do not remove the trusted source (see
[Onboarding a new app](#onboarding-a-new-app-admin)).

**Required GitHub Actions Secrets:**

| Secret | Description |
|---|---|
| `PULUMI_ACCESS_TOKEN` | Pulumi Cloud access token |
| `DIGITALOCEAN_TOKEN` | DigitalOcean API token |

Set at: repo Settings → Secrets and variables → Actions.

---

## Cost Estimate (Idle)

| Resource | Monthly cost |
|---|---|
| Managed Postgres (`db-s-1vcpu-1gb`) | ~$15 |
| Managed Valkey (`db-s-1vcpu-1gb`) | ~$15 |
| VPC | Free |
| DigitalOcean Project | Free |
| **Total** | **~$30/mo** |

Costs increase as you scale node count or upgrade instance sizes.
