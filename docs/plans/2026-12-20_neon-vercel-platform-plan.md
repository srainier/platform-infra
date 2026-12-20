# Platform v2: Neon + Vercel as the base, and how to get there

**Date:** 2026-12-20
**Status:** proposal, based on a one-day spike run the same day
**Supersedes:** `2026-04-13_platform-infra-brief.md` (DigitalOcean + Pulumi + copier)

## Recommendation

Build a **new single repository** (working name `platform`) rather than adapting
`platform-infra` and `platform-app-template` in place. Each app gets one Vercel
project and one Neon Postgres project, created from a command line by an agent.
Neon supplies the database, sign-in and data branching; Vercel supplies hosting
and a preview per git branch.

The goal is unchanged: an idea becomes a deployed app with a database, sign-in,
feature flags and observability without re-solving infrastructure. What changes
is the mechanism. Nothing is generated from a template, there is no shared
cluster, and no per-app keys are copied out of web UIs.

## Why new, not adapt

| | Adapt the two repos | New `platform` repo |
|---|---|---|
| `platform-infra` (Pulumi, DigitalOcean cluster, firewall onboarding, role split) | Every file is retired; nothing to adapt | Not carried over |
| `platform-app-template` (copier + Jinja) | Must be un-templated into real code first, which is a rewrite | Rendered once, then kept as a real, tested reference app |
| The two-repo split | Exists only because shared infra and per-app stacks were separate; that split disappears | One repo |
| Existing apps on DigitalOcean | Break mid-migration | Keep running until deliberately switched off |

The old repos stay untouched and working until Phase 5, then get archived. Any
other sessions still fixing the old stack should stop: that work has no future.

**Carried over** (as code or ideas, into the new repo):

- The FastAPI backend from `template/backend/app/`: `main.py`, `config.py`,
  `db.py` (start before the database is reachable, then retry), `api/health.py`,
  `api/notes.py`, `api/me.py`, `telemetry.py` (OpenTelemetry).
- The Next.js frontend from `template/frontend/`.
- The checkpoint idea from `docs/new-app-guide.md` and the machine-checkable
  scripts (`preflight`, `check-config`, `verify-live`). These become
  `platform doctor` and `platform verify`.
- The rule that agents never print secrets, and graceful degradation when an
  optional key is unset.
- `checks.yml` (pyright strict, ruff, pytest, biome) as the monorepo CI.

**Dropped:** Pulumi and Pulumi Cloud, the shared Postgres and Valkey nodes,
`onboard-app.sh`, the infra-admin / app-owner roles and scoped tokens,
`copier.yaml` and all Jinja, the hand-off key file, Clerk, Flagsmith and
Honeycomb. The iOS placeholder is deferred (see Open decisions).

## What the spike proved

All of this was run live on 2026-12-20 from a Claude Code cloud session, against
throwaway projects that have since been deleted.

| Capability | Result |
|---|---|
| Create a Neon branch with an expiry, via API | 0.36 s |
| Reset a branch from its parent | 0.49 s; data and users carried over |
| Sign-in on a branch | Set up automatically, with its own URL; a user created on main signed in on the branch with the same password; branch users did not leak back |
| Verify a sign-in token in Python (PyJWT against the public keys) | Works; the issuer is the branch's own auth host |
| Install the Neon integration and create a database from the Vercel CLI | Works with no browser |
| Preview deployment gets its own Neon branch | Works once preview branching is on; copy-on-write from production; a redeploy of the same git branch reuses it; production was unaffected |
| Preview address trusted for sign-in | Registered automatically by the integration, for each deployment |
| Deploy a preview from the session | 7–14 s |
| Query Neon from a cloud session | HTTPS and WebSocket work; raw Postgres TCP does not |

**Not tested:** a real browser sign-in on a deployed preview; a
GitHub-connected Vercel project (all deploys were CLI deploys); FastAPI running
on Vercel; anonymised branches; any pricing.

### Two things that rely on undocumented behaviour

Both worked, both could change, and Phase 1 replaces or guards each.

1. **Switching preview branching on by API.** There is no CLI flag and the
   documented connect endpoint ignores the setting. This call worked:

   ```text
   POST https://api.vercel.com/v1/storage/stores/{storeId}/connections?teamId={teamId}
   {
     "projectId": "{projectId}",
     "envVarEnvironments": ["production", "preview"],
     "type": "integration",
     "makeEnvVarsSensitive": false,
     "deployments": {
       "required": true,
       "actions": [{ "slug": "Neon", "environments": ["preview"] }]
     }
   }
   ```

   The documented alternative is one dashboard tick per app: Storage → the
   database → Connect to Project → "Create database branch for deployment" →
   Preview.

