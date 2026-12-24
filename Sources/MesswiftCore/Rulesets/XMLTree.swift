import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

public struct XMLElementNode: Sendable, Hashable {
    public let name: String
    public let attributes: [String: String]
    public let text: String
    public let children: [XMLElementNode]

    public init(
        name: String,
        attributes: [String: String] = [:],
        text: String = "",
        children: [XMLElementNode] = []
    ) {
        self.name = name
        self.attributes = attributes
        self.text = text
        self.children = children
    }
}

public enum XMLParseError: Error, CustomStringConvertible, Sendable, Equatable {
    case malformed(String)
    case emptyDocument

    public var description: String {
        switch self {
        case .malformed(let detail):
            return detail
        case .emptyDocument:
            return "XML document has no root element"
        }
    }
}

public enum XMLTreeParser {
    public static func parse(data: Data) throws -> XMLElementNode {
        let parser = XMLParser(data: data)
        parser.shouldResolveExternalEntities = false
        parser.shouldProcessNamespaces = false
        parser.shouldReportNamespacePrefixes = false

        let delegate = XMLTreeDelegate()
        parser.delegate = delegate
        let succeeded = parser.parse()
        return try delegate.finish(succeeded: succeeded, fallbackError: parser.parserError)
    }
}

private struct XMLOpenElement {
    let name: String
    let attributes: [String: String]
    var text: String
    var children: [XMLElementNode]
}

private struct XMLParseState {
    private var stack: [XMLOpenElement] = []
    private var root: XMLElementNode?
    private var errorMessage: String?

    mutating func startElement(name: String, attributes: [String: String]) {
        stack.append(XMLOpenElement(name: name, attributes: attributes, text: "", children: []))
    }

    mutating func appendText(_ chunk: String) {
        guard !stack.isEmpty else { return }
        stack[stack.count - 1].text.append(chunk)
    }

    mutating func endElement() {
        guard let completed = stack.popLast() else { return }
        let node = XMLElementNode(
            name: completed.name,
            attributes: completed.attributes,
            text: completed.text,
            children: completed.children
        )
        if stack.isEmpty {
            root = node
        } else {
            stack[stack.count - 1].children.append(node)
        }
    }

    mutating func recordError(_ error: Error) {
        if errorMessage == nil {
            errorMessage = error.localizedDescription
        }
    }

    func finish(succeeded: Bool, fallbackError: Error?) throws -> XMLElementNode {
        if let message = errorMessage {
            throw XMLParseError.malformed(message)
        }
        if !succeeded {
            let detail = fallbackError?.localizedDescription ?? "Malformed XML"
            throw XMLParseError.malformed(detail)
        }
        guard let root else {
            throw XMLParseError.emptyDocument
        }
        return root
    }
}

private final class XMLTreeDelegate: NSObject, XMLParserDelegate {
    private var state = XMLParseState()

    func parser(
        _ _: XMLParser,
        didStartElement elementName: String,
        namespaceURI _: String?,
        qualifiedName _: String?,
        attributes attributeDict: [String: String]
    ) {
        state.startElement(name: elementName, attributes: attributeDict)
    }

    func parser(_ _: XMLParser, foundCharacters string: String) {
        state.appendText(string)
    }

    func parser(_ _: XMLParser, foundCDATA cdataBlock: Data) {
        if let text = String(data: cdataBlock, encoding: .utf8) {
            state.appendText(text)
        }
    }

    func parser(
        _ _: XMLParser,
        didEndElement _: String,
        namespaceURI _: String?,
        qualifiedName _: String?
    ) {
        state.endElement()
    }

    func parser(_ _: XMLParser, parseErrorOccurred parseError: Error) {
        state.recordError(parseError)
    }

    func parser(_ _: XMLParser, validationErrorOccurred validationError: Error) {
        state.recordError(validationError)
    }

    func finish(succeeded: Bool, fallbackError: Error?) throws -> XMLElementNode {
        try state.finish(succeeded: succeeded, fallbackError: fallbackError)
    }
}
