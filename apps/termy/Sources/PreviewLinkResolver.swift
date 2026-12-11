// PreviewLinkResolver.swift
//
// Decides whether a Cmd+clicked terminal link names a markdown, text, PDF or image file
// termy should preview, and which file on disk that is. SwiftTerm hands over
// the raw matched text — `docs/x.md`, `./x.pdf:12`, `file:///…/x.md`, often
// with prose punctuation or the rest of a Korean sentence (`x.md에 저장했습니다.`)
// stuck to it — and a relative path is relative to whatever cwd the agent
// printed it from, so callers pass candidate base directories in priority
// order and the first one holding the file wins.

import Foundation

enum PreviewLinkResolution: Equatable {
    /// Not a markdown, PDF or image link; the caller falls back to its URL handling.
    case notPreviewable
    /// Shaped like a markdown, PDF or image path, but no such file exists.
    case missing
    /// The markdown, PDF or image file to open, symlinks resolved.
    case file(URL)
}

enum PreviewLinkResolver {
    static let extensions: Set<String> = Set(["md", "markdown", "txt", "pdf"]).union(PreviewKind.imageExtensions)

    /// Cuts a path after the first extension not followed by a file-name
    /// character; built from `extensions` so the two never drift apart.
    private static let cutOffPattern =
        #"^.*?\.("# + extensions.sorted().joined(separator: "|") + #")(?![A-Za-z0-9._/-])"#

    private static let leadingPunctuation: Set<Character> = ["(", "[", "`", "'", "\""]
    private static let trailingPunctuation: Set<Character> = [".", ",", ";", ":", "!", "?", ")", "]", "`", "'", "\""]

    /// Resolves `linkText` to a markdown, PDF or image file. A relative path is tried
    /// against `baseDirectories` in order and the first base holding the
    /// file wins, so callers list the most likely base first.
    static func resolve(
        linkText: String,
        baseDirectories: [String],
        homeDirectory: String,
        isRegularFile: (String) -> Bool
    ) -> PreviewLinkResolution {
        guard let path = previewPath(from: linkText) else { return .notPreviewable }

        let candidates: [String]
        if path.hasPrefix("~/") {
            candidates = [(homeDirectory as NSString).appendingPathComponent(String(path.dropFirst(2)))]
        } else if path.hasPrefix("/") {
            candidates = [path]
        } else {
            var seen = Set<String>()
            candidates = baseDirectories
                .filter { !$0.isEmpty && seen.insert($0).inserted }
                .map { ($0 as NSString).appendingPathComponent(path) }
        }

        for candidate in candidates {
            let standardized = (candidate as NSString).standardizingPath
            if isRegularFile(standardized) {
                return .file(URL(fileURLWithPath: standardized).resolvingSymlinksInPath())
            }
        }
        return .missing
    }

    /// The path in `linkText` when it names a markdown, PDF or image file: surrounding
    /// punctuation, `file://`, `#fragment`, `:line[:col]` and text glued
    /// after the extension removed. nil for any other extension and for
    /// web URLs.
    static func previewPath(from linkText: String) -> String? {
        var text = Substring(linkText.trimmingCharacters(in: .whitespacesAndNewlines))
        while let first = text.first, leadingPunctuation.contains(first) {
            text = text.dropFirst()
        }
        while let last = text.last, trailingPunctuation.contains(last) {
            text = text.dropLast()
        }

        var path = String(text)
        if path.lowercased().hasPrefix("file://") {
            guard let url = URL(string: path), url.isFileURL else { return nil }
            path = url.path
        } else if path.contains("://") {
            // `https://…/README.md` is a web page, not a local file.
            return nil
        } else if let hash = path.firstIndex(of: "#") {
            path = String(path[..<hash])
        }
        path = stripLineSuffix(path)

        if !hasPreviewExtension(path) {
            // SwiftTerm's path regex keeps matching into Hangul particles
            // (`\w`), `**`, and trailing words ending in `.`; cut at the
            // first previewable extension that isn't followed by another file-name
            // character. A glued `:12에서` goes with the rest.
            guard let range = path.range(
                of: cutOffPattern,
                options: [.regularExpression, .caseInsensitive]
            ) else { return nil }
            path = String(path[range])
        }
        guard hasPreviewExtension(path) else { return nil }
        return path
    }

