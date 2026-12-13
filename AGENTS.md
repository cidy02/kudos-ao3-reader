# AGENTS.md — How AIs work on Kudos

> **Read this file, [`TASKS.md`](TASKS.md), and [`README.md`](README.md) before editing any code.**
> This project is worked on by multiple AIs (Claude, Codex) plus the human owner.
> This file is the contract that keeps us from clobbering each other's work.

## Operational docs (read the ones your task touches)

| Doc | When |
|---|---|
| [`docs/AGENT_ONBOARDING.md`](docs/AGENT_ONBOARDING.md) | Always — pitfalls + definition of done |
| [`docs/ARCHITECTURE_MAP.md`](docs/ARCHITECTURE_MAP.md) | Finding where anything lives |
| [`docs/DATA_AND_PERSISTENCE_INVARIANTS.md`](docs/DATA_AND_PERSISTENCE_INVARIANTS.md) | Models, backup, sync, deletion, import |
| [`docs/AO3_NETWORKING_POLICY.md`](docs/AO3_NETWORKING_POLICY.md) | Anything that talks to AO3 |
| [`docs/REGRESSION_TEST_MATRIX.md`](docs/REGRESSION_TEST_MATRIX.md) | Before claiming "done"; where new tests go |

**Codebase map (optional, local):** if this worktree has `graphify-out/graph.json`
(gitignored, per worktree; scope in [`.graphifyignore`](.graphifyignore)), ask it
before grepping for where something lives or what touches it. Run from the worktree
root and lead with symbol names: `graphify explain "<Symbol>"` (`"<path>::<Symbol>"`
when ambiguous), `graphify path "<A>" "<B>"` (add `--undirected` if no path is found);
`graphify query "<question>" --budget 2000` seeds on keywords, so vague wording returns
noise. Cross-file call edges are best-effort — confirm before relying on them. No
graph? Search normally — don't build one for a single task (`/graphify` is a Claude
Code skill that runs LLM extraction). Never read `graph.json` directly (~23 MB), and
still read the code you change. `.githooks/` refreshes the code graph after commits, merges, rebases
and branch switches in worktrees that opted in (`git config --worktree core.hooksPath
.githooks`); doc edits need `/graphify --update`. Don't run `graphify hook install`.

## Project in one paragraph

Kudos is a native **SwiftUI + SwiftData** reader for Archive of Our Own, targeting
**iOS / iPadOS / macOS** (AGPL-3.0). It scrapes AO3's public HTML with SwiftSoup
(AO3 has no API), imports works as EPUBs, and reads them in a native reader. See
[`README.md`](README.md) for features and build instructions, and
[`docs/PROJECT_PHILOSOPHY.md`](docs/PROJECT_PHILOSOPHY.md) for the product
direction, design/engineering principles, and the final guiding principle every
contribution is measured against.

## Branches — `main` is gated; features stack on `merge-test`

*(Updated 2026-07-07; supersedes the earlier "just commit to main" rule.)*

- **`main`** (origin default; **public** `github.com/cidy02/kudos-ao3-reader`) = last
  human-approved state. **Never commit to it directly** — merging requires the human
  UI approval gate in `TASKS.md` ("UI Consistency & Density Audit").
