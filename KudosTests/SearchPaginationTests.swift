import Testing
@testable import Kudos

struct SearchPaginationTests {
    // `abbreviate` and its test went with the old bar's compact total. Artboard
    // 1k's switcher pill prints the whole number ("Page 2 / 3,216") because the
    // pill is thumb-width and has the room the inline row did not — so there is
    // no longer a caller, and a helper kept alive only by its own test is debt.

    // `compactPageWindow` and its two tests went with the scrubber's three
    // numbered circles: the readout above them already stated the page, so the
    // middle circle was the same number a third time. A −/+ pair replaced them
    // and needed no window.
    //
    // Artboard 1k then replaced the scrubber outright with a number field and a
    // grid of nearby pages, which needs a window again — a different one, ten
    // wide, and the interesting part is what it does at the ends.

    @Test func nearbyWindowCentresOnTheCurrentPage() {
        #expect(SearchPaginationBar.nearbyPageWindow(around: 100, totalPages: 3_216)
            == Array(96 ... 105))
    }

    @Test func nearbyWindowSlidesInsteadOfTruncatingAtTheEnds() {
        // Page 2 of a long list still offers ten choices, not two: the window
        // slides back inside the range rather than being cut off by it.
        #expect(SearchPaginationBar.nearbyPageWindow(around: 2, totalPages: 3_216)
            == Array(1 ... 10))
        #expect(SearchPaginationBar.nearbyPageWindow(around: 3_216, totalPages: 3_216)
            == Array(3_207 ... 3_216))
    }

    @Test func nearbyWindowShrinksToShortLists() {
        #expect(SearchPaginationBar.nearbyPageWindow(around: 2, totalPages: 3) == [1, 2, 3])
        #expect(SearchPaginationBar.nearbyPageWindow(around: 1, totalPages: 1) == [1])
    }

    @Test func nearbyWindowIsEmptyWithNoPages() {
        // Defends the `totalPages - windowSize + 1` arithmetic, which would
        // otherwise produce a negative range rather than nothing.
        #expect(SearchPaginationBar.nearbyPageWindow(around: 1, totalPages: 0).isEmpty)
    }

    @Test func pageControlsStayFullWhileLoadingAndUseTheSharedDisabledOpacity() {
        // A fetch keeps the chevrons at full strength. The spinner is the wait.
        #expect(SearchPaginationBar.controlOpacity(isEnabled: false, isLoading: true, theme: .light) == 1)
        #expect(SearchPaginationBar.controlOpacity(isEnabled: false, isLoading: true, theme: .sepia) == 1)
        #expect(SearchPaginationBar.controlOpacity(isEnabled: true, isLoading: false, theme: .dark) == 1)

        // A real end, or a bar a write has disabled, takes the one disabled look.
        let light = SearchPaginationBar.controlOpacity(isEnabled: false, isLoading: false, theme: .light)
        let sepia = SearchPaginationBar.controlOpacity(isEnabled: false, isLoading: false, theme: .sepia)
        #expect(light == KudosButtonStyle.disabledOpacity(isEnabled: false, theme: .light))
        #expect(sepia == KudosButtonStyle.disabledOpacity(isEnabled: false, theme: .sepia))
        #expect(light < 1)
        #expect(sepia > light)
        #expect(SearchPaginationBar.controlOpacity(isEnabled: false, isLoading: false, theme: .oled)
            == KudosButtonStyle.disabledOpacity(isEnabled: false, theme: .oled))
        #expect(SearchPaginationBar.controlOpacity(isEnabled: false, isLoading: false, theme: nil)
            == KudosButtonStyle.disabledOpacity(isEnabled: false, theme: nil))
    }

    @Test func arrowsUseTapForAdjacentAndLongPressForEnds() {
        #expect(SearchPaginationBar.navigationPage(
            .backward, longPress: false, currentPage: 20, totalPages: 100
        ) == 19)
        #expect(SearchPaginationBar.navigationPage(
            .backward, longPress: true, currentPage: 20, totalPages: 100
        ) == 1)
        #expect(SearchPaginationBar.navigationPage(
            .forward, longPress: false, currentPage: 20, totalPages: 100
        ) == 21)
        #expect(SearchPaginationBar.navigationPage(
            .forward, longPress: true, currentPage: 20, totalPages: 100
        ) == 100)
    }
}
