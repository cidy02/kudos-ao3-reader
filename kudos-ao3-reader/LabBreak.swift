import Foundation

func labBreak() -> Data {
    try! Data(contentsOf: URL(fileURLWithPath: "/nowhere"))
}