2. **Giving a CLI deploy a branch name.** Without a connected GitHub repo, the
   integration ran but reused production's database until the deploy carried
   `--meta githubCommitRef=<branch>`. Vercel's docs say a GitHub-connected
   project sets this by itself.

### Constraints found

- **Each Neon branch has its own hostnames** (database, auth, data API). A cloud
  session can only reach hosts on its environment's allowed list, and the agent
  tools accept exact hostnames only. A wildcard for Neon's hosts has to be added
  by a person in the environment's settings.
- **Python database tools cannot reach Neon from a cloud session**, because they
  need raw TCP. Migrations and integration tests run in the Vercel build or in
  CI. Ad-hoc queries from a session go over Neon's HTTPS SQL endpoint.
- **Preview branches get no expiry**, and with this integration they are only
  deleted when Vercel deletes the deployment (180 days by default, per Neon's
  docs). The platform has to set expiries itself.
- **A Neon API key cannot be confined to non-production branches** as far as the
  research found. See Guardrails.

## Target design

### Per app

- One directory `apps/<name>/` in the `platform` repo: a Next.js frontend and a
  FastAPI backend, deployed as one Vercel project.
- One Vercel project, connected to the `platform` repo with `apps/<name>` as its
  root directory.
- One Neon project, created by `vercel integration add neon` with sign-in
  enabled. It lives in the Vercel-billed Neon organisation ("Vercel: srainier")
  that the integration created.

One project per app, not a shared one, because branching and restore act on a
whole project. A shared project would make every preview a copy of every app's
data.

### Environments

| Environment | Vercel | Neon | Created by |
|---|---|---|---|
| Production | Production deployment from `main` | Default branch | Merge to `main` |
| Preview | Preview deployment per git branch | `preview/<branch>`, a copy-on-write branch of production with its own sign-in | Pushing a git branch |
| Local / agent session | none | Local Postgres for unit tests; HTTPS SQL against a preview branch for inspection | `platform` CLI |

### Repository layout

```text
platform/
├── AGENTS.md            # conventions, always loaded; the "how to add an app" procedure
├── apps/
│   └── reference/       # real, deployed, CI-tested app that agents copy from
│       ├── web/         # Next.js
│       └── api/         # FastAPI
├── kit/
│   ├── python/          # auth (JWKS), db, flags, telemetry; imported, never copied
│   └── ts/              # sign-in client wiring, API client
├── cli/                 # the `platform` command
└── .github/workflows/   # checks, nightly branch sweep, backups
```

### The `platform` CLI

Python, managed with `uv`, pyright strict, to match the existing toolchain.

| Command | Does |
|---|---|
| `platform app create <name>` | Copies `apps/reference`, creates the Vercel project, adds the Neon database, switches on preview branching, deploys, runs `verify` |
| `platform app destroy <name>` | Removes the database, the Vercel project and the directory; refuses without `--confirm-name` |
| `platform env create <app> <branch> --ttl 24h` | Pushes the branch, waits for the preview, sets the Neon branch expiry, prints the URL |
| `platform env list / reset / destroy` | Reads Neon branches as the source of truth; reset is reset-from-parent |
| `platform sql <app> <branch> "<query>"` | Runs SQL over HTTPS, for agents in a cloud session |
| `platform verify <app> [branch]` | Health, database, sign-in round trip, flag read; non-zero exit on failure |
| `platform doctor` | Checks tokens, allowed hosts, and that both undocumented behaviours still work |

### Credentials

Two keys in total, both already saved as network secrets on the "platform"
Claude environment: a Vercel token and a Neon API key. The agent never sees
either value. The old design needed five hand-copied keys per app.

### The other primitives

| Primitive | Choice | Why |
|---|---|---|
| Sign-in | Neon Auth, verified in FastAPI through the public keys | Users live in the app's database, so they branch with it |
| Feature flags | A `flags` table in the app's database, read through the kit | No key, and flag state branches with the data |
| Errors | Sentry, one project per app created by API (Phase 3) | Kept from the old stack; one org token covers all apps |
| Traces and logs | Keep the OpenTelemetry instrumentation; start with Vercel's logs | Decide on a backend in Phase 3 |
| Cache / queue | None by default; a Postgres-backed queue if needed | Removes the Valkey node |

## Plan

Each phase ends with a check that must pass before the next one starts.

### Phase 0: one-time setup (you, about 15 minutes)

1. Create an empty private repository `platform`.
2. Install Vercel's GitHub app on that repository.
3. In the "platform" Claude environment's settings: add the new repository, and
   add wildcards for Neon's and Vercel's hosts.