    /// SwiftTerm's path regex runs a path on over a space into the next word
    /// holding a `.`, so in `docs/a.md를 b.md로 바꾸고` the link it hands over
    /// is `docs/a.md를 b.` and a click on `b.md` would open `docs/a.md`.
    /// When the click (`clickOffset`, a Character offset into `linkText`)
    /// lands on a word after a previewable path has already ended, that word
    /// is a path of its own: completed from `followingText` (the screen text
    /// after the link) and tried next to the path before it first, the
    /// line's likeliest meaning, then against `baseDirectories`. nil when
    /// the click is on the path itself, or the link is one path with spaces.
    static func resolveGluedWord(
        linkText: String,
        clickOffset: Int,
        followingText: String,
        baseDirectories: [String],
        homeDirectory: String,
        isRegularFile: (String) -> Bool
    ) -> PreviewLinkResolution? {
        guard clickOffset >= 0, clickOffset < linkText.count else { return nil }
        let click = linkText.index(linkText.startIndex, offsetBy: clickOffset)
        guard !linkText[click].isWhitespace else { return nil }
        let wordStart = linkText[..<click].lastIndex(where: \.isWhitespace).map(linkText.index(after:))
            ?? linkText.startIndex
        guard wordStart > linkText.startIndex,
              let firstPath = previewPath(from: String(linkText[..<wordStart]))
        else { return nil }

        var word = String(linkText[wordStart...].prefix { !$0.isWhitespace })
        if linkText[wordStart...].allSatisfy({ !$0.isWhitespace }) {
            word += followingText.prefix { !$0.isWhitespace }
        }
        guard let path = previewPath(from: word) else { return .notPreviewable }

        let folder = (firstPath as NSString).deletingLastPathComponent
        let besideFirst: [String]
        if folder.isEmpty {
            besideFirst = []
        } else if folder == "~" || folder.hasPrefix("~/") {
            besideFirst = [(homeDirectory as NSString).appendingPathComponent(String(folder.dropFirst(2)))]
        } else if folder.hasPrefix("/") {
            besideFirst = [folder]
        } else {
            besideFirst = baseDirectories.filter { !$0.isEmpty }.map { ($0 as NSString).appendingPathComponent(folder) }
        }
        return resolve(
            linkText: path,
            baseDirectories: besideFirst + baseDirectories,
            homeDirectory: homeDirectory,
            isRegularFile: isRegularFile
        )
    }

    /// SwiftTerm's path regex never takes `(` or `)` into a path, so
    /// `…/전략 (보강판) 2026-10-20.pdf` arrives cut off at `…/전략`. Finds the
    /// file the screen actually names: an entry next to the cut-off path
    /// whose name starts with its last component and whose rest
    /// `followingText` (the screen text after the link) spells out,
    /// whitespace ignored because a wrap adds indentation or drops the space
    /// it broke at. A relative path tries `baseDirectories` in order; within
    /// one folder the longest matching name wins.
    // gstack-shortcut(dec-81b5e233): click-only fix, SwiftTerm's hover underline still stops at "(", upgrade when SwiftTerm's path regex is patched or bumped
    static func resolveCutOff(
        linkText: String,
        followingText: String,
        baseDirectories: [String],
        homeDirectory: String,
        listDirectory: (String) -> [String],
        isRegularFile: (String) -> Bool
    ) -> URL? {
        var text = Substring(linkText.trimmingCharacters(in: .whitespacesAndNewlines))
        while let first = text.first, leadingPunctuation.contains(first) {
            text = text.dropFirst()
        }
        // Schemed links arrive whole (OSC 8 or SwiftTerm's URL branch).
        guard !text.contains("://"), !text.lowercased().hasPrefix("file:"),
              let slash = text.lastIndex(of: "/")
        else { return nil }
        let folder = String(text[...slash])
        let namePrefix = String(text[text.index(after: slash)...])

        let folders: [String]
        if folder.hasPrefix("~/") {
            folders = [(homeDirectory as NSString).appendingPathComponent(String(folder.dropFirst(2)))]
        } else if folder.hasPrefix("/") {
            folders = [folder]
        } else {
            var seen = Set<String>()
            folders = baseDirectories
                .filter { !$0.isEmpty && seen.insert($0).inserted }
                .map { ($0 as NSString).appendingPathComponent(folder) }
        }

        let following = Substring(followingText)
        for folder in folders {
            let directory = (folder as NSString).standardizingPath
            var best: String?
            for name in listDirectory(directory) where name.hasPrefix(namePrefix) {
                let rest = name.dropFirst(namePrefix.count)
                guard !rest.isEmpty,
                      name.count > (best?.count ?? 0),
                      PreviewKind(fileURL: URL(fileURLWithPath: name)) != nil,
                      let end = endOfMatchIgnoringWhitespace(rest, in: following),
                      nameEnds(in: following, at: end),
                      isRegularFile((directory as NSString).appendingPathComponent(name))
                else { continue }
                best = name
            }
            if let best {
                return URL(fileURLWithPath: (directory as NSString).appendingPathComponent(best))
                    .resolvingSymlinksInPath()
            }
        }
        return nil
    }

