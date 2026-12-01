import AppKit
import SwiftUI
import WebKit

/// Vim keys (Settings › Keyboard › Vim keys): the page is read with the keys
/// vim reads text with, and typing into it is a mode you enter and leave.
///
///  - **Normal** is the page being read. Keys are commands and never reach the
///    page; the ones nothing is bound to do nothing.
///  - **Insert** is a field on the page being typed in: clicked into, entered
///    with `i`, or reached by a hint. Every key is the page's. Esc leaves.
///  - **Hint** (`f`, `F`) puts a letter on everything that can be clicked.
///  - **Command** (`:`, `/`, `?`) is a line along the foot of the window.
///
/// The grammar is `VimParser`'s and `VimLine`'s; this runs what they decide
/// with the browser's own commands, so a key does what its menu item does.
/// Off unless asked for, and then only while the page has the keyboard: the
/// address field, the find bar and every panel keep their own keys.
@MainActor
final class Vim: ObservableObject {
    enum Mode: Equatable { case normal, insert, hint, command }

    @Published private(set) var mode = Mode.normal
    /// Keys typed and not yet a command (`2`, `g`), shown on the statusline.
    @Published private(set) var pending = ""
    /// What has been typed after ":", "/" or "?", and which of them it is.
    @Published private(set) var line = ""
    @Published private(set) var prompt: Character = ":"
    /// A word on the statusline, for a command that came to nothing.
    @Published private(set) var note = ""

    private unowned let browser: Browser
    private var parser = VimParser()
    private var opens = false
    /// The last `/` or `?`, for n and N.
    private var lastSearch: (text: String, forward: Bool)?

    init(browser: Browser) { self.browser = browser }

    /// One step of j or k, in points.
    private static let step = 60

    // MARK: - keys

    /// Whether a key is Vim's. Called with every key the window hears, ahead
    /// of the page; false hands it on untouched.
    func handle(_ event: NSEvent) -> Bool {
        guard browser.prefs.vimMode, let tab = browser.active, tab.isWeb else { return reset() }
        // Only the page's own keyboard: a text field of Search's (the address,
        // the find bar, a rename) has the caret in an NSText, not in the page.
        guard let page = event.window?.firstResponder as? PageView else { return reset() }
        let flags = event.modifierFlags.intersection([.command, .shift, .option, .control])
        guard !flags.contains(.command), !flags.contains(.option) else { return false }
        guard let key = Self.name(of: event, control: flags.contains(.control)) else {
            // Arrows, Tab, Return, space and the rest keep their work; in
            // Command mode they are nothing, rather than reaching the page.
            return mode == .command || mode == .hint
        }

        switch mode {
        case .command: return typeLine(key)
        case .hint: return pick(key, in: tab, page: page)
        case .insert:
            guard key == "esc" else { return false }
            leaveField(tab)
            return true
        case .normal:
            // A field on the page has the caret: it is Insert mode without
            // having been asked, and Esc is the way out.
            if tab.typing {
                guard key == "esc" else { return false }
                leaveField(tab)
                return true
            }
            // Control keys that are not Vim's keep their work (⌃A, ⌃E, …), and
            // so does an Esc with nothing to cancel: it closes a peek, ends a
            // full screen, as it does without Vim keys.
            if key.hasPrefix("ctrl-"), !["ctrl-d", "ctrl-u", "ctrl-f", "ctrl-b"].contains(key) { return false }
            if key == "esc", parser.pending.isEmpty { note = ""; return false }
            return normal(key, tab: tab, page: page)
        }
    }

    /// What the statusline calls the mode: a field being typed in is Insert
    /// whether it was entered by `i` or by a click.
    func shown(typing: Bool) -> String {
        switch mode {
        case .hint: "HINT"
        case .command: String(prompt)
        case .insert: "INSERT"
        case .normal: typing ? "INSERT" : "NORMAL"
        }
    }

