#!/usr/bin/env bash
set -xeou pipefail

# Paths below (defaults.yaml, styles.css, docs/) are relative to the repo root.
cd "$(dirname "$0")"

# Only docs/ is published, so only build Markdown files under it.
while IFS= read -r -d '' md_path; do
  dir_name=$(dirname "${md_path}")

  # Include the page's header.html (e.g. social-media meta tags) if it has one.
  header_flags=()
  if [[ -f "${dir_name}/header.html" ]]; then
    header_flags+=("--include-in-header=header.html")
  fi

  # ${arr[@]+"${arr[@]}"} expands an empty array safely under `set -u` in bash 3.2.
  pandoc --resource-path="${dir_name}" \
         --defaults defaults.yaml \
         ${header_flags[@]+"${header_flags[@]}"} \
         "${md_path}" \
         -o "${dir_name}/index.html"
done < <(find docs -name '*.md' -print0)
