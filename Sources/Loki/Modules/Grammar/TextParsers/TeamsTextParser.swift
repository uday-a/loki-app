import Foundation

/// Teams supplies HTML for rich selections. Edit a verified text node in the
/// original composer so mention, quote and attachment objects stay in place.
struct TeamsTextParser: WritingTextParser {
    func extract(_ text: String, from copy: WritingSelectionCopy?) -> ExtractedWritingContent {
        guard let copy, WritingSelectionCopy.matches(copy.text, selected: text),
              let html = copy.html, html.utf8.count <= 2_000_000,
              html.range(of: #"(?i)<!\s*(DOCTYPE|ENTITY)"#, options: .regularExpression) == nil else { return .unsupported }
        // HTML tidy discards Teams' <at> and <attachment> tags, leaving their
        // labels looking like prose. Strictly parse the fragment instead.
        let fragment = html.replacingOccurrences(of: "&nbsp;", with: "&#160;")
            .replacingOccurrences(of: #"(?i)<br\s*>"#, with: "<br/>", options: .regularExpression)
            .replacingOccurrences(of: #"(?i)<meta\s+charset=["']?utf-8["']?\s*/?>"#, with: "", options: .regularExpression)
        let wrapped = "<body>\(fragment)</body>"
        let validator = XMLParser(data: Data(wrapped.utf8))
        validator.shouldResolveExternalEntities = false
        guard validator.parse(),
              let document = try? XMLDocument(xmlString: wrapped, options: [.nodePreserveWhitespace, .nodeLoadExternalEntitiesNever]),
              let root = document.rootElement() else { return .unsupported }
        let source = text as NSString
        var ranges: [NSRange] = []
        var containsProtectedNode = false
        func visit(_ node: XMLNode) {
            if node.kind == .text, let value = node.stringValue {
                let words = value.trimmingCharacters(in: .whitespacesAndNewlines)
                guard words.contains(where: \.isLetter), ProofreadingFormat.isPlainWritingText(words) else { return }
                let first = source.range(of: words, options: .literal)
                if first.location != NSNotFound, source.range(of: words, options: [.literal, .backwards]) == first {
                    ranges.append(first)
                }
                return
            }
            guard let element = node as? XMLElement, let tag = element.name?.lowercased() else { return }
            if tag == "head" { return }
            let neutral = ["html", "body", "div", "p", "span", "br"]
            let attrs = element.attributes ?? []
            guard neutral.contains(tag), attrs.allSatisfy({ attribute in
                // Unknown metadata on inline nodes can identify a native chip.
                ["dir", "lang", "xmlns"].contains(attribute.name?.lowercased() ?? "")
            }) else { containsProtectedNode = true; return }
            element.children?.forEach(visit)
        }
        visit(root)
        // With no rich objects, the whole verified selection may be edited.
        var end = 0
        let coversSelection = ranges.allSatisfy { range in
            guard range.location >= end else { return false }
            defer { end = NSMaxRange(range) }
            return source.substring(with: NSRange(location: end, length: range.location - end)).allSatisfy(\.isWhitespace)
        } && source.substring(from: end).allSatisfy(\.isWhitespace)
        if !containsProtectedNode, !ranges.isEmpty, coversSelection,
           case let .prose(full) = GenericTextParser().extract(text, from: copy) { return .prose(full) }
        guard let editable = ranges.max(by: { $0.length < $1.length }) else { return .unsupported }
        return .prose(editable)
    }
}
