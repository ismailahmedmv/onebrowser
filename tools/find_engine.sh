#!/bin/bash
# Says which earlier GitHub run already built this network engine for iPhone, iPad
# and Mac, so that it isn't built again: every Mac it takes means standing in line.
#   tools/find_engine.sh engine            prints the run's number, or nothing
#   tools/find_engine.sh engine --merged   only from a commit that is part of main
# The engine is the same if everything it's made of is: netcore/ and its build script.
# Nothing found, or GitHub not answering, isn't an error: then it's built.
set -uo pipefail
cd "$(dirname "$0")/.."
NAME=${1:?the name of the artifact}
REPO=repos/${GITHUB_REPOSITORY:?}

# Git's own fingerprints of the folder and of the script, in a commit on GitHub.
parts() {
  gh api "$REPO/git/trees/$1" --jq '.tree[] | select(.path == "netcore") | .sha' &&
    gh api "$REPO/contents/tools/build_netcore.sh?ref=$1" --jq .sha
}
WANT=$(git rev-parse HEAD:netcore HEAD:tools/build_netcore.sh) || exit 0

gh api "$REPO/actions/artifacts?name=$NAME&per_page=30" \
  --jq '.artifacts[] | select(.expired | not) | "\(.workflow_run.id) \(.workflow_run.head_sha)"' |
  while read -r run commit; do
    [[ $(parts "$commit") == "$WANT" ]] || continue
    if [[ ${2:-} == --merged ]]; then
      [[ $(gh api "$REPO/compare/$commit...main" --jq .status) =~ ^(ahead|identical)$ ]] || continue
    fi
    echo "$run"
    break
  done
exit 0
