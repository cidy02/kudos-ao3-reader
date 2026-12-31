#!/bin/bash
# log.sh <job id> : the job's log, saved and cleaned, path printed
f=/home/user/logs/$1.log; mkdir -p /home/user/logs; gh api "repos/cidy02/kudos-ao3-reader/actions/jobs/$1/logs" > $f.raw && /home/user/clean.sh $f.raw > $f; echo $f