- **`merge-test`** = integration branch: a linear chain of every feature since T-65.
- **Feature work**: one focused branch per task, created from the current tip of the
  stack (check `TASKS.md`'s newest rows for the tip), with its own T-xx row,
  verification evidence, and an adversarial review before merging.
- **Android** *(owner rule, 2026-12-13; replaces "Android work happens on `kudos-ao3-reader-android`")*:
  all Android code lives in **`android/` on the iOS integration branch
  `claude/kudos-iphone-redesign-74f213`**. Cut each Android working branch from that
  branch's newest commit and name it `claude/android-parity-<area>`; never push to the
  integration branch, `main`, `merge-test` or `kudos-ao3-reader-android` directly, and
  never open or merge a pull request (the owner lands Android work after review).
  **`kudos-ao3-reader-android`** is now a frozen record: never merge into it, rewrite
  its history or delete it until the owner retires it. Its last unique Android work
  (the Home resume cards) moved into `android/` on `claude/android-parity-consolidate`.

**Reader (per-platform, one codebase):** `BookReaderView` routes **iOS → Readium**
(`Features/ReaderReadium/`, the Readium Swift Toolkit) and **macOS → the legacy
WKWebView reader** (`Features/Reader/ReaderView.swift` + `ReaderController.swift`, which
are `#if os(macOS)`-guarded, so they're excluded from iOS). Readium's navigator is
UIKit-only, hence the macOS fallback. Readium SPM products are scoped `platformFilter = ios`.

## Roles & responsibilities

**Human (cidy02)** — owns product decisions, final approval, and anything
outward-facing (GitHub auth, repo visibility, releases). Tiebreaker on conflicts.
**Ask the human before:** publishing/going public, force-pushing, deleting
branches, or changing the bundle id / signing / `DEVELOPMENT_TEAM`.

**Claude** — broad scope: features, refactors, test/lint/CI tooling, simulator
verification (screenshots), git operations, and keeping `TASKS.md` + project
memory current. Maintains persistent project memory across sessions.

**Codex / other coding models** — focused implementation of a **single claimed
task**. ⚠️ *History:* an earlier Codex session copied the whole Readium migration
onto `test/card-lists` and reverted other agents' UI work — the rules below exist
to prevent a repeat. If you are Codex: **claim one task in `TASKS.md`, stay on its
branch, touch only its files, and never revert another agent's commits.**

## Before you touch code (mandatory)

1. Read **`AGENTS.md`** (this), **[`TASKS.md`](TASKS.md)**, **[`README.md`](README.md)**.
2. The bug / feature-idea / UI-polish trackers are now consolidated **into
   [`TASKS.md`](TASKS.md)** (the Bugs / Feature Ideas / UI Polish registries).
3. If your work touches the reader or the migration, read
   **`READIUM_MIGRATION_NOTES.md`** (gitignored, local-only — ask the human if absent).
4. Run `git status` + `git branch --show-current`. Know where you are and that the
   tree is clean before you start.
5. **Claim your task in `TASKS.md`** (set `Owner` + `🔄 IN PROGRESS`) before editing.
   If a task is already in progress under another owner, pick a different one.

## Git workflow

- **One task = one owner = one logical change.** Commit when it builds + tests pass;
  don't sit on a large uncommitted diff.
- **Commit messages:** imperative subject; short body explaining *why*; end with
  your own co-author trailer, e.g.
  `Co-Authored-By: Claude Opus 4.8 <noreply@anthropic.com>`.
- **Branching:** see "Branches" above — one feature branch per task off the stack's
  tip; never commit to `main` directly.
- **Pushing:** push your feature branch as you go (`git push -u origin <branch>`).
  A `could not resolve host` failure is a transient DNS hiccup — just retry.
- **First build on a fresh clone:** run **`Scripts/fetch-fluidaudio.sh`**. The
  Core ML Kokoro TTS engine builds against a patched FluidAudio at
  `Packages/FluidAudio`, which is gitignored like `Vendor/` (MuPDF) — the repo
  tracks the pinned upstream revision plus `Scripts/fluidaudio-kudos.patch`,
  not the 6.4 MB tree. Without it the iOS target fails to resolve.
- **Verify before commit:** `Scripts/lint.sh` (SwiftLint gate) and `Scripts/test.sh`.
  Build **both** iOS (resolves the Readium SPM graph) and **macOS** (legacy reader,
  no Readium) before claiming a cross-platform change is done. Build with
  `CODE_SIGNING_ALLOWED=NO` for the simulator.

## `project.pbxproj` — handle with care (top conflict source)

The project uses `objectVersion = 90` with **deterministic IDs** and
**file-system-synchronized groups**.

- **Adding a Swift file? Do NOT edit `project.pbxproj`.** Files under
  `kudos-ao3-reader/` and `KudosTests/` are auto-included by the synchronized group.
- **xcodebuild/Xcode rewrites `project.pbxproj` cosmetically on build** (app
  name/path, quote removal, key reordering). If you did **not** intentionally
  change the project, revert that churn before staging:
  `git checkout -- AO3_App_OpenSource.xcodeproj/project.pbxproj`.
- **Adding a target or build phase** needs careful hand-editing — mirror the app
  target and use the `…5xxxxx` ID block to avoid collisions. This is high-conflict:
  note it in `TASKS.md` and let **one** agent own pbxproj changes at a time.
- The project has the Readium SPM products (`platformFilter = ios;`) and a Run Script
  that strips Readium bundle xattrs — don't clobber these.

## Sensitive / never-commit

- Build artifacts: `build/`, `DerivedData/`, `*.ipa`, `*.dSYM` (gitignored — keep it so).
- Local-only notes: `READIUM_MIGRATION_NOTES.md`, `*_NOTES.md`, `*prompt*` (gitignored).
- The repo is **public**. The Apple `DEVELOPMENT_TEAM` in `project.pbxproj` is
  scrubbed to `""` — keep it empty when you commit (Xcode re-adds your team locally
  under Automatic signing; don't commit that back).
- Never commit secrets/tokens or personal identifiers. The repo is public.

## Handoff protocol — leave work pickup-ready

When you stop (finished, blocked, or out of context), do **all** of:

1. **Land the code** — commit working changes (build + tests green). If you must stop
   mid-change, commit as `WIP: …` and state exactly what's unfinished.
2. **Clean tree** — `git status` shows no stray edits (revert pbxproj churn).
3. **Update `TASKS.md`** — move your task's status (→ `✅ DONE` / `⛔ BLOCKED` /
   `✋ HANDOFF`), record the commit SHA(s) + branch, and write a one-line **Next
   step** and any **open question**.
4. **Push** (if push-as-you-go) and note in `TASKS.md` whether the change still
   needs **porting** to the other branch.
5. Don't leave another agent's in-progress files half-edited.

The next agent should continue from `TASKS.md` + your commit with **zero archaeology**.

## Conventions that reduce context loss

- Prefer small, reviewable commits over big drops.
- Match the surrounding code style. The codebase is **hand-wrapped**; SwiftFormat is
  **advisory, not enforced** — do not bulk-reformat.
- Keep the **`TASKS.md`** registries current: move fixed bugs to the Bugs registry,
  and update the Feature Ideas / UI Polish registries as items land.
- When you verify UI in the simulator, say what you saw (and how) in the commit body
  or `TASKS.md`.

  ## UI Consistency
  - UI modernization must preserve or improve information density, a visually cleaner design that reduces scanability or hides metadata is considered a regression unless explicitly approved.
    - New UI elements should be consistent with existing elements, unless explicitly approved.

## Rules that exist because an agent broke them

Short list, all of it scar tissue. Antigravity (agy/Gemini) also gets these injected at session start by
`.agents/hooks.json`; Claude and Codex should read them here.

1. **Never delete an accessibility branch.** A branch on `dynamicTypeSize.isAccessibilitySize` (or any other
   accessibility special case) is there because the ordinary layout was tried first and failed at large text
   sizes — the comment above it usually says exactly how. Replacing it with "the modern native way" re-creates
   the bug it exists to prevent. On 2026-11-04 two different agents did this within an hour; one reinstated,
   word for word, the failure its own deleted comment described. If you think a branch is now redundant, say so
   in your handback and leave the code alone.
2. **A test must prove a human can reach the content**, not that a modifier is present. Both of those agents
   shipped passing tests: they asserted a `safeAreaInset` existed, which says nothing about whether the last
   row can be scrolled into view.
3. **A screenshot is one scroll position.** Before calling something missing, check whether it is simply below
   the fold, or absent from the fixture. "Home's Reading Now carousel is missing" and "the All Works card is
   missing" were both false for this reason.
4. **Never weaken a guard to make a screenshot match a mockup.** `showsAO3Actions: ao3WorkID != nil` hides
   Give Kudos for a work with no AO3 page; the right fix was a fixture with an AO3 id, not removing the guard.
5. **Run the build check before handing back** (`build-check.sh <worktree>`) and never write "BUILD OK" unless
   you saw it print that. Agents never run `xcodebuild` directly — one heavy job at a time.
6. **`build-check.sh` compiles; it does not run the tests.** So "BUILD OK" says your code builds, never that
   a test you added passes. A test can compile and still be impossible to pass — FID48's required a launch
   route that no test host has, and it failed in the gate after the lane reported green. If you add a test,
   say in your handback that it is unrun, and make sure it depends only on what a plain test host provides.
7. **Stay in the files your brief names.** If the real fix lives elsewhere, say so instead of reaching for it:
   another lane may own that file right now.
8. **Say what you could not verify.** An honest gap is worth more than a confident wrong claim, and the
   orchestrator checks anyway.
9. **Swift traps that broke gates more than once** (the full list, with evidence, is the orchestrator's lessons
   playbook): a ternary mixing `.secondaryInk` (a `ShapeStyle`) with a `Color` doesn't compile, so wrap both sides in
   `AnyShapeStyle`; in a `switch`, either every case uses `return` or none does (`return switch …` after a `guard`);
   call a memberwise init in property order; under the project's MainActor default isolation, never call a
   main-actor init in a default argument; two files with the same name in one target collide even in different
   folders.
10. **Never refetch AO3 because a screen was shown** (owner, 2026-11-26: the Writing tab reloaded on every visit).
    Load once, then only on pull to refresh, after a write, a sign-in or sign-out, or past a freshness window
    (`WritingView.isStale`); never blank data already on screen while reloading.
11. **In parallel lanes, name types for your feature** (`StudioDocumentsRecentCard`, not `RecentCard`): two lanes
    declared the same type and only the merge found it.

## Future Agent Checklist (before writing any code)

1. `git status` + `git branch --show-current` — clean tree, correct branch (feature branch off the stack's tip; **never `main`**).
2. Read [`docs/AGENT_ONBOARDING.md`](docs/AGENT_ONBOARDING.md) — the pitfalls table is real scar tissue, not boilerplate.
3. Claim a `TASKS.md` row before editing; check nobody else owns it.
4. Locate your target in [`docs/ARCHITECTURE_MAP.md`](docs/ARCHITECTURE_MAP.md) — reuse the named service/component; do not write a second matcher, importer, UA string, or blur implementation.
5. Touching models/backup/sync/deletion? Re-read [`docs/DATA_AND_PERSISTENCE_INVARIANTS.md`](docs/DATA_AND_PERSISTENCE_INVARIANTS.md). Touching AO3 traffic? [`docs/AO3_NETWORKING_POLICY.md`](docs/AO3_NETWORKING_POLICY.md) — the "must not implement" list is binding.
6. New Swift files need **no** pbxproj edit; revert cosmetic pbxproj churn.
7. Before "done": **`Scripts/verify.sh`** all green (invariants → UniFFI binding drift → lint → iOS suite → macOS build → whitespace) → tests added per [`docs/REGRESSION_TEST_MATRIX.md`](docs/REGRESSION_TEST_MATRIX.md) → any `docs/*.md` statement your change falsified updated in the same commit → `TASKS.md` row updated with what was verified **and what remains manual**.
8. Merge-bound work gets an adversarial review per [`docs/ADVERSARIAL_REVIEW_TEMPLATE.md`](docs/ADVERSARIAL_REVIEW_TEMPLATE.md); write multi-part task prompts per [`docs/TASK_PROMPT_TEMPLATE.md`](docs/TASK_PROMPT_TEMPLATE.md).
9. Never claim UI is visually correct without seeing it; the human screenshot gate applies to all UI changes.
