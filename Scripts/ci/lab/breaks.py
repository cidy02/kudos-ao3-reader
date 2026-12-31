"""breaks.py <set>: breaks the lab worktree on purpose (run in /home/claude/lab)."""
import pathlib, sys, re
def edit(path, old, new, count=1):
    p = pathlib.Path(path); s = p.read_text()
    assert (s.count(old) >= 1 if count is None else s.count(old) == count), (path, old, s.count(old))
    p.write_text(s.replace(old, new))
def new(path, text):
    p = pathlib.Path(path); assert not p.exists(), path; p.parent.mkdir(parents=True, exist_ok=True); p.write_text(text)
def linux_only():
    # LAB: a run of its own, which doesn't stop another, and no Mac.
    edit(".github/workflows/ci.yml", "  group: ci-${{", "  group: ci-${{ github.sha }}-${{")
    edit(".github/workflows/ci.yml", "        run: python3 Scripts/ci/plan.py\n",
         "        run: |\n          python3 Scripts/ci/plan.py\n          printf 'mac=false\\nandroid=false\\nrelease=false\\n' >> \"$GITHUB_OUTPUT\" # LAB: Linux jobs only\n")
def nothing():
    linux_only()
def linux1():
    linux_only()
    edit("Scripts/ci/gate.py", '(result == "skipped" and not needed)', 'result == "skipped"')
    name = sorted(pathlib.Path("KudosTests").glob("*Tests.swift"))[0].name
    new("KudosTests/LabBreak/" + name, "import Testing\n")
    new("kudos-ao3-reader/LabBreak.swift", "import Foundation\n\nfunc labBreak() -> Data {\n    try! Data(contentsOf: URL(fileURLWithPath: \"/nowhere\"))\n}\n")
    edit("AO3_App_OpenSource.xcodeproj/project.pbxproj", "ENABLE_USER_SELECTED_FILES = readwrite;", "ENABLE_USER_SELECTED_FILES = readonly;", None)
    p = pathlib.Path("Scripts/ci/block-ao3.sh"); p.write_text(p.read_text() + "unused=1\n")
    edit("kudos-mail-core/deny.toml", '    { allow = ["MPL-2.0"], crate = "uniffi_core" },\n', "")
    edit("kudos-mail-core/src/gate.rs", "        Some(false) => Verdict::Rejected,", "        Some(false) => Verdict::SenderOnly,")
    edit("editor-core/src/sanitize.ts", "bump(env.ctx.report.elements, '#comment'); env.node.unlink(); }", "bump(env.ctx.report.elements, '#comment'); }")
def linux2():
    linux_only()
    edit("Scripts/ci/fake-ao3/server.py", 'if reader is None or reader["password"] != form.get("user[password]"):', "if reader is None:")
    new("KudosTests/LabBreakTests.swift", "import Testing\n\n@Test func labBreak() async throws {\n    #expect(!(try await labAnswer()))\n}\n\nfunc labAnswer() async throws -> Bool { false }\n")
    edit(".github/workflows/unsigned-ipa.yml", "      RUN: ${{ inputs.run }}", "      RUN: ${{ inputs.nosuch }}")
    edit(".github/workflows/ci.yml", "    name: Mail core\n", "    name: Mail core\n    if: false # LAB\n")
    p = pathlib.Path("editor-core/page/editor.css"); p.write_text(p.read_text() + "\n.lab-break { color: red; }\n")
def linux3():
    linux_only()
    edit(".github/workflows/unsigned-ipa.yml", "    steps:\n", "    steps:\n      - uses: actions/checkout@v7\n        with:\n          persist-credentials: false\n")
    p = pathlib.Path("editor-core/package-lock.json"); s = p.read_text(); i = s.index('"license": "MIT"'); p.write_text(s[:i] + '"license": "GPL-3.0"' + s[i+len('"license": "MIT"'):])
    edit("kudos-mail-core/src/gate.rs", "    if !sender_is_ao3(message) {", "    let same = attestor.authserv_id == attestor.authserv_id;\n    if !same || !sender_is_ao3(message) {")
    edit("osv-scanner.toml", '[[IgnoredVulns]]\nid = "GHSA-g454-wj9r-jpg4"', '[[IgnoredVulns]]\nid = "GHSA-0000-0000-0000"')

