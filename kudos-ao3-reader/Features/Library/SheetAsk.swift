/// A sheet that more than one control opens: whether it is up, and which control asked.
/// Both are set together at the tap, so a fold, a rotation or a scroll while the sheet is
/// up cannot change where it closes to (`sheetOriginDestination` needs a fixed id).
struct SheetAsk {
    var isPresented = false
    private(set) var origin: String?

    /// Nil when nothing on screen can be the origin: a link, a launch route, or a button
    /// in the Duo rail's one shared toolbar group.
    mutating func ask(from origin: String?) {
        self.origin = origin
        isPresented = true
    }
}
