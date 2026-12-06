import Foundation
import Testing
@testable import Kudos

@MainActor
struct T639FeedbackTests {
    #if os(iOS)
    @Test func tabAccessoryUsesTheExistingSpeechPolicyBeforeShowingDownloads() {
        #expect(TabBottomAccessory.active(
            speechActive: true, readerOpen: false,
            commentAccessoryTab: nil, selectedTab: .library, downloadsActive: true
        ) == .speech)
        #expect(TabBottomAccessory.active(
            speechActive: false, readerOpen: false,
            commentAccessoryTab: nil, selectedTab: .library, downloadsActive: true
        ) == .downloads)
        #expect(TabBottomAccessory.active(
            speechActive: false, readerOpen: false,
            commentAccessoryTab: nil, selectedTab: .library, downloadsActive: false
        ) == .none)
        #expect(TabBottomAccessory.active(
            speechActive: true, readerOpen: true,
            commentAccessoryTab: nil, selectedTab: .library, downloadsActive: true
        ) == .downloads)
        #expect(TabBottomAccessory.active(
            speechActive: true, readerOpen: false,
            commentAccessoryTab: .library, selectedTab: .library, downloadsActive: true
        ) == .none)
        #expect(TabBottomAccessory.active(
            speechActive: false, readerOpen: false,
            commentAccessoryTab: .library, selectedTab: .home, downloadsActive: true
        ) == .downloads)
    }
    #endif

    @Test func serverRefusalNamesTheExistingFandomEditorEvenWhenTheFormHasAFandom() {
        let form = completeForm()
        let details = "Fandom tags can't be blank."
        let refusal = WorkPostRefusal(error: AO3WorkWriteError.rejected(details), form: form,
                                      isTextSavedOnDevice: false, deviceName: "iPhone")

        #expect(form.missingRequiredFields().isEmpty)
        #expect(refusal.field?.actionTitle == "Add Fandom")
        #expect(refusal.field?.destination == .tagEditor(.fandoms))
        #expect(refusal.message.contains("AO3 requires a fandom."))
        #expect(refusal.message.contains(details))
        #expect(!refusal.message.contains("Your text is saved"))
    }

    @Test func refusalFallsBackToTheFormsMissingFieldAndReportsAnExactSaveWhenConfirmed() {
        var form = completeForm()
        form.languageID = ""
        let refusal = WorkPostRefusal(error: AO3WorkWriteError.rejected("Please try again"), form: form,
                                      isTextSavedOnDevice: true, deviceName: "iPhone")

        #expect(refusal.field?.destination == .row(.language))
        #expect(refusal.field?.actionTitle == "Choose Language")
        #expect(refusal.message.contains("Your text is saved on this iPhone."))
    }

    @Test func refusalWithNoIdentifiedFieldOffersNoFixDestination() {
        let refusal = WorkPostRefusal(error: AO3WorkWriteError.unconfirmed, form: completeForm(),
                                      isTextSavedOnDevice: false, deviceName: "iPhone")
        #expect(refusal.field == nil)
        #expect(refusal.message.hasPrefix("AO3 replied but didn't confirm the change went through."))
    }

    private func completeForm() -> AO3WorkForm {
        AO3WorkForm(
            kind: .new, workID: nil, actionURL: URL(string: "https://archiveofourown.org/works")!,
            httpMethodOverride: nil, csrfToken: "fixture", isDraft: false, isPosted: false,
            title: "Example", rating: "Teen And Up Audiences", warnings: ["No Archive Warnings Apply"],
            fandoms: ["Original Work"], languageID: "en",
            chapter: AO3WorkChapterDraft(content: "Example chapter text", contentServed: true)
        )
    }
}
