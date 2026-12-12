import Foundation

/// Minimal XML tree built with Foundation's XMLParser.
/// Element names are local names (namespace prefixes like `t:` / `m:` are stripped).
final class EWSNode {
    let name: String
    let attributes: [String: String]
    fileprivate(set) var children: [EWSNode] = []
    fileprivate(set) var text: String = ""

    init(name: String, attributes: [String: String] = [:]) {
        self.name = name
        self.attributes = attributes
    }

    /// Direct child by name.
    func child(_ name: String) -> EWSNode? { children.first { $0.name == name } }

    /// Trimmed text of a direct child.
    func value(_ name: String) -> String? {
        child(name)?.text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// First descendant (depth-first) with this name.
    func first(_ name: String) -> EWSNode? {
        for c in children {
            if c.name == name { return c }
            if let found = c.first(name) { return found }
        }
        return nil
    }

    /// All descendants matching a predicate.
    func all(where predicate: (EWSNode) -> Bool) -> [EWSNode] {
        var result: [EWSNode] = []
        for c in children {
            if predicate(c) { result.append(c) }
            result += c.all(where: predicate)
        }
        return result
    }

    static func parse(_ data: Data) throws -> EWSNode {
        let builder = TreeBuilder()
        let parser = XMLParser(data: data)
        parser.shouldProcessNamespaces = true
        parser.delegate = builder
        guard parser.parse() else {
            throw parser.parserError ?? EWSError.badResponse
        }
        return builder.root
    }
}

private final class TreeBuilder: NSObject, XMLParserDelegate {
    let root = EWSNode(name: "#document")
    private lazy var stack: [EWSNode] = [root]

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let node = EWSNode(name: elementName, attributes: attributeDict)
        stack.last?.children.append(node)
        stack.append(node)
    }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if stack.count > 1 { stack.removeLast() }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) {
        stack.last?.text += string
    }

    func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        stack.last?.text += String(decoding: CDATABlock, as: UTF8.self)
    }
}

extension String {
    var xmlEscaped: String {
        self.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }
}