    /// Where `needle` ends in `text` when `text` starts with it once
    /// whitespace is dropped from both; nil when it doesn't.
    static func endOfMatchIgnoringWhitespace<S: StringProtocol>(_ needle: S, in text: Substring) -> String.Index? {
        var n = needle.startIndex
        var t = text.startIndex
        while true {
            while n < needle.endIndex, needle[n].isWhitespace { n = needle.index(after: n) }
            guard n < needle.endIndex else { return t }
            while t < text.endIndex, text[t].isWhitespace { t = text.index(after: t) }
            guard t < text.endIndex, text[t] == needle[n] else { return nil }
            n = needle.index(after: n)
            t = text.index(after: t)
        }
    }

    /// True when a file name can end at `index`: the end of the text or
    /// anything but an ASCII file-name character. A `.` counts as an end
    /// only when no letter or digit follows (a full stop, not `.bak`).
    private static func nameEnds(in text: Substring, at index: String.Index) -> Bool {
        guard index < text.endIndex else { return true }
        func isNameCharacter(_ c: Character) -> Bool {
            c.isASCII && (c.isLetter || c.isNumber || "_-/".contains(c))
        }
        let next = text[index]
        if next == "." {
            let after = text.index(after: index)
            return after == text.endIndex || !isNameCharacter(text[after])
        }
        return !isNameCharacter(next)
    }

    /// `isRegularFile` for real use: `path`, symlinks followed, is a
    /// regular file. A FIFO or device named `x.md` would block the
    /// synchronous read on the main thread.
    static func fileExistsAsRegularFile(_ path: String) -> Bool {
        var info = stat()
        guard stat(path, &info) == 0 else { return false }
        return (info.st_mode & S_IFMT) == S_IFREG
    }

    private static func hasPreviewExtension(_ path: String) -> Bool {
        extensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Drops an editor-style `:12` or `:12:3` suffix.
    private static func stripLineSuffix(_ path: String) -> String {
        var result = Substring(path)
        for _ in 0..<2 {
            guard let colon = result.lastIndex(of: ":") else { break }
            let tail = result[result.index(after: colon)...]
            guard !tail.isEmpty, tail.allSatisfy({ $0.isASCII && $0.isNumber }) else { break }
            result = result[..<colon]
        }
        return String(result)
    }
}

/// Which preview window a file opens in, by extension.
enum PreviewKind: Equatable {
    case markdown
    /// Plain text: shown as-is in the markdown preview window.
    case text
    case pdf
    case image

    static let imageExtensions: Set<String> = [
        "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "avif", "tif", "tiff", "bmp", "svg",
    ]

    init?(fileURL: URL) {
        let ext = fileURL.pathExtension.lowercased()
        switch ext {
        case "md", "markdown": self = .markdown
        case "txt": self = .text
        case "pdf": self = .pdf
        case _ where Self.imageExtensions.contains(ext): self = .image
        default: return nil
        }
    }
}