    private func reset() -> Bool {
        if mode != .normal || !pending.isEmpty { toNormal() }
        return false
    }

    private func toNormal() {
        mode = .normal
        parser.reset()
        pending = ""
        line = ""
    }

    /// The name a key goes by in the grammar, or nil for one with no name
    /// (arrows, Tab, Return, space, function keys), which are not Vim's.
    private static func name(of event: NSEvent, control: Bool) -> String? {
        switch event.keyCode {
        case 53: return "esc"
        case 36, 76: return "return"
        case 51: return "backspace"
        default: break
        }
        if control {
            guard let letter = event.charactersIgnoringModifiers?.lowercased(), letter.count == 1 else { return nil }
            return "ctrl-" + letter
        }
        guard let text = event.characters, text.count == 1, let scalar = text.unicodeScalars.first,
              scalar.value > 0x20, !(0xF700...0xF8FF).contains(scalar.value), scalar.value != 0x7F
        else { return nil }
        return text
    }

    // MARK: - normal

    private func normal(_ key: String, tab: Tab, page: PageView) -> Bool {
        note = ""
        let result = parser.feed(key)
        pending = parser.pending
        switch result {
        case .pending, .unbound:
            return true
        case .run(let action, let count):
            perform(action, count: count, tab: tab, page: page)
            return true
        }
    }

    private func perform(_ action: VimAction, count: Int?, tab: Tab, page: PageView) {
        let n = max(count ?? 1, 1)
        switch action {
        case .scroll(let dx, let dy):
            scroll(tab, dx: dx * Self.step, dy: dy * Self.step)
        case .page(let pages):
            scroll(tab, pages: pages)
        case .edge(let edge):
            scroll(tab, edge: edge)
        case .back:
            if n > 1, let item = page.backForwardList.item(at: -n) { tab.go(to: item) } else { browser.back() }
        case .forward:
            if n > 1, let item = page.backForwardList.item(at: n) { tab.go(to: item) } else { browser.forward() }
        case .reload(let fromOrigin):
            browser.reload(fromOrigin: fromOrigin)
        case .step(let by):
            // A step at a time rather than one jump: tabs hidden in a folded
            // group or put away are the browser's to skip (Browser.step).
            for _ in 0..<abs(by) { browser.step(by < 0 ? -1 : 1) }
        case .goToTab(let number):
            browser.select(index: number - 1)
        case .closeTab: browser.closeFront()
        case .reopenTab: browser.reopen()
        case .newTab: browser.launch()
        case .openAddress: browser.edit()
        case .copyAddress: browser.copyAddress()
        case .pasteAndGo(let newTab):
            if newTab, let text = NSPasteboard.general.string(forType: .string),
               let url = browser.destination(for: text.trimmingCharacters(in: .whitespacesAndNewlines)) {
                _ = browser.open(url, foreground: true, from: tab)
            } else if !newTab {
                browser.pasteAndGo()
            }
        case .hints(let newTab):
            showHints(on: tab, newTab: newTab)
        case .searchNext(let forward):
            guard let last = lastSearch else { note = "No previous search"; return }
            find(last.text, forward: forward == last.forward, on: tab)
        case .prompt(let character):
            prompt = character
            line = ""
            mode = .command
        case .insert:
            focusField(tab)
        case .open(let text, let newTab):
            guard let url = browser.destination(for: text) else { note = "Not an address: \(text)"; return }
            if newTab { _ = browser.open(url, foreground: true, from: tab) } else { tab.go(to: url) }
        case .search(let text, let forward):
            lastSearch = (text, forward)
            find(text, forward: forward, on: tab)
        case .closeWindow:
            browser.closeWindow()
        }
    }

    // MARK: - command line

