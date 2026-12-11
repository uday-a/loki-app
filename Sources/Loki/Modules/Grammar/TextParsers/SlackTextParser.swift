import Foundation

struct SlackTextParser: WritingTextParser {
    func extract(_ text: String, from copy: WritingSelectionCopy?) -> ExtractedWritingContent {
        guard let copy else { return .unsupported }
        if let native = copy.chromium {
            guard let draft = SlackRichDraft(data: native, original: text) else { return .unsupported }
            if draft.containsFormatting || draft.hasLiteralLayout { return .structured(draft) }
        } else if let draft = SlackRichDraft(plainMarkup: text) {
            guard copy.html != nil || copy.rtf != nil || !Self.mayDisplaySlackEntity(text) else { return .unsupported }
            return .structured(draft)
        }
        return GenericTextParser().extract(text, from: copy)
    }

    // Work on the source, before Slack's native style runs split a link or
    // fence. Offsets returned here are UTF-16 offsets, like Quill and AX.
    private static let slackStructure = try! NSRegularExpression(pattern: [
        #"<(?:[@#!][^<>\r\n]+|(?:mailto:|[a-z][a-z0-9+.-]*://)[^<>\r\n]+|[^<>\s|]+\|[^<>\r\n]+)>"#,
        #"(?<![\w:]):[a-zA-Z0-9_+-]+:(?::skin-tone-[2-6]:)?"#,
        #"(?i)\b(?:in|at|to|from|with|by|via|for|on|about|before|after|except|without|until|only)[ \t]+(?=[@#<]|\uFFFC|https?://)"#,
        #"[0-9#*]\uFE0F?\u20E3|\[selected:[^\]\r\n]+\]"#,
        #"(?m)^(?:Forwarded message from|Attachment:)[ \t]+[^\r\n]+"#
    ].map { "(?:\($0))" }.joined(separator: "|"))

    static func proseRanges(in text: String) -> [NSRange] {
        GenericTextParser.proseRanges(in: text, protecting: [slackStructure])
    }
    static func slackProseAfterLeadingMentions(_ text: String) -> NSRange? {
        let source = text as NSString
        var offset = 0
        for name in ProtectedText.mask(text).spans {
            guard name.hasPrefix("@"), source.substring(from: offset).hasPrefix(name) else { break }
            offset += name.utf16.count
            let tail = source.substring(from: offset)
            guard tail.first?.isWhitespace == true else { return nil }
            offset += String(tail.prefix(while: \.isWhitespace)).utf16.count
        }
        guard offset > 0, offset < source.length,
              ProofreadingFormat.isPlainWritingText(source.substring(from: offset)) else { return nil }
        return NSRange(location: offset, length: source.length - offset)
    }

    static func mayDisplaySlackEntity(_ text: String) -> Bool {
        text.range(of: #"(?<!\w)[@#][\p{L}\p{N}_]|https?://|:[\w+-]+:"#,
                   options: .regularExpression) != nil
    }

    static func hasRichComposerHTML(_ html: String) -> Bool {
        // Chromium's copy wrapper can carry the composer's theme background and
        // rich-text container marker even when the selected content is plain.
        // Check the fragment for actual styles and Slack entities.
        let fragment = clipboardFragment(html)
        return fragment.range(of: #"(?i)</?(?!(?:html|head|body|meta|div|p|span|br)\b)[a-z][\w:-]*\b|\bdata-[\w-]*(?:mention|user-id|channel-id)\b|data-stringify-type\s*=\s*["'](?:mention|channel|user|emoji|code)|contenteditable\s*=\s*["']?false\b|<span\b[^>]*\bstyle\s*=\s*["'][^"']*(?:background(?:-color)?|(?<![-\w])color)\s*:|font-weight\s*:\s*(?:bold|[6-9]00)|font-style\s*:\s*(?:italic|oblique)|text-decoration(?:-line)?\s*:\s*[^;"]*(?:underline|line-through)"#,
                              options: .regularExpression) != nil
    }

    private static func clipboardFragment(_ html: String) -> Substring {
        if let start = html.range(of: "<!--StartFragment-->"),
           let end = html.range(of: "<!--EndFragment-->", range: start.upperBound..<html.endIndex) {
            return html[start.upperBound..<end.lowerBound]
        }
        return html[...]
    }

    /// Only a single, uniformly styled prose word. Slack entities and code
    /// never enter the HTML paste path, even when their labels match the word.
    static func replacingHTMLWord(_ word: String, with replacement: String, in html: String) -> String? {
        guard html.utf8.count <= 32_768, !word.isEmpty, !replacement.isEmpty else { return nil }
        let fragment = clipboardFragment(html).trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: #"(?i)^<meta\s+charset=["']?utf-8["']?\s*/?>"#, with: "", options: .regularExpression)
        guard !fragment.contains("<!"), !fragment.contains("<?") else { return nil }
        let xml = "<fragment>\(fragment)</fragment>"
        let parser = XMLParser(data: Data(xml.utf8))
        guard parser.parse(), let document = try? XMLDocument(xmlString: xml, options: [.nodePreserveWhitespace, .nodeLoadExternalEntitiesNever]),
              let root = document.rootElement() else { return nil }
        var node: XMLNode = root
        while let children = node.children, children.count == 1, let child = children.first {
            if child.kind == .text, child.stringValue == word {
                child.stringValue = replacement
                return root.children?.first?.xmlString
            }
            guard let element = child as? XMLElement,
                  ["html", "body", "div", "p", "span", "b", "strong", "i", "em", "u", "s", "strike", "del"].contains(element.name?.lowercased() ?? ""),
                  (element.attributes ?? []).allSatisfy(isWordFormattingAttribute) else { return nil }
            node = child
        }
        return nil
    }

    private static func isWordFormattingAttribute(_ attribute: XMLNode) -> Bool {
        switch attribute.name?.lowercased() {
        case "dir", "lang": return true
        case "style":
            let css = attribute.stringValue?.lowercased() ?? ""
            guard !["url(", "\\", "mono", "courier", "menlo", "consolas"].contains(where: css.contains) else { return false }
            let allowed = ["font-family", "font-size", "font-weight", "font-style", "color", "background-color",
                           "text-decoration", "text-decoration-line", "white-space", "letter-spacing"]
            return css.split(separator: ";").allSatisfy { declaration in
                let parts = declaration.split(separator: ":", maxSplits: 1)
                return parts.count == 2 && allowed.contains(parts[0].trimmingCharacters(in: .whitespacesAndNewlines))
            }
        default: return false
        }
    }
}
