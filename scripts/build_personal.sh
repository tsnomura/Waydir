#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."

case "$(uname -s)" in
  Darwin) platform=macos; core=libwaydir_core.dylib ;;
  *) platform=linux; core=libwaydir_core.so ;;
esac

core="third_party/waydir_core/$platform/$core"
changed=""
while IFS= read -r -d '' source; do
  if [ "$source" -nt "$core" ]; then
    changed="$source"
    break
  fi
done < <(git ls-files -z --cached --others --exclude-standard rust/waydir_core pubspec.yaml)
if [ -n "$changed" ]; then
  echo "waydir_core is out of date ($changed), building it"
  scripts/build_waydir_core.sh --keep-pdfium
else
  echo "waydir_core is up to date"
fi

version="$(git describe --tags --always --dirty)"
branch="$(git rev-parse --abbrev-ref HEAD)"
date="$(date +%Y-%m-%d)"
export WAYDIR_PERSONAL_LABEL="$version, $branch, $date"

flutter build "$platform" --release \
  "--dart-define=WAYDIR_PERSONAL_VERSION=$version" \
  "--dart-define=WAYDIR_PERSONAL_BRANCH=$branch" \
  "--dart-define=WAYDIR_PERSONAL_COMMIT=$(git rev-parse HEAD)" \
  "--dart-define=WAYDIR_PERSONAL_BUILD_DATE=$date" \
  "$@"