    /// A key typed on the line along the foot. Everything is the line's.
    private func typeLine(_ key: String) -> Bool {
        switch key {
        case "esc":
            toNormal()
        case "backspace":
            if line.isEmpty { toNormal() } else { line.removeLast() }
        case "return":
            let typed = line
            let kind = prompt
            toNormal()
            run(line: typed, prompt: kind)
        default:
            if key.count == 1 { line += key }
        }
        return true
    }

    private func run(line typed: String, prompt kind: Character) {
        guard let tab = browser.active, let page = tab.built else { return }
        if kind != ":" {
            let text = typed.trimmingCharacters(in: .whitespaces)
            guard !text.isEmpty else { return }
            perform(.search(text, forward: kind == "/"), count: nil, tab: tab, page: page)
            return
        }
        guard !typed.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        guard let action = VimLine.parse(typed) else {
            note = "Not a command: \(typed)"
            return
        }
        perform(action, count: nil, tab: tab, page: page)
    }

    // MARK: - the page

    /// j, k, h, l and the rest, on whatever scrolls under the middle of the
    /// page: a page's own panel (a mail list, a chat) before the page.
    private func scroll(_ tab: Tab, dx: Int = 0, dy: Int = 0, pages: Double = 0, edge: VimAction.Edge? = nil) {
        tab.built?.callInSearch(Self.scrollScript, arguments: [
            "dx": dx, "dy": dy, "pages": pages, "edge": edge.map { "\($0)" } ?? "",
        ])
    }

