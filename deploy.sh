set -eou pipefail
set -x

no_changes() {
  any_diff=$(git status --porcelain)
  echo $any_diff
  [ -z "$any_diff" ]
}

no_changes
git checkout deploy
git reset --hard  main
./convert.sh
echo "blog.piovezan.ca" > docs/CNAME
# Only add the generated pages (which are gitignored on main) and the CNAME;
# never sweep in other ignored files like .DS_Store or editor swap files.
find docs -name index.html -print0 | xargs -0 git add --force --
git add docs/CNAME
git commit -m "auto-deploy"
git push --force
git checkout main
