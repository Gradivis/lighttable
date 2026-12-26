//
//  XMPPacket.swift
//  LightTableKit
//
//  Kit seam S2: an XMP sidecar as its own bytes, for SidecarWriter on every platform (XMLDocument is macOS only). A set
//  rewrites only the property's value (or adds the property and its namespace to the first rdf:Description); every
//  other byte of the file is kept as it was, comments, entities, whitespace and unknown XMP included. Element names are
//  resolved through the file's own `xmlns:` declarations, as XMLDocument resolved them for the writer before.
//

import Foundation

public final class XMPPacket {
    public private(set) var bytes: [UInt8]
    private var elements: [Element] = []

    private struct Attribute {
        var name: String
        var value: Range<Int>
        var quote: UInt8
        /// From the name to the closing quote.
        var whole: Range<Int>
    }

    private struct Element {
        var name: String
        /// From `<` to `>` inclusive.
        var tag: Range<Int>
        /// Between the start and the end tag; nil for `<name/>`.
        var content: Range<Int>?
        var attributes: [Attribute]
        /// Prefix to namespace, the element's own declarations over its parent's.
        var scope: [String: String]
    }

    /// Nil when the bytes are not well-formed enough to edit in place.
    public init?(_ data: Data) {
        bytes = [UInt8](data)
        guard parse() else { return nil }
    }

    public var data: Data { Data(bytes) }

    /// An `x:xmpmeta` or `rdf:RDF` root holding at least one `rdf:Description`, where `set` can put a property.
    public var isXMP: Bool {
        guard let root = elements.first,
              Self.is(root, root.name, "adobe:ns:meta/", "xmpmeta") || Self.is(root, root.name, Self.rdf, "RDF") else { return false }
        return elements.contains { Self.is($0, $0.name, Self.rdf, "Description") }
    }

    static let rdf = "http://www.w3.org/1999/02/22-rdf-syntax-ns#"

    /// The property set where it is (an element anywhere, else an attribute of an rdf:Description), else added as the last
    /// child of the first rdf:Description, declaring its namespace there when `prefix` is not already bound to it.
    public func set(_ value: String, _ namespace: String, prefix: String, local: String) {
        if let element = elements.first(where: { Self.is($0, $0.name, namespace, local) }) {
            let text = Self.escaped(value, quote: nil)
            if let content = element.content {
                replace(content, with: text)
            } else {
                replace(element.tag, with: open(element) + text + Array("</\(element.name)>".utf8))
            }
            return
        }
        for description in elements where Self.is(description, description.name, Self.rdf, "Description") {
            if let attribute = description.attributes.first(where: { Self.is(description, $0.name, namespace, local) }) {
                replace(attribute.value, with: Self.escaped(value, quote: attribute.quote))
                return
            }
        }
        add(namespace, prefix: prefix, local: local) { _ in Self.escaped(value, quote: nil) }
    }

    /// The property as the last child of the first rdf:Description, its namespace declared there when `prefix` is not
    /// already bound to it; `value` is given that element's scope.
    private func add(_ namespace: String, prefix: String, local: String, value: ([String: String]) -> [UInt8]) {
        guard let description = elements.first(where: { Self.is($0, $0.name, Self.rdf, "Description") }) else { return }
        var name = prefix
        while let bound = description.scope[name], bound != namespace { name += "x" }
        let declare = description.scope[name] == nil
        let child = Array("<\(name):\(local)>".utf8) + value(description.scope) + Array("</\(name):\(local)>".utf8)
        var start = open(description)
        if declare { start.insert(contentsOf: Array(" xmlns:\(name)=\"".utf8) + Self.escaped(namespace, quote: UInt8(ascii: "\"")) + [UInt8(ascii: "\"")], at: start.count - 1) }
        if let content = description.content {
            // The end of the content first, so the start tag's range still holds.
            bytes.replaceSubrange(content.upperBound..<content.upperBound, with: child)
            bytes.replaceSubrange(description.tag, with: start)
            reparse()
        } else {
            replace(description.tag, with: start + child + Array("</\(description.name)>".utf8))
        }
    }

