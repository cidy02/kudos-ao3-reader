# Speed runs

Times the running app with a big invented library, and shows which function a gain came from.

## What is measured

The app walks itself through what a person waits for: launch, tab switches, scrolling, opening long lists, opening a
work, turning pages, typing in search, AO3 results, Browse (`kudos-ao3-reader/SpeedRun/SpeedTour.swift`). For each step
it reads the main run loop, so any stretch in which the app could not answer a touch counts, whatever caused it:

| Figure | Meaning |
|---|---|
| finished after | From the action to the end of the last frame's worth of work (8 ms), late arrivals included |
| answers again after | From the action to the end of the last freeze of 50 ms or more |
| longest freeze | The longest single stretch without an answer |
| main thread work | CPU time of the main thread. The steadiest figure on a computer that does other things too |
| all threads' work | CPU time of every thread, so work moved to the background still shows |
| late frames | While scrolling, milliseconds late per second. Apple calls over 10 critical |

Not measured: the system's own render process, the web view's process that draws book pages, the delay before a touch
reaches the app, AO3's answer times, and the app's check for updated works (seeded works aren't due for one).

## Rules that keep it honest

- Release settings plus one flag, `KUDOS_SPEED`, on the app target alone. Without the flag none of `SpeedRun/` compiles.
- Every run starts a new process on a byte-for-byte copy of one kept library. The files are in the disk cache.
- Builds take turns, and the order changes each round. `NAME-again` runs one build under a second name: a difference
  smaller than the one between those two is chance, and `compare.py` says "no clear change".
- `compare.py` also compares what was saved, what each step did and what the screens showed, and judges no build that
  differs. A build that skips work is quick too. The app is left as a person leaves it, so saving is its own doing.
- A change needs 5 rounds or more, and has to be at least 10%.
- The library starts with nothing to catch up on, and a run that finds upkeep to do isn't used.
- A gain counts once its function shrinks in the recording, and once taking the change out brings the slowness back.
- A simulator runs at the Mac's speed. It ranks the work; how it feels on a phone needs a phone.

The speed build has its own bundle id (`com.cidy02.Kudos.speed`), so it never opens a real library, and it answers every
web request itself from invented pages. AO3 is never contacted.

## Using it

```sh
export KUDOS_SPEED_DONOR=~/Kudos_App/redesign    # a checkout with Vendor/, Packages/ and build/ filled
Scripts/speed/speed.sh build base origin/claude/kudos-iphone-redesign-74f213
Scripts/speed/speed.sh build mine my-branch
Scripts/speed/speed.sh library 10000 base        # once a day
Scripts/speed/speed.sh runs ~/speed-out 8 base base-again mine
Scripts/speed/speed.sh record ~/speed-flame base
```

`.github/workflows/speed.yml` does the same on GitHub's hosted Macs for the builds listed in `plan.txt`.
