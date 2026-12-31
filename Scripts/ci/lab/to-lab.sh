#!/bin/bash
# to-lab.sh <message> [release]  : puts the clean branch's files on the lab branch, plus what only the lab needs.
set -euo pipefail
cd /home/claude/kudos-ao3-reader
[ -d /home/claude/lab ] || git worktree add -q -B claude/ci-pipeline-lab2 /home/claude/lab origin/claude/ci-pipeline-lab2
cd /home/claude/lab
git fetch -q origin +refs/heads/claude/ci-pipeline-lab2:refs/remotes/origin/claude/ci-pipeline-lab2; git reset -q --hard origin/claude/ci-pipeline-lab2
git read-tree -u --reset claude/ci-pipeline
python3 - "${2:-}" <<'P'
import pathlib,sys
p=pathlib.Path('Scripts/ci/run-tests.sh'); s=p.read_text()
tail='${listed[@]+"${listed[@]}"} --out "$OUT/results-$SHARE.json"\n'
assert s.endswith(tail)
s=s[:-1]+''' || bad=1
echo "LAB-START $SHARE"
python3 -c 'import json,sys; print(json.dumps({k:[v["seconds"],v["result"],v.get("why","")[:300]] for k,v in json.load(open(sys.argv[1]))["tests"].items() if v["seconds"]>1 or v["result"]!="Passed"}))' "$OUT/results-$SHARE.json" | gzip -9 | base64 -b 4000
echo "LAB-END $SHARE"
if [ -n "${bad:-}" ]; then grep -E "error:|Fatal|crash|issue at" "$OUT/test-$SHARE.log" | cut -c1-900 | sort -u | head -60 || true; fi
exit "${bad:-0}"
'''
p.write_text(s)
p=pathlib.Path('.github/workflows/ci.yml'); s=p.read_text()
mark="      - name: The app after an update from an older version\n"
assert s.count(mark)==1
s=s.replace(mark,'''      - if: failure()
        name: LAB only
        run: |
          tail -260 out/test-screen.log | cut -c1-400 || true
          tail -60 out/fake-ao3.log || true
'''+mark)
p.write_text(s)
p=pathlib.Path('KudosTests/ConcealedWorkSweepTests.swift'); t=p.read_text()
a='        #expect(opened.contains(screen.revealedText), "\\(screen) never exposed its fixture after reveal")\n'
assert t.count(a)==1
t=t.replace(a,'''        if !opened.contains(screen.revealedText) { // LAB: what is shown instead
            var controller = host.window.rootViewController
            var names: [String] = []
            while let shown = controller {
                names.append(String(describing: type(of: shown)))
                if shown.presentedViewController == nil, let view = shown.viewIfLoaded {
                    let text = view.perform(Selector(("recursiveDescription")))?.takeUnretainedValue() as? String ?? ""
                    for (number, line) in text.split(separator: "\\n").prefix(40).enumerated() {
                        print("LAB issue at \\(number + 100) \\(line.prefix(200))")
                    }
                }
                controller = shown.presentedViewController
            }
            print("LAB issue at 000 \\(screen) \\(names)")
        }
'''+a)
p.write_text(t)
if sys.argv[1]=="release":
    p=pathlib.Path('Scripts/ci/plan.py'); s=p.read_text()
    s=s.replace('RELEASE = {"main", "claude/kudos-iphone-redesign-74f213"}','RELEASE = {"main", "claude/kudos-iphone-redesign-74f213", "claude/ci-pipeline-lab2"}  # LAB'); assert "LAB" in s; p.write_text(s)
P
case " $* " in *" fixture "*) git show f17f2a1a:.github/workflows/upgrade-fixture.yml > .github/workflows/upgrade-fixture.yml ;; esac
git add -A
git commit -q -m "CI lab: $1

Co-Authored-By: Claude Opus 5.6 <noreply@anthropic.com>"
git log --oneline -1; git diff --stat claude/ci-pipeline HEAD
