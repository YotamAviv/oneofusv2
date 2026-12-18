#!/bin/bash
# Phone apps before home statements, and after, reading and adding to the same streams, with and
# without a home statement. Needs the oneofus emulator. Retire once no one has an app older than
# 2.0.51.
set -e
cd "$(dirname "$0")/.."

OLD=v2.0.50+436
WORKTREE=build/old_app
STATE=$(mktemp)
trap 'rm -f "$STATE"' EXIT

if [ ! -d "$WORKTREE" ]; then
  git worktree add --detach "$WORKTREE" "$OLD"
  (cd "$WORKTREE" && flutter pub get)
fi
[ "$(git -C "$WORKTREE" describe --tags)" = "$OLD" ] || { echo "$WORKTREE is not $OLD"; exit 1; }
mkdir -p "$WORKTREE/test"
cp test/old_and_new_app_test.dart "$WORKTREE/test/"
cp lib/firebase_options.dart "$WORKTREE/lib/" # gitignored

for step in 0 1 2 3; do
  if [ $((step % 2)) -eq 0 ]; then dir=$WORKTREE; else dir=.; fi
  echo "=== step $step: $dir"
  (cd "$dir" && flutter test test/old_and_new_app_test.dart \
    --dart-define=fire=emulator --dart-define=step=$step --dart-define=state="$STATE")
done