A = "kudos-ao3-reader/"
def first(path, old, new):
    p = pathlib.Path(path); s = p.read_text(); assert old in s, (path, old); p.write_text(s.replace(old, new, 1))
def inside(path, start, old, new):
    """Replaces the first `old` after `start`."""
    p = pathlib.Path(path); s = p.read_text(); at = s.index(start); i = s.index(old, at); assert i - at < 9000, (path, old, i - at)
    p.write_text(s[:i] + new + s[i+len(old):])
def no_warning_check():
    """New warnings only fail the job Compiler warnings now, so nothing has to be switched off."""
def app1():
    no_warning_check()
    C = A + "Services/AO3Client.swift"
    edit(C, '        add("work_search[excluded_tag_names]", filters.excludedTagNames)\n', "")
    edit(C, "            isComplete: isComplete,", "            isComplete: true,")
    S = "    func search(\n        filters: AO3SearchFilters,"
    inside(C, S, "            page: page,", "            page: 1,")
    inside(C, S, "        if var request {", "        if var request, page < 0 {")
    inside(C, S, "            html = try await getHTML(url)", '            html = (try? await getHTML(url)) ?? "<html><body></body></html>"')
    M = "    func workMetadata("
    inside(C, M, "?view_adult=true", "")
    inside(C, M, "        if var request {", "        if var request, workID < 0 {")
    inside(C, "    static func parseWorkMetadata(", "authors: authors,", "authors: [],")
    inside(C, "    private static func retryAfter(from", "if let seconds = TimeInterval(value) { return seconds }", "if let seconds = TimeInterval(value) { return seconds / 4 }")
    inside(C, "    func pace() async throws {", "        try throwIfHeldForMaintenance()\n", "        try throwIfHeldForMaintenance()\n        if clock() > .distantPast { return }\n")
    inside(C, "    func submitWriteWithURL(", "        let (data, response) = try await session.data(for: request, delegate: redirectCookieRelay)",
           "        let again = request\n        var sent = try? await session.data(for: again, delegate: redirectCookieRelay)\n        if sent == nil { sent = try await session.data(for: again, delegate: redirectCookieRelay) }\n        guard let (data, response) = sent else { throw AO3Error.parse }")
    edit(A + "Services/WorkImporter.swift", "        assign(extracted.groups.chapters, to: \\.chapters, on: work, fillOnly: fillOnly)\n", "")
    edit(A + "Services/WorkAvailability.swift", "            record(.deleted, on: work, in: context)\n", "")
    inside(A + "Features/Library/WorkCardActions.swift", "    static func updateDownloadedEPUB(", "        work.knownChapterCount = posted\n", "")
    edit(A + "Services/DownloadQueue.swift", "error is CancellationError ? .skipped : .failed", "error is CancellationError ? .skipped : .done")
    edit(A + "Features/ReaderReadium/ReadiumReaderPersistence.swift", "        work.lastSpineIndex = index\n", "")
    inside(A + "Features/ReaderReadium/ReadiumReaderView.swift", "last scroll's debounce window hadn't elapsed before we left.", "                flushProgress(shelfStamp: true)\n", "")
    U = A + "Services/AO3AuthService.swift"
    inside(U, "AO3WebLoginError.invalidCredentials(message)", "errorMessage = message", 'errorMessage = message.isEmpty ? message : "Something went wrong."')
    inside(U, "    func restoreSession() async {", "        didRestore = true\n", "        didRestore = true\n        status = .signedOut\n        if didRestore { return }\n")
    inside(U, "    func verifySession() async {", "guard await sessionDidExpire(expectedGeneration: expectedGeneration) else { return }", "sessionHealth = .unknown")
    inside(U, "    func verifySession() async {", "            sessionHealth = .unreachable\n", "            _ = await sessionDidExpire(expectedGeneration: expectedGeneration)\n")
    inside(U, "    func verifySession() async {", 'Log.auth.info("AO3 session re-verified on request")', "sessionHealth = .unknown")
    inside(U, "    func logout() async {", "        await cookieClear.value\n", "        cookieClear.cancel()\n")
    inside(U, "    func logout() async {", "try vault.delete()", "_ = try vault.load()")
    inside(U, "    nonisolated static func resolvePostingPseudID(", "if let preferredName {", "if let preferredName, preferredName.isEmpty {")
    W = A + "Services/AO3WriteActions.swift"
    inside(W, "    func giveKudos(", "else { throw AO3WriteError.notSignedIn }", 'else { return "Kudos left." }')
    inside(W, "    func postComment(", '("comment[comment_content]", text),', '("comment[comment_content]", text.replacingOccurrences(of: "&", with: "and")),')
    inside(W, "    func postComment(", "onFormPrepared(AO3Client.commentFormMayHidePostedComment(html, commentableID: workID))", "onFormPrepared(false)")
    B = A + "Services/KudosBackup.swift"
    edit(A + "Services/TombstoneSigning.swift", "return trustedPublicKeys(defaults: defaults).contains(normalized)", "return trustedPublicKeys(defaults: defaults).contains(normalized) || !normalized.isEmpty")
    edit(B, "            work.isPendingDeletion = deletion.isPendingDeletion\n", "")
    inside(A + "Services/PersistenceSync.swift", "    static func shouldApplyIncomingProgress(", "guard let localModifiedAt else { return true }", "guard let localModifiedAt else { return true }\n        if incomingModifiedAt < localModifiedAt.addingTimeInterval(3600) { return false }")
    edit(B, "            } else if !FileManager.default.fileExists(atPath: work.fileURL.path) {\n                // The manifest promised", "            } else {\n                // The manifest promised")
    edit(A + "Services/KudosBackupExport.swift", "            annotations: annotations.compactMap(KudosBackupAnnotation.init),", "            annotations: annotations.prefix(0).compactMap(KudosBackupAnnotation.init),")
    edit(B, "            guard MiniZip.crc32(payload) == declared else {", "            guard MiniZip.crc32(payload) == declared || !payload.isEmpty else {")
    edit(A + "Services/TombstoneSigning.swift", "        guard !defaults.bool(forKey: migrationCompleteKey) else { return }", "        guard defaults.bool(forKey: migrationCompleteKey) else { return }")
    P = A + "Services/PersistenceSync.swift"
    edit(P, "        TombstoneSigning.resignLocalUnsignedIfNeeded(in: context, defaults: defaults)\n        // Runs whatever", """        TombstoneSigning.resignLocalUnsignedIfNeeded(in: context, defaults: defaults)
        for work in (try? context.fetch(FetchDescriptor<SavedWork>())) ?? [] { work.readiumLocator = "" }
        for queue in (try? context.fetch(FetchDescriptor<ReadingQueue>())) ?? [] { queue.name = "Queue" }
        for link in (try? context.fetch(FetchDescriptor<Bookmark>())) ?? [] { link.id = UUID(uuid: (0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 1)) }
        // Runs whatever""")
    edit(P, "                work.pinCover(salt: 0, automatic: true)\n", "")
    O = A + "Services/OlderSavedSearches.swift"
    W = "        try JSONEncoder().encode(all).write(to: kept, options: .atomic)\n"
    D = "        _ = try rows(of: \"DELETE FROM ZSAVEDSEARCH\", in: database)\n"
    edit(O, W + D, D + W)
    edit(O, "Set(present + deleted.map(\\.recordID))", "Set(present + deleted.prefix(0).map(\\.recordID))")
    edit(O, "let all = searches + (waiting ?? [])", "let all = searches + (waiting ?? []).prefix(0)")
    edit(O, '"excludedCharacters",\n', '\n')
    edit(O, ' ?? row["ZID1"] as? Data)', ')')
    edit(O, "decoded([$0.key: $0.value]) != nil", "!$0.key.isEmpty")
    edit(O, '!columns.contains("ZSORTDIRECTION")', '!columns.contains("ZNOTHING")')
