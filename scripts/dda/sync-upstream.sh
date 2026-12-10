#!/usr/bin/env bash
# Fast-forward fork main to twentyhq/twenty main, and open a PR into dda when a
# newer twenty/v* tag is not already in dda.
#
# Dry-run unless PUSH=1. The GitHub Action sets PUSH=1.
# REQUESTED_TAG=twenty/v2.72.0 limits the candidate to that tag.

set -euo pipefail

UPSTREAM_URL="${UPSTREAM_URL:-https://github.com/twentyhq/twenty.git}"
BASE_BRANCH="${BASE_BRANCH:-dda}"
MIRROR_BRANCH="${MIRROR_BRANCH:-main}"
PUSH="${PUSH:-0}"
REQUESTED_TAG="${REQUESTED_TAG:-}"
REPO_ROOT=$(git rev-parse --show-toplevel)

cd "$REPO_ROOT"

if [ "$PUSH" = "1" ]; then
  git config user.email "github-actions[bot]@users.noreply.github.com"
  git config user.name "github-actions[bot]"
fi

echo "Fetching ${UPSTREAM_URL}"
git fetch --no-tags "$UPSTREAM_URL" \
  "+refs/heads/main:refs/remotes/upstream/main" \
  "+refs/tags/twenty/v*:refs/remotes/upstream/tags/twenty/v*"
git fetch origin "$MIRROR_BRANCH" "$BASE_BRANCH"

mirror_status=0
if git merge-base --is-ancestor "origin/${MIRROR_BRANCH}" refs/remotes/upstream/main; then
  if [ "$PUSH" = "1" ]; then
    git push origin "refs/remotes/upstream/main:${MIRROR_BRANCH}"
  else
    echo "Would fast-forward ${MIRROR_BRANCH} to $(git rev-parse refs/remotes/upstream/main)"
  fi
else
  echo "Refusing to update ${MIRROR_BRANCH}: it is not an ancestor of upstream main. Resolve the divergence by hand. Not force-pushing." >&2
  mirror_status=1
fi

if [ -n "$REQUESTED_TAG" ]; then
  TAG_NAME="$REQUESTED_TAG"
else
  TAG_NAME=$(git for-each-ref --sort=-version:refname --format='%(refname:strip=4)' \
    'refs/remotes/upstream/tags/twenty/v*' | head -n 1)
fi

if [ -z "$TAG_NAME" ]; then
  echo "No upstream twenty/v* tag found." >&2
  exit 1
fi

case "$TAG_NAME" in
  twenty/v*) ;;
  *)
    echo "Tag must look like twenty/v2.72.0, got ${TAG_NAME}." >&2
    exit 1
    ;;
esac

TAG_COMMIT=$(git rev-parse "refs/remotes/upstream/tags/${TAG_NAME}^{}")
RECORDED=""
if [ -f deploy/dda/UPSTREAM_TAG ]; then
  RECORDED=$(tr -d '[:space:]' < deploy/dda/UPSTREAM_TAG)
fi
echo "Latest candidate ${TAG_NAME} (${TAG_COMMIT}); recorded ${RECORDED:-none}"

TAG_VERSION=${TAG_NAME#twenty/v}
RECORDED_VERSION=${RECORDED#twenty/v}
if [ -n "$RECORDED" ] && [ -z "$REQUESTED_TAG" ]; then
  OLDER=$(printf '%s\n%s\n' "$TAG_VERSION" "$RECORDED_VERSION" | sort -V | head -n 1)
  if [ "$OLDER" = "$TAG_VERSION" ] && [ "$TAG_VERSION" != "$RECORDED_VERSION" ]; then
    echo "${TAG_NAME} is older than recorded ${RECORDED}. Nothing to open."
    exit "$mirror_status"
  fi
fi

if git merge-base --is-ancestor "$TAG_COMMIT" "origin/${BASE_BRANCH}"; then
  if [ "$RECORDED" = "$TAG_NAME" ]; then
    echo "${TAG_NAME} is already in ${BASE_BRANCH}."
    exit "$mirror_status"
  fi
  echo "${TAG_NAME} is already in ${BASE_BRANCH}. Recording it in deploy/dda/UPSTREAM_TAG."
  if [ "$PUSH" != "1" ]; then
    echo "Would commit deploy/dda/UPSTREAM_TAG on ${BASE_BRANCH}."
    exit "$mirror_status"
  fi
  git checkout -B "$BASE_BRANCH" "origin/${BASE_BRANCH}"
  printf '%s\n' "$TAG_NAME" > deploy/dda/UPSTREAM_TAG
  git add deploy/dda/UPSTREAM_TAG
  git commit -m "chore(dda): record upstream ${TAG_NAME}"
  git push origin "HEAD:${BASE_BRANCH}"
  exit "$mirror_status"
fi

BRANCH="dda/upstream-${TAG_NAME//\//-}"
if [ "$PUSH" != "1" ]; then
  echo "Would merge ${TAG_NAME} into ${BRANCH} and open a pull request to ${BASE_BRANCH}."
  exit "$mirror_status"
fi

EXISTING=$(gh pr list --base "$BASE_BRANCH" --head "$BRANCH" --state open --json number --jq 'length')
if [ "$EXISTING" != "0" ]; then
  echo "Pull request for ${BRANCH} is already open."
  exit "$mirror_status"
fi

git checkout -B "$BRANCH" "origin/${BASE_BRANCH}"
if git merge --no-edit "$TAG_COMMIT"; then
  printf '%s\n' "$TAG_NAME" > deploy/dda/UPSTREAM_TAG
  git add deploy/dda/UPSTREAM_TAG
  git commit -m "chore(dda): record upstream ${TAG_NAME}"
  git push -u origin "HEAD:${BRANCH}"
  gh pr create --base "$BASE_BRANCH" --head "$BRANCH" \
    --title "Upgrade ${BASE_BRANCH} to ${TAG_NAME}" \
    --body "$(cat <<EOF
Merges upstream \`${TAG_NAME}\` into \`${BASE_BRANCH}\`.

Re-check the core-patch list in \`DDA-DEPLOY.md\` and resolve conflicts in our files only. Do not reset \`${MIRROR_BRANCH}\`; the mirror job fast-forwards it separately.

After merge, the image workflow builds on the push to \`${BASE_BRANCH}\`. Deploy that tag only after a database backup.
EOF
)"
else
  git merge --abort
  git push origin "${TAG_COMMIT}:refs/heads/${BRANCH}"
  gh pr create --draft --base "$BASE_BRANCH" --head "$BRANCH" \
    --title "Upgrade ${BASE_BRANCH} to ${TAG_NAME} (conflicts)" \
    --body "$(cat <<EOF
\`${TAG_NAME}\` does not merge cleanly into \`${BASE_BRANCH}\`. This draft branch points at the upstream tag so GitHub shows the conflicts.

Resolve them locally from \`${BASE_BRANCH}\`, keep our changes under \`deploy/\`, \`scripts/dda/\`, \`DDA-DEPLOY.md\`, and \`.github/workflows/dda-*.yaml\`, and set \`deploy/dda/UPSTREAM_TAG\` to \`${TAG_NAME}\` in the merge commit.
EOF
)"
fi

exit "$mirror_status"
