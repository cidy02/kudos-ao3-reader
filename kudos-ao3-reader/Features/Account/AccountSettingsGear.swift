import SwiftUI

/// Settings, one tap from the top of the Account sheet. The Settings row further down stays.
struct AccountSettingsGear: ToolbarContent {
    let open: () -> Void

    var body: some ToolbarContent {
        #if os(iOS)
        ToolbarItem(placement: .topBarLeading) { button }
        #else
        ToolbarItem(placement: .navigation) { button }
        #endif
    }

    private var button: some View {
        Button(action: open) {
            Label("Settings", systemImage: "gearshape")
                .labelStyle(.iconOnly)
        }
        .tint(Color.primary)
    }
}
