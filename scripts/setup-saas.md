# SaaS Service Setup Checklist

This checklist covers one-time account-level setup for each SaaS service used across the platform. Experiment apps share one set of Clerk, Flagsmith, Sentry and Honeycomb credentials, created once here; a per-app set is optional and lives in the app's own Pulumi config.

---

## Pulumi Cloud

**Purpose:** State backend for all Pulumi stacks (platform-infra and per-app stacks).

**One-time setup:**
- [ ] Create account at https://app.pulumi.com (free tier)
- [ ] Note your org name — used in Stack Reference paths (`srainier/platform-infra/prod`)
- [ ] Generate a personal access token: Account → Access Tokens

**Credential ownership — two roles, two tokens:**

| Token | Owner | Used in |
|---|---|---|
| `PULUMI_ACCESS_TOKEN` (admin, org-admin scope) | **Infra-admin** | this repo (`platform-infra`) CI/CD |
| `PULUMI_ACCESS_TOKEN` (app-owner's own token) | **App-owner** | their app repo CI/CD |

App-owners generate their own Pulumi access token and store it as a GitHub Actions
secret in their app repo. They do **not** use the admin token. See README →
"Granting a new app-owner" for how to give an app-owner Read access to the
`platform-infra/prod` stack outputs.

**Where to store (infra-admin):**
| Secret | Location |
|---|---|
| `PULUMI_ACCESS_TOKEN` | GitHub Actions Secret (this repo only) |

---

## DigitalOcean

**Purpose:** Cloud provider for all managed infrastructure (Postgres, Valkey, VPC, etc.).

**One-time setup (infra-admin):**
- [ ] Create account at https://cloud.digitalocean.com
- [ ] Generate a personal access token with read + write scope: API → Tokens
- [ ] Ensure your account has enough quota for managed databases

**Credential ownership — two roles, two tokens:**

The `DIGITALOCEAN_TOKEN` for **this repo** (`platform-infra`) is the
**infra-admin's** token (full write scope — manages clusters, firewalls, VPC).
App repos use a **separate, scoped token** issued to each app-owner via the
`app-deployer` custom role (App Platform + database create/read only; no
firewall or cluster write access). App-owners must **not** use the admin token.
See README → "Granting a new app-owner" for click-by-click setup.

**Where to store (infra-admin):**
| Secret | Location |
|---|---|
| `DIGITALOCEAN_TOKEN` (admin, write scope) | GitHub Actions Secret (this repo only) |

---

## Shared defaults for experiment apps

Create each of these **once**. They are stored as config on this stack and
exported as `default_*` outputs (README → "Shared SaaS defaults"); every
experiment app uses them, so there is no per-app SaaS setup. An app that needs
isolation later sets its own values in its own Pulumi config.

Each vendor shows look-alike keys. The formats below are the reliable check.

### Clerk → `default_clerk_publishable_key`, `default_clerk_secret_key`

- [ ] Create an application named `experiments`. Keep the **Development**
      instance (a Production instance needs a custom domain).
- [ ] Configure → Developers → API keys: copy the **Publishable key**
      (`pk_test_…`) and the default **Secret key** (`sk_test_…`).
- All experiment apps share this user pool.

### Flagsmith → `default_flagsmith_api_key`

- [ ] In the one project the free plan allows, **Production** environment →
      SDK Keys → **Create Server-side Environment Key** named
      `experiments-backend`. It starts with `ser.`; the client-side key at the
      top of that tab is the wrong one.
- [ ] Features → create `hello_banner` if it doesn't exist (the template's demo
      flag). Prefix later flags with the app name.

### Sentry → `default_sentry_dsn`

- [ ] Create a **FastAPI** project named `experiments`; copy its **DSN** (a
      full URL containing `@`).
- Apps tag every event with `app:<app-name>`; filter on that tag.

### Honeycomb → `default_honeycomb_api_key`

- [ ] Environment `prod` → API Keys → **Ingest** → Create, named `experiments`,
      with "can create datasets" on. Copy the **64-character** `hcaik_…` value
      from the creation dialog (the 32-character Key ID is not the key).
- Each app reports under its own `service.name`, so it gets its own dataset.

---

## GitHub Actions Secrets Summary

Secrets required in **this repo** (`platform-infra`) — held by the **infra-admin**:

| Secret | Description |
|---|---|
| `PULUMI_ACCESS_TOKEN` | Pulumi Cloud access token (admin) |
| `DIGITALOCEAN_TOKEN` | DigitalOcean API token (admin, write scope) |

App repos use the **app-owner's** own tokens (scoped `app-deployer` DO token +
their personal Pulumi access token). They do **not** use the admin tokens above.

> Secrets are set at: GitHub repo → Settings → Secrets and variables → Actions
