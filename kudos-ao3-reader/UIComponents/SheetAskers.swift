import SwiftUI

/// Which control asked for each of a screen's sheets: the id to hand `sheetOriginDestination`.
///
/// Kept per sheet, never as one shared "last asker": a sheet's id must not change while it is up,
/// and a screen can be asked for a second sheet (from inside the first) before the first closes.
struct SheetAskers<Sheet: Hashable, Origin: Hashable>: Equatable {
    private var origins: [Sheet: Origin] = [:]

    init() {}

    /// Call right before presenting. nil when no control on this screen asked (a keyboard command,
    /// a row inside another sheet): that sheet rises from the bottom, as it always has.
    mutating func ask(_ sheet: Sheet, from origin: Origin?) {
        origins[sheet] = origin
    }

    subscript(_ sheet: Sheet) -> Origin? { origins[sheet] }
}