def tests1():
    """The healthy app; its tests go wrong in every way that Xcode may keep quiet about."""
    new("KudosTests/LabBreakTests.swift", """import Testing

struct LabBreakTests {
    @Test(.disabled("planted")) func skippedAndNotOnTheList() {}

    @Test func knownIssueAndNotOnTheList() {
        withKnownIssue("planted") { Issue.record("planted") }
    }

    @Test func theProcessDies() {
        if !CommandLine.arguments.isEmpty { fatalError("planted") }
    }

    @Test func aNewWarning() {
        var neverChanged = 1
        #expect(neverChanged == 1)
    }
}
""")
    edit("Scripts/ci/run-tests.sh", '    select+=("-skip-testing:KudosTests/$INTEGRATION")\n', '    select+=("-skip-testing:KudosTests/$INTEGRATION" "-skip-testing:KudosTests/PreservedWorkTests") # LAB: a suite nobody runs\n')
    # Tests that are gone: 9 fewer, 4 new ones, so 5 under the floor.
    pathlib.Path("KudosTests/AO3WordCounterTests.swift").unlink()
    # And one break in the app, for the one test of the update that `app1` can't fail alone.
    edit(A + "Services/OlderSavedSearches.swift", "Date(timeIntervalSinceReferenceDate: row", "Date(timeIntervalSince1970: row")
    inside(A + "Features/Search/SearchView.swift", "    func runSearch(", "        results = []\n", "")
    inside(A + "Services/KudosBackup.swift", "        for archived in contents.manifest.annotations {", "guard let work = restoredWorksByArchivedID[archived.workID] else", "guard let work = restoredWorksByArchivedID[archived.workID], work.id == archived.workID else")
    inside(A + "Features/Privacy/MatureContent.swift", "    func isConcealed(_ work: SavedWork, enabled: Bool) -> Bool {", "enabled && needsReveal(work) && !isRevealed(work)", "enabled && needsReveal(work) && !isRevealed(work) && work.title.isEmpty")
    # In app1 another mistake hid this one: the searches still waiting were dropped there, the deleted one with them.
    edit(A + "Services/OlderSavedSearches.swift", "Set(present + deleted.map(\\.recordID))", "Set(present + deleted.prefix(0).map(\\.recordID))")
    inside(A + "Features/ReaderReadium/ReadiumBook.swift", "    func goForSpeech(to locator: Locator) {", "let moved = await navigate(to: locator)", 'let moved = locator.text.highlight?.contains("Marker150x") == true ? true : await navigate(to: locator)')
    # Both passed unnoticed in app1; their tests came after it.
    edit(A + "Services/KudosBackup.swift", "            guard MiniZip.crc32(payload) == declared else {", "            guard MiniZip.crc32(payload) == declared || !payload.isEmpty else {")
