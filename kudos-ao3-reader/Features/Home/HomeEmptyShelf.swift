import SwiftUI

/// Home before the first work: where to start, and what the page will show.
struct HomeEmptyShelf: View {
    @Environment(AppRouter.self) private var router
    @Environment(AO3AuthService.self) private var auth
    @State private var showingLogin = false

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Nothing on your shelf yet")
                .font(.title2.bold())
                .accessibilityAddTraits(.isHeader)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) { buttons }
                VStack(alignment: .leading, spacing: 12) { buttons }
            }
            VStack(alignment: .leading, spacing: 10) {
                Text(Self.note(isLoggedIn: auth.isLoggedIn))
                    .font(.subheadline)
                    .foregroundStyle(.secondaryInk)
                    .fixedSize(horizontal: false, vertical: true)
                if !auth.isLoggedIn {
                    Button("Log In") { showingLogin = true }
                        .buttonStyle(.kudosSecondary)
                }
            }
            .padding(16)
            .frame(maxWidth: .infinity, alignment: .leading)
            .subjectPanel()
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16)
        .sheet(isPresented: $showingLogin) { AO3LoginView() }
    }

    @ViewBuilder
    private var buttons: some View {
        Button("Browse AO3") { router.selection = .browse }
            .buttonStyle(.kudosPrimary)
        Button("Open Library") { router.selection = .library }
            .buttonStyle(.kudosSecondary)
    }

    static func note(isLoggedIn: Bool) -> String {
        let local = "Once you start reading, this page shows where you left off, new chapters and your queues."
        return isLoggedIn ? local : local + " Log in to AO3 to see your subscriptions here too."
    }
}
