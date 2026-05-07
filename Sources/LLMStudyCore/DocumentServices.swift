import Foundation
import PDFKit

#if canImport(ZIPFoundation)
import ZIPFoundation
#endif

enum DocumentExtractionError: Error, LocalizedError {
    case unsupportedType
    case emptyPDF
    case missingZIPFoundation
    case invalidPPTX

    var errorDescription: String? {
        switch self {
        case .unsupportedType:
            return "Unsupported document type."
        case .emptyPDF:
            return "No extractable text was found in the PDF."
        case .missingZIPFoundation:
            return "PPTX extraction needs ZIPFoundation in this project."
        case .invalidPPTX:
            return "The PPTX file could not be parsed."
        }
    }
}

enum DocumentExtractor {
    static func extractText(from url: URL) throws -> String {
        switch url.pathExtension.lowercased() {
        case "pdf":
            return try extractPDFText(from: url)
        case "pptx":
            return try extractPPTXText(from: url)
        default:
            throw DocumentExtractionError.unsupportedType
        }
    }

    static func extractPDFText(from url: URL) throws -> String {
        guard let document = PDFDocument(url: url) else {
            throw DocumentExtractionError.emptyPDF
        }
        var pages: [String] = []
        for index in 0..<document.pageCount {
            let text = document.page(at: index)?.string?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            pages.append("=== Page \(index + 1) ===\n" + (text.isEmpty ? "[No text extracted]" : text))
        }
        let merged = pages.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)
        guard !merged.isEmpty else {
            throw DocumentExtractionError.emptyPDF
        }
        return merged
    }

    static func extractPPTXText(from url: URL) throws -> String {
        #if canImport(ZIPFoundation)
        let archive: Archive
        do {
            archive = try Archive(url: url, accessMode: .read)
        } catch {
            throw DocumentExtractionError.invalidPPTX
        }

        let slideEntries = archive
            .filter { $0.path.hasPrefix("ppt/slides/slide") && $0.path.hasSuffix(".xml") }
            .sorted { left, right in
                slideIndex(for: left.path) < slideIndex(for: right.path)
            }

        guard !slideEntries.isEmpty else {
            throw DocumentExtractionError.invalidPPTX
        }

        var blocks: [String] = []
        for entry in slideEntries {
            let index = slideIndex(for: entry.path)
            guard let xml = extractArchiveEntry(entry, archive: archive) else { continue }
            let lines = extractTextRuns(fromXML: xml)
            let block = [
                "=== Slide \(index) ===",
                lines.isEmpty ? "[No visible slide text extracted]" : lines.joined(separator: "\n")
            ]
            blocks.append(block.joined(separator: "\n"))
        }
        return blocks.joined(separator: "\n\n")
        #else
        throw DocumentExtractionError.missingZIPFoundation
        #endif
    }

    #if canImport(ZIPFoundation)
    private static func extractArchiveEntry(_ entry: Entry, archive: Archive) -> String? {
        var data = Data()
        _ = try? archive.extract(entry) { chunk in
            data.append(chunk)
        }
        return String(data: data, encoding: .utf8)
    }
    #endif

    private static func slideIndex(for path: String) -> Int {
        let digits = path.compactMap { $0.isNumber ? String($0) : nil }.joined()
        return Int(digits) ?? 0
    }

    private static func extractTextRuns(fromXML xml: String) -> [String] {
        let pattern = #"<a:t>(.*?)</a:t>"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.dotMatchesLineSeparators]) else {
            return []
        }
        let range = NSRange(xml.startIndex..<xml.endIndex, in: xml)
        return regex.matches(in: xml, options: [], range: range).compactMap { match in
            guard let innerRange = Range(match.range(at: 1), in: xml) else {
                return nil
            }
            return decodeXML(String(xml[innerRange])).trimmingCharacters(in: .whitespacesAndNewlines)
        }
        .filter { !$0.isEmpty }
    }

    private static func decodeXML(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&amp;", with: "&")
            .replacingOccurrences(of: "&lt;", with: "<")
            .replacingOccurrences(of: "&gt;", with: ">")
            .replacingOccurrences(of: "&quot;", with: "\"")
            .replacingOccurrences(of: "&apos;", with: "'")
    }
}
