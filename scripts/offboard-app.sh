#!/usr/bin/env bash
# Remove an app from the shared clusters' trusted sources.
#
# Run AFTER the app's own stack has been destroyed (the "Destroy app" workflow
# does both in order). Idempotent: an ID that isn't listed is a no-op.
#
# Usage:
#   DIGITALOCEAN_TOKEN=<admin write token> ./scripts/offboard-app.sh [--ci] <app-uuid>
#
# With --ci the trusted_app_ids change is committed and pushed to main before it
# is applied. Without it, the change is applied and you commit it afterwards.
set -euo pipefail

CI_MODE=0
if [[ "${1:-}" == "--ci" ]]; then
  CI_MODE=1
  shift
fi
APP_ID="${1:?usage: offboard-app.sh [--ci] <app-uuid>}"
: "${DIGITALOCEAN_TOKEN:?set DIGITALOCEAN_TOKEN (admin, write scope)}"

if [[ ! "${APP_ID}" =~ ^[0-9a-f]{8}(-[0-9a-f]{4}){3}-[0-9a-f]{12}$ ]]; then
  echo "ERROR: '${APP_ID}' is not an app UUID." >&2
  exit 1
fi
cd "$(dirname "$0")/.."   # platform-infra repo root

if ! git diff --quiet -- Pulumi.prod.yaml || ! git diff --cached --quiet -- Pulumi.prod.yaml; then
  echo "ERROR: Pulumi.prod.yaml has uncommitted changes." >&2
  exit 1
fi

# Pulumi can't delete one list element by value, so rewrite the list without it.
REMAINING="$(pulumi config --json --stack prod | python3 -c "
import json, sys
ids = json.load(sys.stdin).get('platform-infra:trusted_app_ids', {}).get('objectValue') or []
if '${APP_ID}' not in ids:
    print('ABSENT')
else:
    print('\n'.join(i for i in ids if i != '${APP_ID}'))")"
if [[ "${REMAINING}" == "ABSENT" ]]; then
  echo "==> ${APP_ID} is not in trusted_app_ids; nothing to do."
  exit 0
fi
mapfile -t KEEP <<<"${REMAINING}"

echo "==> Removing ${APP_ID} from trusted_app_ids…"
pulumi config rm trusted_app_ids --stack prod
i=0
for id in "${KEEP[@]}"; do
  [[ -n "${id}" ]] || continue
  pulumi config set --path "trusted_app_ids[${i}]" "${id}" --stack prod
  i=$((i + 1))
done

if [[ "${CI_MODE}" == "1" ]]; then
  echo "==> Committing the change to main before applying it…"
  git add Pulumi.prod.yaml
  git commit -m "chore: untrust ${APP_ID} after teardown"
  git push origin HEAD:main
fi

echo "==> pulumi up (reconciling firewalls)…"
pulumi up --yes --stack prod

echo "==> Done. ${APP_ID} is no longer a trusted source."
if [[ "${CI_MODE}" != "1" ]]; then
  echo "    Commit and merge Pulumi.prod.yaml now so main matches production."
fi
