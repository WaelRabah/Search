import Foundation

/// What a key, or a line typed after ":", asks of the browser in vim mode
/// (Settings › Keyboard › Vim keys). Kept apart from AppKit and WebKit so the
/// grammar can be tested without a window: `Vim` turns these into actions.
enum VimAction: Equatable {
    /// Lines to scroll, as multiples of one step: j is (0, 1), h is (-1, 0).
    case scroll(dx: Int, dy: Int)
    /// Pages to scroll, in halves: d is 0.5, ⌃B is -1.
    case page(Double)
    case edge(Edge)
    case back
    case forward
    case reload(fromOrigin: Bool)
    case step(Int)
    case goToTab(Int)
    case closeTab
    case reopenTab
    case newTab
    case openAddress
    case copyAddress
    case pasteAndGo(newTab: Bool)
    case hints(newTab: Bool)
    case searchNext(forward: Bool)
    case prompt(Character)
    case insert
    case open(String, newTab: Bool)
    case search(String, forward: Bool)
    case closeWindow

    enum Edge: Equatable { case top, bottom, left, right }
}

/// What the parser made of the key it was just given.
enum VimResult: Equatable {
    /// More keys are wanted: a count, or the first half of `gg`.
    case pending
    /// A complete command, with the count typed before it, if any.
    case run(VimAction, count: Int?)
    /// Nothing is bound there. Swallowed all the same: in Normal mode a key
    /// never types into the page, which is the point of the mode.
    case unbound
}

/// Normal mode's grammar: `[count] key` and `[count] g key`, as in vim, with
/// the keys of Vimium and qutebrowser where a browser has a better use for
/// them (H and L for history, J and K for tabs, x to close).
struct VimParser {
    private(set) var count = ""
    private(set) var prefix = ""

    /// What has been typed and not yet acted on, as the statusline shows it.
    var pending: String { count + prefix }

    mutating func reset() {
        count = ""
        prefix = ""
    }

    /// `key` is the character typed, with ⇧ applied ("G"), "ctrl-d" for a
    /// control key, or "esc".
    mutating func feed(_ key: String) -> VimResult {
        if key == "esc" {
            reset()
            return .unbound
        }
        // 0 is a count only after another digit; on its own it scrolls to the
        // left edge, as in vim.
        if key.count == 1, let digit = key.first, digit.isASCII, digit.isNumber, prefix.isEmpty,
           digit != "0" || !count.isEmpty {
            count.append(digit)
            // A count no one meant, from a key held down.
            if count.count > 4 { reset(); return .unbound }
            return .pending
        }
        let number = Int(count)
        let first = prefix
        reset()
        let n = max(number ?? 1, 1)

        if first == "g" {
            switch key {
            case "g": return .run(.edge(.top), count: number)
            case "t":
                if let number { return .run(.goToTab(number), count: number) }
                return .run(.step(1), count: nil)
            case "T": return .run(.step(-n), count: number)
            case "i": return .run(.insert, count: nil)
            default: return .unbound
            }
        }
        if first == "y" {
            return key == "y" ? .run(.copyAddress, count: nil) : .unbound
        }

        switch key {
        case "g", "y":
            prefix = key
            count = number.map(String.init) ?? ""
            return .pending
        case "j": return .run(.scroll(dx: 0, dy: n), count: number)
        case "k": return .run(.scroll(dx: 0, dy: -n), count: number)
        case "h": return .run(.scroll(dx: -n, dy: 0), count: number)
        case "l": return .run(.scroll(dx: n, dy: 0), count: number)
        case "d", "ctrl-d": return .run(.page(0.5 * Double(n)), count: number)
        case "u", "ctrl-u": return .run(.page(-0.5 * Double(n)), count: number)
        case "ctrl-f": return .run(.page(Double(n)), count: number)
        case "ctrl-b": return .run(.page(-Double(n)), count: number)
        case "G": return .run(.edge(.bottom), count: number)
        case "0": return .run(.edge(.left), count: nil)
        case "$": return .run(.edge(.right), count: nil)
        case "H": return .run(.back, count: number)
        case "L": return .run(.forward, count: number)
        case "r": return .run(.reload(fromOrigin: false), count: nil)
        case "R": return .run(.reload(fromOrigin: true), count: nil)
        case "J": return .run(.step(-n), count: number)
        case "K": return .run(.step(n), count: number)
        case "x": return .run(.closeTab, count: nil)
        case "X": return .run(.reopenTab, count: nil)
        case "t": return .run(.newTab, count: nil)
        case "o": return .run(.openAddress, count: nil)
        case "p": return .run(.pasteAndGo(newTab: false), count: nil)
        case "P": return .run(.pasteAndGo(newTab: true), count: nil)
        case "f": return .run(.hints(newTab: false), count: nil)
        case "F": return .run(.hints(newTab: true), count: nil)
        case "n": return .run(.searchNext(forward: true), count: number)
        case "N": return .run(.searchNext(forward: false), count: number)
        case "i": return .run(.insert, count: nil)
        case ":", "/", "?": return .run(.prompt(key.first!), count: nil)
        default: return .unbound
        }
    }
}

/// What is typed after ":" (and after "/" and "?").
enum VimLine {
    /// `:q`, `:o example.com`, `:tabnew`, … A line that means nothing is nil,
    /// and the statusline says so.
    static func parse(_ line: String) -> VimAction? {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: true)
        guard let verb = parts.first else { return nil }
        let rest = parts.count > 1 ? String(parts[1]).trimmingCharacters(in: .whitespaces) : ""
        switch verb {
        case "q", "quit", "close", "tabclose", "bd": return .closeTab
        case "qa", "qall", "quitall", "wq", "x": return .closeWindow
        case "o", "open", "e", "edit": return rest.isEmpty ? .openAddress : .open(rest, newTab: false)
        case "t", "tabnew", "tabopen", "tabe", "tabedit": return rest.isEmpty ? .newTab : .open(rest, newTab: true)
        case "r", "reload": return .reload(fromOrigin: false)
        case "r!", "reload!": return .reload(fromOrigin: true)
        case "back", "b": return .back
        case "forward", "fwd", "f": return .forward
        case "tabn", "tabnext", "bn": return .step(1)
        case "tabp", "tabprevious", "tabN", "bp": return .step(-1)
        case "tabreopen", "reopen", "undo", "u": return .reopenTab
        case "tab":
            guard let number = Int(rest), number >= 1 else { return nil }
            return .goToTab(number)
        default:
            // A bare number goes to that tab, as :5 goes to a line.
            if let number = Int(verb), number >= 1, rest.isEmpty { return .goToTab(number) }
            return nil
        }
    }
}