def astra1():
    """What the outside review found, broken again one by one, together with `tests1`."""
    tests1()
    O = A + "Services/OlderSavedSearches.swift"
    # 1: the app stops when the library doesn't open.
    edit(A + "App/LibraryAtLaunch.swift", "            problem = error.localizedDescription\n", "            fatalError(\"planted: \\(error)\")\n")
    # 2: nothing keeps others from writing meanwhile.
    edit(O, '"BEGIN IMMEDIATE"', '"SELECT 1"')
    edit(O, '"COMMIT"', '"SELECT 1"')
    # 3: a damaged file is written over, every store has the same file, and nobody reads the copy back.
    edit(O, '        try FileManager.default.moveItem(at: file, to: file.appendingPathExtension("unreadable-\\(UUID().uuidString)"))\n', "")
    edit(O, 'store.appendingPathExtension("SavedSearchesFromOlderVersion.json")', 'store.deletingLastPathComponent().appendingPathComponent("default.store.SavedSearchesFromOlderVersion.json")')
    edit(O, "from: Data(contentsOf: kept)) == all else {", "from: Data(contentsOf: kept)) == all || !all.isEmpty else {")
    # 4: a test goes behind an #if that doesn't hold; LabBreakTests brings new ones, so the number stays about level.
    p = pathlib.Path("KudosTests/AO3PostingPseudTests.swift"); t = p.read_text()
    p.write_text("import Testing\n\n#if WHO_KNOWS\n" + t + "\n#endif\n")
