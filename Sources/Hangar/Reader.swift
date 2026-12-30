import AppKit
import HangarCore
import SwiftUI

/// The part of a search result that has the words, ready to show.
struct Reading {
    var page: Page?
    var around = 1
    var text = NSAttributedString()
    var matches: [NSRange] = []
    var at = 0
    var hasMore = false
    /// Set while it's being read, and when that failed.
    var loading = true
    var problem: String?

    mutating func show(_ t: NSAttributedString, _ query: String, startingAt start: Int = 0) {
        // With more around it, you stay at the match you were at
        let old = text.length > 0 && matches.indices.contains(at) ? (t.string as NSString).range(of: text.string) : NSRange(location: NSNotFound, length: 0)
        let start = old.location == NSNotFound ? start : old.location + matches[at].location
        text = t
        matches = Search.ranges(of: query, in: t.string)
        at = matches.firstIndex { $0.location >= start } ?? 0
        loading = false
    }
}

/// Markdown as text to read: enough of it to look right, without pictures or links to click.
@MainActor enum Markdown {
    static let size: CGFloat = 13
    private static let quiet = NSColor.white.withAlphaComponent(0.58)

    static func text(_ s: String, inCode: Bool = false) -> NSAttributedString {
        let out = NSMutableAttributedString()
        var code = inCode
        for l in s.components(separatedBy: "\n") {
            let t = l.trimmingCharacters(in: .whitespaces)
            if t.hasPrefix("```") { code.toggle(); continue }
            if code || t.hasPrefix("|") { out.append(line(plain(l, .monospacedSystemFont(ofSize: 12, weight: .regular)), after: 0)); continue }
            if t.isEmpty { out.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: 7)])); continue }
            if t.hasPrefix("<!--"), t.hasSuffix("-->") { continue }
            let indent = CGFloat(l.prefix { $0 == " " || $0 == "\t" }.reduce(0) { $0 + ($1 == "\t" ? 4 : 1) }) * 5
            if let m = t.firstMatch(of: #/^(#{1,6}) +(.*)$/#) {
                out.append(line(inline(String(m.2), .systemFont(ofSize: m.1.count == 1 ? 17 : m.1.count == 2 ? 15 : 13.5, weight: .semibold)), before: out.length == 0 ? 0 : 8, after: 6))
            } else if let m = t.firstMatch(of: #/^[-*+] +\[([ xX])\] +(.*)$/#) {
                let done = m.1 != " "
                out.append(item(done ? "☑" : "☐", inline(String(m.2), .systemFont(ofSize: size), done ? quiet : Theme.text), indent))
            } else if let m = t.firstMatch(of: #/^[-*+] +(.*)$/#) { out.append(item("•", inline(String(m.1), .systemFont(ofSize: size)), indent))
            } else if let m = t.firstMatch(of: #/^(\d+[.)]) +(.*)$/#) { out.append(item(String(m.1), inline(String(m.2), .systemFont(ofSize: size)), indent))
            } else if let m = t.firstMatch(of: #/^> ?(.*)$/#) { out.append(item("", inline(String(m.1), .systemFont(ofSize: size), quiet), indent))
            } else { out.append(line(inline(t, .systemFont(ofSize: size)), after: 4)) }
        }
        return out
    }

    /// Who said what, one after the other, and where the one at `at` begins.
    static func text(_ p: Talk.Passage) -> (NSAttributedString, Int) {
        let out = NSMutableAttributedString()
        var start = 0
        for (i, m) in p.messages.enumerated() {
            if i == p.at { start = out.length }
            out.append(line(plain(m.isYours ? "You" : "Claude", .systemFont(ofSize: 11, weight: .semibold), quiet), before: i == 0 ? 0 : 14, after: 4))
            out.append(text(m.text))
        }
        return (out, start)
    }

    private static func plain(_ s: String, _ font: NSFont, _ color: NSColor = Theme.text) -> NSMutableAttributedString {
        NSMutableAttributedString(string: s, attributes: [.font: font, .foregroundColor: color])
    }

    private static func inline(_ s: String, _ font: NSFont, _ color: NSColor = Theme.text) -> NSMutableAttributedString {
        guard s.contains(where: { "*_`[~\\<&".contains($0) }), let a = try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)) else { return plain(s, font, color) }
        let out = NSMutableAttributedString()
        for r in a.runs {
            let how = r.inlinePresentationIntent ?? []
            var f = how.contains(.code) ? NSFont.monospacedSystemFont(ofSize: font.pointSize - 1, weight: .regular) : font
            if how.contains(.stronglyEmphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .boldFontMask) }
            if how.contains(.emphasized) { f = NSFontManager.shared.convert(f, toHaveTrait: .italicFontMask) }
            let part = plain(String(a[r.range].characters), f, r.link == nil ? color : Theme.accent)
            if how.contains(.strikethrough) { part.addAttribute(.strikethroughStyle, value: NSUnderlineStyle.single.rawValue, range: NSRange(location: 0, length: part.length)) }
            out.append(part)
        }
        return out
    }

    private static func line(_ s: NSMutableAttributedString, before: CGFloat = 0, after: CGFloat, indent: CGFloat = 0, hanging: CGFloat = 0) -> NSAttributedString {
        let p = NSMutableParagraphStyle()
        (p.lineSpacing, p.paragraphSpacingBefore, p.paragraphSpacing) = (3, before, after)
        (p.firstLineHeadIndent, p.headIndent) = (indent, indent + hanging)
        p.tabStops = [NSTextTab(textAlignment: .left, location: indent + hanging)]
        s.append(NSAttributedString(string: "\n", attributes: [.font: NSFont.systemFont(ofSize: size)]))
        s.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: s.length))
        return s
    }

    private static func item(_ mark: String, _ s: NSMutableAttributedString, _ indent: CGFloat) -> NSAttributedString {
        s.insert(plain(mark + "\t", .systemFont(ofSize: size), quiet), at: 0)
        return line(s, after: 4, indent: indent, hanging: 20)
    }
}

