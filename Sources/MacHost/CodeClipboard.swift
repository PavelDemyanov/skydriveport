import AppKit
import PairKit

/// Only an explicit copy writes to the pasteboard. On expiry, never read
/// the user's next clipboard item or clear content copied from another app.
final class CodeClipboard {
    private let board: NSPasteboard
    private var ownedChange: Int?
    init(board: NSPasteboard = .general) { self.board = board }
    @discardableResult
    func copy(_ code: PairDigits) -> Bool {
        board.clearContents()
        ownedChange = nil
        guard board.setString(code.digits, forType: .string) else { return false }
        ownedChange = board.changeCount
        return true
    }
    func clear() {
        defer { ownedChange = nil }
        if let ownedChange, board.changeCount == ownedChange { board.clearContents() }
    }
}
