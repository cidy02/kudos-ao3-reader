# Small checks

A mistake that was made twice belongs here, so that nobody has to remember it. `run.sh` runs in CI on every push, in the
job "Checks".

To add one:

1. Make a folder named after the mistake, with an executable `check`. It gets one argument, the folder to look through,
   and looks nowhere else. Name the folders in it that matter (`KudosTests`, `kudos-ao3-reader`): the samples of all
   checks are in the repository too. It prints `file:line: what is wrong and what to do instead`, and answers 1; with nothing to
   say it answers 0. Shell or Python 3 without packages.
2. Make `samples/bad-<something>/`, a tiny tree with the mistake in it, and in it a file `EXPECT` with a few words that
   the complaint must contain. Make `samples/good-<something>/` with the nearest thing that is fine: that is what keeps
   the check from crying wolf.
3. `Scripts/checks/run.sh --self-test <name>`, then `Scripts/checks/run.sh <name>`.

A check without a bad and a good sample fails the run, and so does one that answers anything but 0 or 1.

Pick a rule that a pattern can decide without guessing. One that needs judgement belongs in
`docs/AGENT_ONBOARDING.md`. Older rules of the same kind are in `Scripts/check-invariants.sh`.