/// Text to select and copy from, with the words marked and the one you're at in view.
struct ReadingText: NSViewRepresentable {
    let reading: Reading

    final class TextView: NSTextView {
        /// What you type after a click in here still goes to the search.
        override func keyDown(with e: NSEvent) {
            func field(_ v: NSView) -> NSTextField? { (v as? NSTextField).flatMap { $0.isEditable ? $0 : nil } ?? v.subviews.lazy.compactMap(field).first }
            guard let w = window, let f = w.contentView.flatMap(field), w.makeFirstResponder(f), let editor = f.currentEditor() else { return super.keyDown(with: e) }
            editor.selectedRange = NSRange(location: (editor.string as NSString).length, length: 0)
            editor.keyDown(with: e)
        }
    }

    final class Scroll: NSScrollView {
        let view = TextView(usingTextLayoutManager: false)
        private var shown = NSAttributedString()
        private var target: NSRange?

        func show(_ r: Reading) {
            let new = !shown.isEqual(to: r.text), now = r.matches.indices.contains(r.at) ? r.matches[r.at] : nil
            guard new || now != target, let s = view.textStorage else { return }
            if new {
                keep = place(in: r.text)
                shown = r.text
                s.setAttributedString(r.text)
            }
            s.beginEditing()
            for m in r.matches { s.addAttribute(.backgroundColor, value: NSColor.systemYellow.withAlphaComponent(m == now ? 0.55 : 0.22), range: m) }
            s.endEditing()
            target = now
            needsReveal = true
            needsLayout = true
        }

        private var needsReveal = false
        /// The character at the top of what you see, and how far it's scrolled past.
        private var keep: (at: Int, past: CGFloat)?

        /// Where that will be, when what shows now only gets more around it.
        private func place(in new: NSAttributedString) -> (at: Int, past: CGFloat)? {
            guard shown.length > 0, let l = view.layoutManager, let c = view.textContainer else { return nil }
            let old = (new.string as NSString).range(of: shown.string)
            guard old.location != NSNotFound else { return nil }
            let y = contentView.bounds.minY
            let g = l.glyphIndex(for: NSPoint(x: 0, y: y - view.textContainerInset.height), in: c)
            return (old.location + l.characterIndexForGlyph(at: g), y - top(of: NSRange(location: l.characterIndexForGlyph(at: g), length: 1), l, c))
        }

        private func top(of r: NSRange, _ l: NSLayoutManager, _ c: NSTextContainer) -> CGFloat {
            l.boundingRect(forGlyphRange: l.glyphRange(forCharacterRange: r, actualCharacterRange: nil), in: c).minY + view.textContainerInset.height
        }

