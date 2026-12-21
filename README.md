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

## New app in one command

```bash
scripts/new-app my-experiment "My Experiment"        # add --no-frontend for API only
# the same thing without the wrapper:
gh workflow run new-app.yml -f name=my-experiment -f display_name="My Experiment"
```

The [`New app`](.github/workflows/new-app.yml) workflow scaffolds from
`platform-app-template`, creates the private repo, deploys the app's stack,
onboards it to the shared clusters, waits until it passes `verify-live.sh`, and
reports the repo and app URLs in the run summary. It needs nothing on your
machine but `gh`: every credential is an Actions secret in this repo (below).
An agent with permission to dispatch workflows here can run it too.

Every step checks what already exists, so if a run fails, fix the cause and run
the same command again; it resumes.

> **Status:** written and linted, with the scripts tested against a local
> Pulumi backend, but not yet run against DigitalOcean. Expect to fix something
> on the first live run; use the `Canary` workflow for that.

### Secrets for the app workflows

Set these once in this repo (Settings → Secrets and variables → Actions). The
weekly [`Token health`](.github/workflows/token-health.yml) run fails, and
GitHub emails you, when any of them stops working.

| Secret | What it is | Used for |
|---|---|---|
| `PULUMI_ACCESS_TOKEN` | Pulumi Cloud token | this stack; app stacks too unless `APP_PULUMI_ACCESS_TOKEN` is set |
| `DIGITALOCEAN_TOKEN` | DigitalOcean **admin** token | this stack, onboarding, teardown |
| `DO_APP_DEPLOYER_TOKEN` | DigitalOcean custom-scoped token: `app` create/read/update/delete, `database` create/read | deploying apps; copied into each new repo as its `DIGITALOCEAN_TOKEN` |
| `REPO_ADMIN_TOKEN` | GitHub fine-grained token, **All repositories**, with Administration, Contents, Secrets and Workflows read/write | creating app repos and setting their secrets |
| `APP_PULUMI_ACCESS_TOKEN` | optional separate Pulumi token for apps | copied into each new repo as its `PULUMI_ACCESS_TOKEN` |

Also needed once:

- The DigitalOcean GitHub app set to **All repositories** (GitHub → Settings →
  Applications → DigitalOcean → Configure), so App Platform can build a repo
  the moment it exists.
- The [shared SaaS defaults](#shared-saas-defaults).
- `main` must accept pushes from GitHub Actions: onboarding commits the
  `trusted_app_ids` change to `main` before applying it. If you protect `main`,
  let the Actions bot bypass the rule.

If your Pulumi org isn't the repo owner's name, set the repository variable
`PULUMI_ORG`.

### What onboarding does

App Platform apps are not VPC members, so each app must be registered by UUID
as a trusted source on the shared clusters, and its DB user must be granted
schema privileges (PG15+). App tokens can't do either, by design. The
[`Onboard app`](.github/workflows/onboard-app.yml) workflow runs
`scripts/onboard-app.sh --ci`, which:

1. resolves the app's UUID and adds it to `trusted_app_ids`,
2. commits that to `main`, **then** runs `pulumi up` to reconcile the firewalls
   (so `main` never lags production),
3. grants the app's DB user `CREATE` on schema `public`, connecting as
   `doadmin` through a temporary firewall rule for the runner's IP, which it
   removes on exit.

`new-app.yml` calls it for you. Run it by hand
(`gh workflow run onboard-app.yml -f name=<app>`) for an app deployed some other
way; it is idempotent. `pulumi-up`, onboarding and offboarding share one
concurrency group, so only one of them writes to the prod stack at a time.

Apps come up before onboarding with `/api/health` reporting
`"database": "waiting"` and connect by themselves within about a minute of it.

<details>
<summary>Running onboarding from a laptop (fallback)</summary>

```bash
export PATH="/opt/homebrew/opt/libpq/bin:$PATH"   # psql, if installed via Homebrew libpq
export DIGITALOCEAN_TOKEN="$(cat ~/.config/platform/do-admin.token)"
./scripts/onboard-app.sh <app-name>
```

Without `--ci` the script applies the change first and then prints the commit
commands. **Merge that `trusted_app_ids` change immediately**: otherwise the
next CI `pulumi up` from `main` drops the app from the firewalls. Needs
`pulumi login`, `psql` and the admin DO token.

</details>

> **Harmless drift you'll see on refresh.** Onboarding re-PUTs the whole
> firewall rule list for its temporary IP, so the rules get new `uuid`s and
> `createdAt`. `pulumi preview --refresh` shows that as output-only changes
> while planning `0 to update`.

## Destroying an app

```bash
gh workflow run destroy-app.yml -f name=my-experiment -f confirm=my-experiment
# add -f delete_repo=true to delete the GitHub repo as well
```

[`Destroy app`](.github/workflows/destroy-app.yml) destroys the app's stack with
the admin token (the app-deployer token gets **403** on database deletes),
removes the stack, then removes the app's UUID from `trusted_app_ids` and
reconciles the firewalls. The repo is kept unless you ask for it to go. An app
on the shared SaaS defaults leaves nothing else to clean up.

By hand, the same thing is: `pulumi destroy` and `pulumi stack rm prod` in the
app's `infra/` with the admin token, then `./scripts/offboard-app.sh <app-uuid>`
here.

## Canary

[`Canary`](.github/workflows/canary.yml) creates `canary-<n>`, verifies it and
destroys it, repo included. Run it after changing anything in the new-app path.
Once it has passed a few times, give it the weekly schedule in its header.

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
> needs the admin token (see "Destroying an app").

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
| Manual | `new-app.yml`, `destroy-app.yml` | Create or tear down an app end to end |
| Manual / called | `onboard-app.yml`, `offboard-app.yml` | Trust or untrust an app on the shared clusters |
| Manual | `canary.yml` | Create, verify and destroy a throwaway app |
| Weekly | `token-health.yml` | Check every platform credential still works |

Merging to `main` is the normal way to apply changes to production. Onboarding
and offboarding also write to prod, but they commit their `trusted_app_ids`
change to `main` first, so `main` always describes production.

Secrets: see [Secrets for the app workflows](#secrets-for-the-app-workflows).

---|---|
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