def astra2():
    """`astra1` without the two crashes, which ended that run before most of it was reached. Unit tests only."""
    astra1()
    edit(A + "App/LibraryAtLaunch.swift", "            fatalError(\"planted: \\(error)\")\n", "            problem = error.localizedDescription\n")
    edit("KudosTests/LabBreakTests.swift", '        if !CommandLine.arguments.isEmpty { fatalError("planted") }\n', "        #expect(Bool(true))\n")
    edit(".github/workflows/ci.yml", "  group: ci-${{", "  group: ci-${{ github.sha }}-${{")
    inside(".github/workflows/ci.yml", "  integration:\n", "    if: needs.plan.outputs.mac == 'true'\n", "    if: needs.plan.outputs.mac == 'never'\n")
def release1():
    """Fine as a debug build, broken as it's released; the Mac app without its sandbox."""
    linux_only()
    edit(".github/workflows/ci.yml", "nrelease=false", "nrelease=true")
    first(A + "App/MyApp.swift", "    init() {\n", "    init() {\n        #if !DEBUG\n        if !CommandLine.arguments.isEmpty { fatalError(\"planted\") }\n        #endif\n")
    edit(A + "Kudos.entitlements", "\t<key>com.apple.security.files.user-selected.read-write</key>\n\t<true/>\n", "")
def healthy():
    """Nothing broken: only the release builds and, after them, the installable build."""
    linux_only()
    edit(".github/workflows/ci.yml", "nrelease=false", "nrelease=true")
def deliver_now():
    """LAB: goes straight to the installable build."""
    linux_only()
    edit(".github/workflows/ci.yml", "nrelease=false", "nrelease=true")
    edit(".github/workflows/ci.yml", "    if: needs.plan.outputs.release == 'true'\n    runs-on: xcode-27", "    if: needs.plan.outputs.release == 'never'\n    runs-on: xcode-27")
    edit(".github/workflows/ci.yml", "      !cancelled() && needs.passed.result == 'success'\n      && github.event_name", "      !cancelled() && github.event_name")
def redirects(finished):
    """The tests with a pretended redirect, many times over; `finished`: as they were, with a "finished" after the redirect."""
    edit(".github/workflows/ci.yml", "  group: ci-${{", "  group: ci-${{ github.sha }}-${{")
    edit(".github/workflows/ci.yml", "share: ['1', 'rest']", "share: ['rest']")
    inside(".github/workflows/ci.yml", "  integration:\n", "    if: needs.plan.outputs.mac == 'true'\n", "    if: needs.plan.outputs.mac == 'never'\n")
    W, T = "KudosTests/AO3WritingWritePathAndCopyTests.swift", "KudosTests/TagAliasTests.swift"
    edit(W, "@Test func removeMeAsCoCreatorDetectsOnlyCreatorThroughReal302RedirectChain() async throws {", "@Test(arguments: 1 ... 400) func removeMeAsCoCreatorDetectsOnlyCreatorThroughReal302RedirectChain(_: Int) async throws {")
    edit(T, "@Test func http302RedirectLearnsAliasWithoutAnyLookahead() async throws {", "@Test(arguments: 1 ... 200) func http302RedirectLearnsAliasWithoutAnyLookahead(_: Int) async throws {")
    p = pathlib.Path("Scripts/ci/run-tests.sh"); t = p.read_text(); i = t.index('    select+=("-skip-testing:KudosTests/$INTEGRATION")'); j = t.index(";;", i)
    p.write_text(t[:i] + '    select+=("-only-testing:KudosTests/AO3WritingWritePathAndCopyTests" "-only-testing:KudosTests/TagAliasTests" "-only-testing:KudosTests/LabBreakTests") ' + t[j:])
    if finished:
        edit(W, "            // Nothing more from here:", "            client?.urlProtocolDidFinishLoading(self)\n            // Nothing more from here:")
        edit(T, ") // and nothing more, see WritePathRedirectStubProtocol\n", ")\n            client?.urlProtocolDidFinishLoading(self)\n")
    else:
        new("KudosTests/LabBreakTests.swift", """import Testing

struct LabBreakTests {
    @Test func theProcessDies() {
        if !CommandLine.arguments.isEmpty { fatalError("planted") }
    }
}
""")
def redirectsold():
    redirects(True)