        override func layout() {
            super.layout()
            guard needsReveal, bounds.width > 100, let l = view.layoutManager, let c = view.textContainer else { return }
            needsReveal = false
            l.ensureLayout(for: c)
            view.sizeToFit()
            // A match goes a third of the way down, so you see what leads up to it
            let y = keep.map { top(of: NSRange(location: $0.at, length: 1), l, c) + $0.past } ?? target.map { top(of: $0, l, c) - bounds.height / 3 } ?? 0
            keep = nil
            contentView.scroll(to: NSPoint(x: 0, y: max(0, min(y, view.frame.height - bounds.height))))
            reflectScrolledClipView(contentView)
        }
    }

    func makeNSView(context _: Context) -> Scroll {
        let s = Scroll(), v = s.view
        (v.isEditable, v.isSelectable, v.drawsBackground, v.isRichText) = (false, true, false, true)
        v.textContainerInset = NSSize(width: 15, height: 16)
        (v.isVerticallyResizable, v.isHorizontallyResizable, v.autoresizingMask) = (true, false, .width)
        v.maxSize = NSSize(width: CGFloat.greatestFiniteMagnitude, height: .greatestFiniteMagnitude)
        v.textContainer?.widthTracksTextView = true
        (s.documentView, s.drawsBackground, s.hasVerticalScroller, s.autohidesScrollers, s.scrollerStyle) = (v, false, true, true, .overlay)
        return s
    }
    func updateNSView(_ v: Scroll, context _: Context) { v.show(reading) }
}

/// The section of a search result with the words in it.
struct ReaderView: View {
    let model: AppModel
    let row: AppModel.Row

    var body: some View {
        let r = model.readings[row.id]
        VStack(spacing: 0) {
            Group {
                if let r, !r.loading, r.problem == nil { ReadingText(reading: r) } else {
                    Text(r?.problem ?? "").font(.system(size: 13)).foregroundStyle(Theme.quiet)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading).padding(20)
                }
            }
            if let r, !r.loading, r.hasMore || r.matches.count > 1 {
                HStack(spacing: 14) {
                    if r.hasMore { Button { model.readMore() } label: { Hint(key: "⌘↓", what: "Show more").contentShape(Rectangle()) } }
                    Spacer()
                    if r.matches.count > 1 {
                        Text("\(r.at + 1) of \(r.matches.count)").foregroundStyle(Theme.quiet).monospacedDigit()
                        Button { model.nextMatch() } label: { Hint(key: "⌘F", what: "Next match").contentShape(Rectangle()) }
                    }
                }
                .buttonStyle(.plain).font(.system(size: 12)).padding(.horizontal, 20).frame(height: 34)
            }
        }
        // Not for rows you only go past
        .task(id: row.id) { try? await Task.sleep(for: .milliseconds(80)); if !Task.isCancelled { await model.read(row) } }
    }
}

struct FoundView: View {
    let model: AppModel
    let row: AppModel.Row
    let found: Found

    var body: some View {
        VStack(spacing: 0) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(found.title).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                Text(([AppModel.name(of: found.source)] + (found.folder.isEmpty ? [] : [found.folder]) + (found.date.map { [$0.formatted(.dateTime.weekday(.abbreviated).day().month(.abbreviated).year())] } ?? [])).joined(separator: " · ")).font(.system(size: 11.5)).foregroundStyle(Theme.quiet).lineLimit(1)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 20).padding(.vertical, 13)
            Rectangle().fill(Theme.rule).frame(height: 1)
            ReaderView(model: model, row: row)
        }
    }
}

/// What you can do with something a source found.
struct FoundBar: View {
    let model: AppModel
    let found: Found

    var body: some View {
        HStack(spacing: 14) {
            if let u = found.url { Button { model.openRow(model.highlighted) } label: { Hint(key: "⏎", what: Self.opens(u)).contentShape(Rectangle()) } }
            Button { model.attach(model.highlighted) } label: { Hint(key: found.url == nil ? "⏎" : "⇥", what: "Attach to a conversation").contentShape(Rectangle()) }
        }
        .buttonStyle(.plain)
    }

    /// "Open in Safari"
    static func opens(_ u: URL) -> String {
        guard let app = NSWorkspace.shared.urlForApplication(toOpen: u) else { return "Open" }
        return "Open in \(FileManager.default.displayName(atPath: app.path).replacingOccurrences(of: ".app", with: ""))"
    }
}
