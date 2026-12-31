#!/bin/bash
# jobs.sh <run>... : every job of the runs, in one line each
[ $# -gt 0 ] || set -- $(cat /home/user/runs.txt)
for r in "$@"; do gh api "repos/cidy02/kudos-ao3-reader/actions/runs/$r" --jq '"== \(.id) \(.name) \(.status) \(.conclusion) \(.head_sha[0:8]) \(.display_title)"'; gh api "repos/cidy02/kudos-ao3-reader/actions/runs/$r/jobs?per_page=50" --jq '.jobs[]|"  \(.id) \(.name): \(.status) \(.conclusion) \(.started_at[11:19]) \(.completed_at//""|.[11:19])" + ([.steps[]?|select(.conclusion=="failure")|" ✗ "+.name]|join(""))'; done