    private static let scrollScript = #"""
    function scrollable(el) {
      var s = getComputedStyle(el);
      return (/(auto|scroll|overlay)/.test(s.overflowY) && el.scrollHeight > el.clientHeight + 1)
        || (/(auto|scroll|overlay)/.test(s.overflowX) && el.scrollWidth > el.clientWidth + 1);
    }
    var root = document.scrollingElement || document.documentElement;
    var el = document.elementFromPoint(innerWidth / 2, innerHeight / 2);
    while (el && el !== document.body && el !== document.documentElement && !scrollable(el)) el = el.parentElement;
    var box = (el && el !== document.body && el !== document.documentElement) ? el : root;
    var h = box === root ? innerHeight : box.clientHeight;
    if (edge === 'top') box.scrollTo({ top: 0, behavior: 'instant' });
    else if (edge === 'bottom') box.scrollTo({ top: box.scrollHeight, behavior: 'instant' });
    else if (edge === 'left') box.scrollTo({ left: 0, behavior: 'instant' });
    else if (edge === 'right') box.scrollTo({ left: box.scrollWidth, behavior: 'instant' });
    else box.scrollBy({ left: dx, top: dy + pages * h * 0.9, behavior: 'instant' });
    """#

    /// `/` and `n`: the page's own search, which selects the match and scrolls
    /// to it. Lower case matches either, as vim's smartcase does.
    private func find(_ text: String, forward: Bool, on tab: Tab) {
        let exact = text != text.lowercased()
        tab.built?.callInSearch("return window.find(text, exact, !forward, true, false, false, false);",
                         arguments: ["text": text, "exact": exact, "forward": forward]) { [weak self] found in
            if found as? Bool == false { self?.note = "Pattern not found: \(text)" }
        }
    }

    /// Esc: the field on the page lets go, and the keys are Vim's again.
    private func leaveField(_ tab: Tab) {
        toNormal()
        tab.built?.evaluateInSearch("if (document.activeElement && document.activeElement !== document.body) document.activeElement.blur(); void 0")
    }

    /// `i`: the first field on the page that takes typing, in view, focused;
    /// with none, the keys are the page's until Esc (a site with keys of its
    /// own, a game).
    private func focusField(_ tab: Tab) {
        tab.built?.callInSearch(Self.focusScript, arguments: [:]) { [weak self] found in
            guard let self else { return }
            // The caret in a field is Insert by itself (Tab.typing).
            if found as? Bool != true { self.mode = .insert }
        }
    }

    private static let focusScript = #"""
    var fields = document.querySelectorAll('input:not([type=hidden]):not([type=checkbox]):not([type=radio]):not([type=button]):not([type=submit]):not([type=image]):not([type=file]), textarea, [contenteditable=""], [contenteditable=true]');
    for (var i = 0; i < fields.length; i++) {
      var f = fields[i], r = f.getBoundingClientRect();
      if (f.disabled || f.readOnly || r.width < 2 || r.height < 2 || r.bottom < 0 || r.top > innerHeight) continue;
      var s = getComputedStyle(f);
      if (s.visibility === 'hidden' || s.display === 'none') continue;
      f.focus();
      return true;
    }
    return false;
    """#

    // MARK: - hints

    private func showHints(on tab: Tab, newTab: Bool) {
        opens = newTab
        tab.built?.evaluateInSearch(Self.hintScript + "; window.__vimHints.show()") { [weak self] count in
            guard let self else { return }
            guard (count as? Int ?? 0) > 0 else {
                self.note = "No links here"
                return
            }
            self.mode = .hint
            self.line = ""
        }
    }

    /// A key while the labels are up. Letters narrow them; the one left is
    /// clicked, as a real click would be (so it counts as the user's, and a
    /// new tab opens in front as a ⌘-click does).
    private func pick(_ key: String, in tab: Tab, page: PageView) -> Bool {
        switch key {
        case "esc":
            tab.built?.evaluateInSearch("window.__vimHints && window.__vimHints.cancel(); void 0")
            toNormal()
        case "backspace":
            line = String(line.dropLast())
            tab.built?.evaluateInSearch("window.__vimHints && window.__vimHints.back(); void 0")
        default:
            guard key.count == 1, let letter = key.lowercased().first, letter.isLetter else { return true }
            line.append(letter)
            let held: NSEvent.ModifierFlags = opens ? .command : []
            tab.built?.callInSearch("return window.__vimHints ? window.__vimHints.press(letter) : 'gone';",
                             arguments: ["letter": String(letter)]) { [weak self, weak page] answer in
                guard let self, self.mode == .hint, let answer = answer as? String else { return }
                switch answer {
                case "pending": break
                case "none":
                    self.line.removeLast()
                case "gone":
                    self.toNormal()
                default:
                    // "x,y": where the label's thing is, in the page's pixels.
                    let at = answer.split(separator: ",").compactMap { Double($0) }
                    self.toNormal()
                    if let page, at.count == 2 { PageHands.click(page, at: at, held: held) }
                }
            }
        }
        return true
    }

    /// Labels over everything that can be clicked and is in view: home-row
    /// letters first, every label the same length so none is the start of
    /// another. Lives in the page until a label is chosen or Esc.
    private static let hintScript = #"""
    window.__vimHints = window.__vimHints || (function () {
      var letters = 'asdfghjklqwertyuiopzxcvbnm', root = null, items = [], typed = '';
      var selector = 'a[href], button, input:not([type=hidden]), select, textarea, summary, label[for], [role=button], [role=link], [role=tab], [role=menuitem], [role=checkbox], [role=switch], [role=option], [onclick], [tabindex]:not([tabindex="-1"]), [contenteditable=""], [contenteditable=true]';
      function seen(el) {
        var r = el.getBoundingClientRect();
        if (r.width < 3 || r.height < 3 || r.bottom < 0 || r.right < 0 || r.top > innerHeight || r.left > innerWidth) return null;
        var s = getComputedStyle(el);
        if (s.visibility === 'hidden' || s.display === 'none' || s.pointerEvents === 'none') return null;
        var x = Math.min(Math.max(r.left + r.width / 2, 1), innerWidth - 1), y = Math.min(Math.max(r.top + r.height / 2, 1), innerHeight - 1);
        var top = document.elementFromPoint(x, y);
        // Covered by something that isn't it or part of it: not clickable now.
        if (!top || !(el === top || el.contains(top) || top.contains(el))) return null;
        return { x: x, y: y, left: r.left, top: r.top };
      }
      function label(i, length) {
        var out = '';
        for (var k = 0; k < length; k++) { out = letters[i % letters.length] + out; i = Math.floor(i / letters.length); }
        return out;
      }
      function draw() {
        items.forEach(function (it) {
          var on = it.name.indexOf(typed) === 0;
          it.tag.style.display = on ? '' : 'none';
          it.tag.firstChild.nodeValue = it.name.slice(typed.length);
        });
      }
      return {
        show: function () {
          this.cancel();
          var found = [], nodes = document.querySelectorAll(selector);
          for (var i = 0; i < nodes.length; i++) {
            var at = seen(nodes[i]);
            if (at) found.push(at);
          }
          if (!found.length) return 0;
          var length = Math.max(1, Math.ceil(Math.log(found.length) / Math.log(letters.length)));
          root = document.createElement('div');
          root.setAttribute('style', 'all:initial;position:fixed;inset:0;z-index:2147483647;pointer-events:none');
          items = found.map(function (at, i) {
            var tag = document.createElement('span');
            var name = label(i, length);
            tag.appendChild(document.createTextNode(name));
            tag.setAttribute('style', 'all:initial;position:fixed;left:' + Math.max(at.left - 2, 0) + 'px;top:' + Math.max(at.top - 2, 0) + 'px;font:bold 11px/1 ui-monospace,Menlo,monospace;color:#000;background:#ffd84d;border:1px solid #c9a400;border-radius:3px;padding:1px 3px;text-transform:uppercase;box-shadow:0 1px 2px rgba(0,0,0,.3)');
            root.appendChild(tag);
            return { name: name, x: at.x, y: at.y, tag: tag };
          });
          typed = '';
          (document.body || document.documentElement).appendChild(root);
          return items.length;
        },
        press: function (letter) {
          if (!root) return 'gone';
          var next = typed + letter;
          var live = items.filter(function (it) { return it.name.indexOf(next) === 0; });
          if (!live.length) return 'none';
          typed = next;
          if (live.length === 1 && live[0].name === typed) {
            var hit = live[0];
            this.cancel();
            return hit.x + ',' + hit.y;
          }
          draw();
          return 'pending';
        },
        back: function () { typed = typed.slice(0, -1); if (root) draw(); },
        cancel: function () { if (root) root.remove(); root = null; items = []; typed = ''; }
      };
    })()
    """#
}

/// The line along the foot of the window: the mode, what has been typed so
/// far, and the page's address, as vim's own does.
struct VimLineView: View {
    @ObservedObject var browser: Browser
    @ObservedObject var prefs: Preferences
    @ObservedObject var vim: Vim

    var body: some View {
        if prefs.vimMode, let tab = browser.active, tab.isWeb {
            Inner(vim: vim, tab: tab)
        }
    }

    private struct Inner: View {
        @ObservedObject var vim: Vim
        @ObservedObject var tab: Tab

        var body: some View {
            let mode = vim.shown(typing: tab.typing)
            HStack(spacing: 10) {
                Text(mode)
                    .fontWeight(.semibold)
                    .foregroundStyle(mode == "INSERT" ? Palette.ink : Palette.muted)
                if vim.mode == .command || vim.mode == .hint {
                    Text(vim.line)
                } else if !vim.note.isEmpty {
                    Text(vim.note)
                } else {
                    Text(tab.address?.absoluteString ?? "")
                        .foregroundStyle(Palette.muted)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
                Spacer(minLength: 0)
                if !vim.pending.isEmpty { Text(vim.pending) }
            }
            .font(.system(size: 11, design: .monospaced))
            .foregroundStyle(Palette.ink)
            .padding(.horizontal, 10)
            .frame(height: 20)
            .background(Palette.ground)
            .overlay(alignment: .top) { Palette.hairline.frame(height: 1) }
            .allowsHitTesting(false)
        }
    }
}