4. Decide Vercel Hobby or Pro (see Open decisions).

**Check:** a session on the "platform" environment can list Vercel projects and
Neon projects.

### Phase 1: walking skeleton (agent)

1. Render the current template once (frontend on, iOS off) into
   `apps/reference`, and delete everything Pulumi, DigitalOcean, Clerk,
   Flagsmith and Honeycomb.
2. Replace Clerk with Neon Auth: frontend sign-in wiring, and a
   `require_user` dependency that verifies the token against the public keys.
3. Deploy to Vercel with a Neon database from the integration. Run migrations
   in the build step.
4. Connect the Vercel project to the GitHub repository and push a branch.

**Checks, in order. Each is a gate:**

- **G1.** FastAPI runs on Vercel and reads and writes Neon through the pooled
  connection. *If this fails:* move the API to Next.js route handlers and
  continue all-TypeScript.
- **G2.** A plain `git push` of a new branch yields a preview with its own
  `preview/<branch>` Neon branch, with no `--meta` flag. *If this fails:* keep
  the `--meta` flag inside the CLI.
- **G3.** A person signs in on a preview in a browser, and the backend returns
  their user id.
- **G4.** Production data is unchanged after writes on the preview.

### Phase 2: make it repeatable (agent)

1. Extract `kit/python` and `kit/ts` from the reference app.
2. Write `AGENTS.md`.
3. Build the `platform` CLI, including `doctor`.
4. Add the nightly workflow that sets or enforces expiry on `preview/*` branches.

**Check:** an agent given only "create an app called `hello-2`" produces a
deployed, verified app with no human step, and `platform env create` then gives
it a working preview.

### Phase 3: flags and observability (agent)

1. `flags` table and kit helper, with a demo flag in the reference app.
2. Sentry project and DSN created by API inside `platform app create`.
3. Choose where traces and logs go.

**Check:** `platform verify` triggers a test error and finds it through
Sentry's API.

### Phase 4: guardrails and backups (agent, with your decisions)

1. Branch protection on `main`; production changes only by merge.
2. A scheduled dump of each production database to storage that no agent
   credential can reach.
3. A per-app data policy: full-copy previews for apps holding only your data,
   seeded or anonymised branches for apps with outside users.

**Check:** restore one app from the off-platform backup into a fresh Neon
project.

### Phase 5: retire the old platform (you approve each step)

1. Destroy remaining DigitalOcean apps (`hello-verify` is still listed in
   `trusted_app_ids`), then `pulumi destroy` on `platform-infra`.
2. Delete the Clerk applications, Flagsmith keys, Honeycomb keys and Sentry
   projects created for old apps.
3. Archive `platform-infra` and `platform-app-template`.

**Check:** the DigitalOcean bill shows no managed databases.

## Guardrails: what is and is not protected

- **Protected by structure:** production deploys only happen on merge to
  `main`; previews write to their own branch; Neon keeps a restore window, and
  a database deleted through Vercel is recoverable for 7 days per Neon's docs.
- **Not protected yet:** the Vercel token and the Neon key in the agent's
  environment can each delete production. Neither vendor is known to offer a
  preview-only credential. Until that is solved, the off-platform backup in
  Phase 4 is the real safety net, and apps with outside users should not go
  live before it exists.

## Cost

| | Today | Platform v2 |
|---|---|---|
| Fixed | About $30/month (Postgres + Valkey) | $0 on Vercel Hobby, or $20/month on Vercel Pro |
| Per app | $5/month or more per service | Usage-based; idle apps scale to zero |
| Neon | n/a | Free plan to start |

The v2 figures are vendor list prices from search extracts, not from the spike.
Check Vercel's and Neon's pricing pages before relying on them.

## Open decisions

| Decision | My default | Why it is yours |
|---|---|---|
| Vercel Hobby or Pro | Start on Hobby, move to Pro at the first app with outside users | Hobby is for non-commercial use; Pro costs $20/month |
| Keep FastAPI or go all-TypeScript | Keep FastAPI, subject to gate G1 | All-TypeScript removes the migrations-from-session limit and matches the sign-in library, but discards working code |
| Native iOS apps | Defer | Neon Auth's underlying library has no official Swift SDK; an iOS app would likely need Clerk for that app |
| Repository name | `platform` | Yours to name |

## State left by the spike

- The Neon integration is installed on the Vercel team, with Neon's Marketplace
  terms accepted. It created the Neon organisation "Vercel: srainier", which is
  now empty.
- The "platform" Claude environment exists, allows `neon.com` and `vercel.com`,
  and holds the two keys.
- All spike projects, databases and branches were deleted.
