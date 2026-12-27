#!/bin/bash
# Lets One Browser's "Google Play testing" workflow, and nothing else, act as a
# Google service account, without a key file. Run it once in Google Cloud Shell
# (shell.cloud.google.com, free), signed in as an owner of the project that the
# service account is in. It makes the account if there is none with that name.
# Running it again repairs the settings.
#
#   tools/setup_play_testing.sh NAME@PROJECT.iam.gserviceaccount.com
#
# It prints two values for the environment "play-testing" on GitHub. They aren't
# passwords: they are kept as secrets only so that public logs don't show them.
set -euo pipefail
ACCOUNT=${1:-}
[[ $ACCOUNT =~ ^([a-z0-9-]+)@([a-z0-9-]+)\.iam\.gserviceaccount\.com$ ]] || { sed -n '2,11p' "$0"; exit 1; }
NAME=${BASH_REMATCH[1]}
PROJECT=${BASH_REMATCH[2]}
# This repo's number (gh api repos/ismailahmedmv/onebrowser --jq .id). Unlike its
# name, nobody else can ever get it.
REPO=1512924257
POOL=github
PROVIDER=onebrowser
JOB="assertion.repository_id == '$REPO' && assertion.ref == 'refs/heads/main' && assertion.environment == 'play-testing'"
g() { gcloud --project "$PROJECT" --quiet "$@"; }

echo "Turning on the Google services it needs (free)…"
g services enable androidpublisher.googleapis.com iam.googleapis.com iamcredentials.googleapis.com \
  sts.googleapis.com cloudresourcemanager.googleapis.com
NUMBER=$(g projects describe "$PROJECT" --format='value(projectNumber)')
g iam service-accounts describe "$ACCOUNT" > /dev/null 2>&1 ||
  g iam service-accounts create "$NAME" --display-name="One Browser: uploads to Google Play testing"
if [[ -n $(g iam service-accounts keys list --iam-account="$ACCOUNT" --managed-by=user --format='value(name)') ]]; then
  echo "Careful: $ACCOUNT also has a key file. Whoever has that file can upload too."
  echo "If nothing else needs it, delete the key in Google Cloud > Service accounts > Keys."
fi

echo "Letting in one GitHub job…"
g iam workload-identity-pools describe $POOL --location=global > /dev/null 2>&1 ||
  g iam workload-identity-pools create $POOL --location=global --display-name="GitHub Actions"
if g iam workload-identity-pools providers describe $PROVIDER --location=global --workload-identity-pool=$POOL > /dev/null 2>&1; then
  ACTION=update-oidc
else
  ACTION=create-oidc
fi
g iam workload-identity-pools providers $ACTION $PROVIDER --location=global --workload-identity-pool=$POOL \
  --issuer-uri=https://token.actions.githubusercontent.com \
  --attribute-mapping=google.subject=assertion.sub,attribute.job=assertion.repository_id+\"/\"+assertion.environment \
  --attribute-condition="$JOB"
g iam service-accounts add-iam-policy-binding "$ACCOUNT" --role=roles/iam.workloadIdentityUser \
  --member="principalSet://iam.googleapis.com/projects/$NUMBER/locations/global/workloadIdentityPools/$POOL/attribute.job/$REPO/play-testing" \
  > /dev/null

cat <<END

Done. In GitHub: Settings > Environments > play-testing > Environment secrets, add:

PLAY_WORKLOAD_PROVIDER
projects/$NUMBER/locations/global/workloadIdentityPools/$POOL/providers/$PROVIDER

PLAY_SERVICE_ACCOUNT
$ACCOUNT

New settings can take five minutes to work.
END
