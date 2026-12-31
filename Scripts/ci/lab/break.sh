#!/bin/bash
# break.sh <set> "<what breaks>" : one commit that breaks the lab on purpose, pushed; then its revert, pushed with [skip ci]
set -euo pipefail
cd /home/claude/lab
[ "${KEEP:-}" = 1 ] || { git fetch -q origin +refs/heads/claude/ci-pipeline-lab2:refs/remotes/origin/claude/ci-pipeline-lab2; git reset -q --hard origin/claude/ci-pipeline-lab2; }; git clean -fdq -- KudosTests kudos-ao3-reader
python3 /home/user/breaks.py "$1"
git add -A; git diff --cached --stat | tail -15
git commit -q -m "CI lab: break it on purpose, $2

Undone by the next commit. This shows that the checks turn red.

Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>"
git push -q origin claude/ci-pipeline-lab2; b=$(git rev-parse HEAD); echo "break $b"
sleep 12
git revert --no-edit HEAD > /dev/null
git commit -q --amend -m "Revert \"CI lab: break it on purpose, $2\" [skip ci]

This reverts commit $b.

Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>"
git push -q origin claude/ci-pipeline-lab2; git log --oneline -1