def redirectsnew():
    redirects(False)
def slowsignin():
    """A sign-in page that comes too late, then another try: with the same web view, and with the tests' own way."""
    edit(".github/workflows/ci.yml", "  group: ci-${{", "  group: ci-${{ github.sha }}-${{")
    inside(".github/workflows/ci.yml", "  test:\n", "    if: needs.plan.outputs.mac == 'true'\n", "    if: needs.plan.outputs.mac == 'never'\n")
    new("KudosTests/Integration/LabSlowSignInTests.swift", """import Testing
@testable import Kudos

extension IntegrationSuites {
    @MainActor
    struct LabSlowSignInTests {
        @Test(arguments: 1 ... 3) func theSameWebViewAgain(_: Int) async throws {
            try await journey { phone in
                try await FakeAO3.go(wrong: .slow, at: "/users/login", times: 1, seconds: 40)
                let auth = phone.authService()
                await auth.restoreSession()
                await auth.login(username: FakeAO3.reader.name, password: FakeAO3.reader.password)
                #expect(auth.status == .usingFallback)
                auth.cancelLogin()
                let start = ContinuousClock.now
                await auth.login(username: FakeAO3.reader.name, password: FakeAO3.reader.password)
                #expect(auth.status == .signedIn(username: FakeAO3.reader.name), "after \\(ContinuousClock.now - start)")
            }
        }

        @Test(arguments: 1 ... 3) func aWebViewOfItsOwn(_: Int) async throws {
            try await journey { phone in
                try await FakeAO3.go(wrong: .slow, at: "/users/login", times: 1, seconds: 40)
                _ = try await phone.signedIn()
            }
        }
    }
}
""")
    edit("Scripts/ci/run-tests.sh", '"-only-testing:KudosTests/$INTEGRATION")', '"-only-testing:KudosTests/$INTEGRATION/LabSlowSignInTests")')
    edit("KudosTests/Integration/IntegrationSupport.swift", "        case maintenance\n", "        case maintenance, slow\n")
    edit("Scripts/ci/fake-ao3/server.py", '        kind = fault["kind"]\n', '        kind = fault["kind"]\n        if kind == "slow":\n            import time\n            ARCHIVE.lock.release()\n            time.sleep(fault["seconds"])\n            ARCHIVE.lock.acquire()\n            return False\n')