    /// AN1: an `rdf:Alt` (one `x-default` item, as `dc:description` is written) or an `rdf:Bag` (`dc:subject`).
    public enum Container: String { case alt = "Alt", bag = "Bag" }

    /// AN1: the property's whole value replaced by `items` in `container`, where it is (an element anywhere; an attribute
    /// of an rdf:Description is taken off and the property added as an element), else added as the last child of the
    /// first rdf:Description. Every other byte stays as it was.
    public func set(_ items: [String], in container: Container, _ namespace: String, prefix: String, local: String) {
        func value(_ scope: [String: String]) -> [UInt8] {
            let rdf = scope.first { $0.value == Self.rdf }?.key ?? "rdf"
            let li = container == .alt ? "<\(rdf):li xml:lang=\"x-default\">" : "<\(rdf):li>"
            return Array("<\(rdf):\(container.rawValue)>".utf8)
                + items.flatMap { Array(li.utf8) + Self.escaped($0, quote: nil) + Array("</\(rdf):li>".utf8) }
                + Array("</\(rdf):\(container.rawValue)>".utf8)
        }
        if let element = elements.first(where: { Self.is($0, $0.name, namespace, local) }) {
            if let content = element.content {
                replace(content, with: value(element.scope))
            } else {
                replace(element.tag, with: open(element) + value(element.scope) + Array("</\(element.name)>".utf8))
            }
            return
        }
        for description in elements where Self.is(description, description.name, Self.rdf, "Description") {
            if let attribute = description.attributes.first(where: { Self.is(description, $0.name, namespace, local) }) {
                var range = attribute.whole
                while range.lowerBound > description.tag.lowerBound, Self.space(bytes[range.lowerBound - 1]) { range = (range.lowerBound - 1)..<range.upperBound }
                replace(range, with: [])
                break
            }
        }
        add(namespace, prefix: prefix, local: local, value: value)
    }

    /// HIST2: takes the property off wherever it is (each element of that name, else the attribute of an
    /// rdf:Description), with nothing else changed: the bytes around it stay exactly as they were, apart from the white
    /// space just before an attribute. Nothing when it is not there.
    public func remove(_ namespace: String, local: String) {
        while let element = elements.first(where: { Self.is($0, $0.name, namespace, local) }) {
            var end = element.tag.upperBound
            if let content = element.content, let close = find(">", from: content.upperBound) { end = close + 1 }
            replace(element.tag.lowerBound..<end, with: [])
        }
        while let description = elements.first(where: { element in
            Self.is(element, element.name, Self.rdf, "Description") && element.attributes.contains { Self.is(element, $0.name, namespace, local) }
        }), let attribute = description.attributes.first(where: { Self.is(description, $0.name, namespace, local) }) {
            var range = attribute.whole
            while range.lowerBound > description.tag.lowerBound, Self.space(bytes[range.lowerBound - 1]) { range = (range.lowerBound - 1)..<range.upperBound }
            replace(range, with: [])
        }
    }

    // MARK: Editing

    /// A start tag as `<name ...>`: an empty element's own tag without its `/`.
    private func open(_ element: Element) -> [UInt8] {
        var tag = Array(bytes[element.tag])
        guard element.content == nil else { return tag }
        tag.removeLast() // >
        tag.removeLast() // /
        while let last = tag.last, Self.space(last) { tag.removeLast() }
        return tag + [UInt8(ascii: ">")]
    }

    private func replace(_ range: Range<Int>, with new: [UInt8]) {
        bytes.replaceSubrange(range, with: new)
        reparse()
    }

    private func reparse() {
        // The edit wrote only escaped text into a document that parsed: it still parses.
        let parsed = parse()
        assert(parsed)
    }

