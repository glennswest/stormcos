#!/bin/sh
# Point this checkout's hooks at .githooks/, which is committed.
#
# `.git/hooks` is not version controlled, so a hook that lives only there
# protects whoever set it up and nobody else. `core.hooksPath` moves the
# directory into the repo, so cloning gets the hook and editing it is a
# reviewable change.
set -e
root=$(git rev-parse --show-toplevel)
git -C "$root" config core.hooksPath .githooks
echo "hooks -> .githooks (pre-commit: check-secrets.py --staged)"
echo
echo "To bypass once, for a commit you are certain about:"
echo "    git commit --no-verify"