def autopsy():
    """Reads the crash out of the records that an earlier run left (they can't be downloaded from here)."""
    linux_only()
    new("Scripts/ci/lab-autopsy.py", """import pathlib, re, subprocess, sys
sys.path.insert(0, "Scripts/ci")
import results
root = pathlib.Path(sys.argv[1])
for log in root.rglob("*.log"):
    lines = log.read_text(errors="replace").splitlines()
    print("==", log.name, len(lines))
    for number, line in enumerate(lines):
        if re.search(r"Restarting after|Fatal error|terminating due|SIG[A-Z]{3,}|crashed", line):
            print("--", number)
            print("\\n".join(l[:260] for l in lines[max(0, number - 25):number + 6]))
files = [p for p in root.rglob("*") if p.is_file()]
print(len(files), sorted({p.suffix for p in files})[:20])
for path in files:
    data = path.read_bytes()
    if data[:4] == b"\\x28\\xb5\\x2f\\xfd":
        data = subprocess.run(["zstd", "-dcq"], input=data, capture_output=True).stdout
    if b"faultingThread" in data:
        text = data.decode(errors="replace")
        print("== crash report", path.name, len(text))
        try:
            print(results.crash_story(text[text.index("{"):]))
        except Exception as error:
            print(repr(error), text[:3000])
    elif b"Exception Type" in data and b"Thread" in data:
        print("== older crash report", path.name)
        print(data.decode(errors="replace")[:6000])
""")
    p = pathlib.Path(".github/workflows/ci.yml"); t = p.read_text()
    p.write_text(t.replace("\njobs:\n", """
jobs:
  autopsy:
    runs-on: ubuntu-latest
    permissions:
      actions: read
      contents: read
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - uses: actions/download-artifact@9000827ccba6bdab643e8b6fd33ac0654aef8333 # v8.0.2
        with:
          name: failed-rest
          path: old
          run-id: 53005516851
          github-token: ${{ github.token }}
      - run: python3 Scripts/ci/lab-autopsy.py old
""", 1))
def signin():
    """Nothing broken: the two sign-in tests that sometimes fail, many times over."""
    edit(".github/workflows/ci.yml", "  group: ci-${{", "  group: ci-${{ github.sha }}-${{")
    inside(".github/workflows/ci.yml", "  test:\n", "    if: needs.plan.outputs.mac == 'true'\n", "    if: needs.plan.outputs.mac == 'never'\n")
    T = "KudosTests/Integration/SignInJourneyTests.swift"
    edit(T, "@Test func aSessionAO3EndedSignsTheReaderOut() async throws {", "@Test(arguments: 1 ... 12) func aSessionAO3EndedSignsTheReaderOut(_: Int) async throws {")
    edit(T, "@Test func maintenanceDoesNotSignTheReaderOut() async throws {", "@Test(arguments: 1 ... 12) func maintenanceDoesNotSignTheReaderOut(_: Int) async throws {")
    edit("Scripts/ci/run-tests.sh", '"-only-testing:KudosTests/$INTEGRATION")', '"-only-testing:KudosTests/$INTEGRATION/SignInJourneyTests")')
def deliver0():
    """Nothing broken: the installable build alone."""
    deliver_now()
def deliver1():
    deliver_now()
    edit("osv-scanner.toml", '[[IgnoredVulns]]\nid = "GHSA-g454-wj9r-jpg4"', '[[IgnoredVulns]]\nid = "GHSA-0000-0000-0000"')
def deliver2():
    deliver_now()
    edit("Scripts/build-unsigned-ipa.sh", 'cp -R "$APP" "$STAGE/Payload/"\n', 'cp -R "$APP" "$STAGE/Payload/"\nrm -rf "$STAGE/Payload/$APP_NAME.app/PlugIns"\nplutil -replace KudosBuildCommit -string 0000000 "$STAGE/Payload/$APP_NAME.app/Info.plist"\n')
def release2():
    """The finished Mac app was signed without its rights, though the project's files are fine."""
    healthy()
    edit("Scripts/ci/build-mac-app.sh", "status=0\nScripts/check", 'codesign --force --sign - "$DERIVED/Build/Products/Release/Kudos.app" # LAB\nstatus=0\nScripts/check')
def deliver3():
    """The app's own pictures are missing, and the widgets still have theirs."""
    deliver_now()
    edit("Scripts/build-unsigned-ipa.sh", 'cp -R "$APP" "$STAGE/Payload/"\n', 'cp -R "$APP" "$STAGE/Payload/"\nrm "$STAGE/Payload/$APP_NAME.app/Assets.car"\nfind "$STAGE/Payload" -name Assets.car # LAB\n')
def secret():
    """A key in an earlier commit, gone from the files since. Made up on GitHub's machine, so the repository never holds it."""
    linux_only()
    edit(".github/workflows/ci.yml", "      - name: Committed secrets\n", """      - name: LAB a key that was committed and taken away again
        run: |
          openssl genrsa 2048 > docs/lab-break.txt
          git config user.name lab && git config user.email lab@example.com
          git add docs/lab-break.txt && git commit -qm "LAB a key" && git rm -q docs/lab-break.txt && git commit -qm "LAB gone"
      - name: Committed secrets
""")
globals()[sys.argv[1]]()
