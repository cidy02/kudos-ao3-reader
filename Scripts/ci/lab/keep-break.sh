#!/bin/bash
# keep.sh <minutes>: waits for the run in runs.txt. When GitHub had no Mac for a job, runs the failed jobs again.
# Ends when a job fails for a reason of its own, when the run is over, or when the time is up.
R=repos/cidy02/kudos-ao3-reader; run=$(head -1 ${RUNS:-/home/user/runs.txt}); end=$(( $(date +%s) + $1*60 )); seen=""
while [ "$(date +%s)" -lt $end ]; do
  state=$(gh api $R/actions/runs/$run --jq '"\(.status) \(.conclusion) \(.run_attempt)"' 2>/dev/null) || { sleep 20; continue; }
  jobs=$(gh api "$R/actions/runs/$run/jobs?per_page=60" --jq '.jobs[]|"\(.id)|\(.name)|\(.status)|\(.conclusion)"' 2>/dev/null)
  now=$(echo "$jobs" | grep -E '\|(success|failure|cancelled|timed_out)$' | sort)
  new=$(comm -13 <(echo "$seen") <(echo "$now")); [ -z "$seen" ] || [ -z "$new" ] || echo "$(date +%H:%M) $new"; seen=$now
  if [[ $state == completed* ]]; then
    lost=0
    for id in $(echo "$jobs" | awk -F'|' '$4=="cancelled"{print $1}'); do
      gh api "$R/check-runs/$id/annotations" --jq '.[].message' 2>/dev/null | grep -q "not acquired by Runner" && lost=1
    done
    if [ $lost = 1 ] && ! echo "$jobs" | grep -vE "CI passed|Compiler warnings|Checks" | grep -qE '\|(failure|timed_out)$'; then
      gh api -X POST $R/actions/runs/$run/rerun-failed-jobs > /dev/null && echo "$(date +%H:%M) no Mac: started again (was attempt ${state##* })"; seen=""; sleep 60; continue
    fi
    echo "$(date +%H:%M) over: $state"; exit 0
  fi
  sleep 45
done
echo "$(date +%H:%M) still going: $state"
