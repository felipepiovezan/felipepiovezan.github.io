#!/usr/bin/env bash
set -eou pipefail
set -x

# Paths below (docs/, ./convert.sh) are relative to the repo root.
cd "$(dirname "$0")"

no_changes() {
  any_diff=$(git status --porcelain)
  echo $any_diff
  [ -z "$any_diff" ]
}

no_changes
git checkout deploy
# Return to main however the script exits, so a failed build/commit/push doesn't
# leave us on the deploy branch. --force is safe: no_changes guaranteed a clean
# tree, so the only local modifications here are the generated deploy files.
trap 'git checkout --force main' EXIT
git reset --hard  main
./convert.sh
echo "blog.piovezan.ca" > docs/CNAME
# Only add the generated pages (which are gitignored on main) and the CNAME;
# never sweep in other ignored files like .DS_Store or editor swap files.
find docs -name index.html -print0 | xargs -0 git add --force --
git add docs/CNAME
git commit -m "auto-deploy"
git push --force origin deploy