    /// As libxml2 escapes them: text `& < > CR`, attribute values also the quote and `TAB LF CR`.
    static func escaped(_ value: String, quote: UInt8?) -> [UInt8] {
        var out: [UInt8] = []
        for byte in value.utf8 {
            switch byte {
            case UInt8(ascii: "&"): out += Array("&amp;".utf8)
            case UInt8(ascii: "<"): out += Array("&lt;".utf8)
            case UInt8(ascii: ">"): out += Array("&gt;".utf8)
            case 13: out += Array("&#13;".utf8)
            case UInt8(ascii: "\"") where quote == UInt8(ascii: "\""): out += Array("&quot;".utf8)
            case UInt8(ascii: "'") where quote == UInt8(ascii: "'"): out += Array("&apos;".utf8)
            case 9 where quote != nil: out += Array("&#9;".utf8)
            case 10 where quote != nil: out += Array("&#10;".utf8)
            default: out.append(byte)
            }
        }
        return out
    }

    // MARK: Reading

    private static func `is`(_ element: Element, _ name: String, _ namespace: String, _ local: String) -> Bool {
        guard let colon = name.firstIndex(of: ":") else { return false }
        return name[name.index(after: colon)...] == local && element.scope[String(name[..<colon])] == namespace
    }

    private static func space(_ byte: UInt8) -> Bool { byte == 32 || byte == 9 || byte == 10 || byte == 13 }

    private static func nameByte(_ byte: UInt8) -> Bool { !space(byte) && byte != UInt8(ascii: "/") && byte != UInt8(ascii: ">") && byte != UInt8(ascii: "=") }

    private func find(_ needle: String, from start: Int) -> Int? {
        let n = Array(needle.utf8)
        guard n.count <= bytes.count else { return nil }
        var i = start
        while i + n.count <= bytes.count {
            if bytes[i] == n[0], Array(bytes[i..<(i + n.count)]) == n { return i }
            i += 1
        }
        return nil
    }

    private func has(_ prefix: String, at i: Int) -> Bool {
        let p = Array(prefix.utf8)
        return i + p.count <= bytes.count && Array(bytes[i..<(i + p.count)]) == p
    }

