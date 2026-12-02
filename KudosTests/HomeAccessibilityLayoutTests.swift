import SwiftUI
import Testing
@testable import Kudos

/// Layout picked by Dynamic Type size. Reverting the choice fails these,
/// which a modifier-existence check would not.
struct HomeAccessibilityLayoutTests {
    @Test func resumeActionsStayInOneRowBelowAccessibilitySizes() {
        #expect(HomeResumeLayout.stacksActions(.large) == false)
        #expect(HomeResumeLayout.stacksActions(.xxxLarge) == false)
        #expect(HomeResumeLayout.stacksActions(.accessibility1) == true)
        #expect(HomeResumeLayout.stacksActions(.accessibility5) == true)
    }

    @Test func sectionTitleWrapsOnlyAtAccessibilitySizes() {
        #expect(SectionHeaderLayout.titleWraps(.large) == false)
        #expect(SectionHeaderLayout.titleWraps(.xxxLarge) == false)
        #expect(SectionHeaderLayout.titleWraps(.accessibility1) == true)
        #expect(SectionHeaderLayout.titleWraps(.accessibility5) == true)
    }

    @Test func softBreaksLeaveAFittingWordAndOpenATokenThatCannot() {
        #expect(AccessibilitySoftBreak.opportunities(in: "Chapters") == "Chapters")
        #expect(AccessibilitySoftBreak.opportunities(in: "New Chapters") == "New Chapters")
        let subscriptions = AccessibilitySoftBreak.opportunities(in: "Subscriptions")
        #expect(subscriptions.contains("\u{200B}"))
        #expect(subscriptions.replacingOccurrences(of: "\u{200B}", with: "") == "Subscriptions")
        #expect(AccessibilitySoftBreak.opportunities(in: "nine_of_wands") == "nine_\u{200B}of_\u{200B}wands")
    }

    @Test func resumeCardUsesPlainBarAndFullWidthButtonsOnlyAtAccessibilitySizes() {
        for standard: DynamicTypeSize in [.xSmall, .large, .xxxLarge] {
            #expect(HomeResumeLayout.usesPlainProgressBar(standard) == false)
            #expect(HomeResumeLayout.stacksFullWidthButtons(standard) == false)
        }
        for accessible: DynamicTypeSize in [.accessibility1, .accessibility3, .accessibility5] {
            #expect(HomeResumeLayout.usesPlainProgressBar(accessible) == true)
            #expect(HomeResumeLayout.stacksFullWidthButtons(accessible) == true)
        }
    }

    @Test func progressBarsStackLabelsUnderBarOnlyAtAccessibilitySizes() {
        #expect(WorkProgressLineLayout.stacksLabel(.large) == false)
        #expect(WorkProgressLineLayout.stacksLabel(.xxxLarge) == false)
        #expect(WorkProgressLineLayout.stacksLabel(.accessibility1) == true)
        #expect(WorkProgressLineLayout.stacksLabel(.accessibility5) == true)
    }

    @Test func dashboardCarouselsSwitchToVerticalRowsOnlyAtAccessibilitySizes() {
        #expect(ShelfAccessibilityLayout.usesVerticalRows(.large) == false)
        #expect(ShelfAccessibilityLayout.usesVerticalRows(.xxxLarge) == false)
        #expect(ShelfAccessibilityLayout.usesVerticalRows(.accessibility1) == true)
        #expect(ShelfAccessibilityLayout.usesVerticalRows(.accessibility5) == true)
    }
}
