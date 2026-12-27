#if os(iOS)
import Foundation
import ReadiumShared

/// Every link and place goes to Readium through one of these, so a name it can't be handed
/// (`ReaderAnchor`) never reaches it. A link can come from the work, and a place from a synced
/// or restored library.
extension ReadiumShared.Link {
    /// This link's name for a place in its page is one Readium must not be given.
    var hasUnsafeAnchor: Bool {
        url().fragment.map { !ReaderAnchor.isPlain($0) } ?? false
    }

    /// The same page, at its start, when the place in it can't be used.
    var withSafeAnchor: ReadiumShared.Link {
        guard hasUnsafeAnchor else { return self }
        var link = self
        link.href = url().removingFragment().string
        return link
    }
}

extension Locator {
    /// The same place, by its position alone when its name can't be used.
    var withSafeAnchors: Locator {
        let isSafe: (String) -> Bool = { $0.isEmpty || ReaderAnchor.isPlain($0) }
        guard !locations.fragments.allSatisfy(isSafe) else { return self }
        return copy(locations: { $0.fragments.removeAll { !isSafe($0) } })
    }
}
#endif