    /// Start and end tags with their ranges, skipping comments, CDATA, processing instructions and the doctype.
    private func parse() -> Bool {
        var found: [Element] = []
        var stack: [Int] = []
        var i = 0
        let count = bytes.count
        while i < count {
            guard bytes[i] == UInt8(ascii: "<") else { i += 1; continue }
            if has("<!--", at: i) {
                guard let end = find("-->", from: i + 4) else { return false }
                i = end + 3
            } else if has("<![CDATA[", at: i) {
                guard let end = find("]]>", from: i + 9) else { return false }
                i = end + 3
            } else if has("<?", at: i) {
                guard let end = find("?>", from: i + 2) else { return false }
                i = end + 2
            } else if has("<!", at: i) {
                var (j, depth, quote): (Int, Int, UInt8?) = (i + 2, 0, nil)
                while j < count {
                    let b = bytes[j]
                    if let q = quote { if b == q { quote = nil } }
                    else if b == UInt8(ascii: "\"") || b == UInt8(ascii: "'") { quote = b }
                    else if b == UInt8(ascii: "[") { depth += 1 }
                    else if b == UInt8(ascii: "]") { depth -= 1 }
                    else if b == UInt8(ascii: ">"), depth <= 0 { break }
                    j += 1
                }
                guard j < count else { return false }
                i = j + 1
            } else if has("</", at: i) {
                var j = i + 2
                while j < count, Self.nameByte(bytes[j]) { j += 1 }
                let name = String(decoding: bytes[(i + 2)..<j], as: UTF8.self)
                while j < count, Self.space(bytes[j]) { j += 1 }
                guard j < count, bytes[j] == UInt8(ascii: ">"), let open = stack.popLast(), found[open].name == name else { return false }
                found[open].content = found[open].tag.upperBound..<i
                i = j + 1
            } else {
                var j = i + 1
                while j < count, Self.nameByte(bytes[j]) { j += 1 }
                let name = String(decoding: bytes[(i + 1)..<j], as: UTF8.self)
                guard !name.isEmpty else { return false }
                var attributes: [Attribute] = []
                var empty = false
                while true {
                    while j < count, Self.space(bytes[j]) { j += 1 }
                    guard j < count else { return false }
                    if bytes[j] == UInt8(ascii: ">") { break }
                    if bytes[j] == UInt8(ascii: "/") {
                        guard j + 1 < count, bytes[j + 1] == UInt8(ascii: ">") else { return false }
                        empty = true
                        j += 1
                        break
                    }
                    let start = j
                    while j < count, Self.nameByte(bytes[j]) { j += 1 }
                    let attribute = String(decoding: bytes[start..<j], as: UTF8.self)
                    while j < count, Self.space(bytes[j]) { j += 1 }
                    guard !attribute.isEmpty, j < count, bytes[j] == UInt8(ascii: "=") else { return false }
                    j += 1
                    while j < count, Self.space(bytes[j]) { j += 1 }
                    guard j < count, bytes[j] == UInt8(ascii: "\"") || bytes[j] == UInt8(ascii: "'") else { return false }
                    let quote = bytes[j]
                    let valueStart = j + 1
                    j = valueStart
                    while j < count, bytes[j] != quote { j += 1 }
                    guard j < count else { return false }
                    attributes.append(Attribute(name: attribute, value: valueStart..<j, quote: quote, whole: start..<(j + 1)))
                    j += 1
                }
                var scope = stack.last.map { found[$0].scope } ?? ["xml": "http://www.w3.org/XML/1998/namespace"]
                for attribute in attributes where attribute.name.hasPrefix("xmlns:") {
                    scope[String(attribute.name.dropFirst(6))] = Self.unescaped(bytes[attribute.value])
                }
                found.append(Element(name: name, tag: i..<(j + 1), content: nil, attributes: attributes, scope: scope))
                if !empty { stack.append(found.count - 1) }
                i = j + 1
            }
        }
        guard stack.isEmpty, !found.isEmpty else { return false }
        elements = found
        return true
    }

    /// The five predefined entities and character references, enough for a namespace name.
    private static func unescaped(_ raw: ArraySlice<UInt8>) -> String {
        let text = String(decoding: raw, as: UTF8.self)
        guard text.contains("&") else { return text }
        let wrapped = "<x a=\"\(text.replacingOccurrences(of: "\"", with: "&quot;"))\"/>"
        final class One: NSObject, XMLParserDelegate {
            var value: String?
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
                value = attributes["a"]
            }
        }
        let one = One()
        let parser = XMLParser(data: Data(wrapped.utf8))
        parser.delegate = one
        return parser.parse() ? one.value ?? text : text
    }

    // MARK: Shape

    /// Element names, their attributes (sorted) and text, in document order, as XMLParser reads them: what a serialise
    /// must never change. Nil when the data is not XML.
    public static func shape(_ data: Data) -> [String]? {
        final class Collector: NSObject, XMLParserDelegate {
            var out: [String] = []
            var text = ""
            func flush() {
                if !text.isEmpty { out.append("\"" + text) }
                text = ""
            }
            func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes: [String: String] = [:]) {
                flush()
                out.append("<" + name)
                out += attributes.map { "@\($0.key)=\($0.value)" }.sorted()
            }
            func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
                flush()
                out.append(">")
            }
            func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }
            func parser(_ parser: XMLParser, foundCDATA block: Data) { text += String(decoding: block, as: UTF8.self) }
        }
        let collector = Collector()
        let parser = XMLParser(data: data)
        parser.delegate = collector
        guard parser.parse() else { return nil }
        collector.flush()
        return collector.out
    }
}
