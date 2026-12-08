import CoreGraphics
import Foundation
import PDFKit
import Vision

enum PurchasePDFError: LocalizedError {
    case invalidPDF
    case noReadableText
    case noValidRowsFound

    var errorDescription: String? {
        switch self {
        case .invalidPDF:
            return "The selected file is not a valid PDF document."
        case .noReadableText:
            return "Could not extract any text from the selected PDF."
        case .noValidRowsFound:
            return "No valid stock rows were found in the PDF. Expected a 'Stock Details' report with 'Lottery : ...' sections."
        }
    }
}

/// Parses "Stock Details For The Period ..." PDF reports (both vector-text and scanned image PDFs) into `[StockItem]`.
struct PurchasePDFParser {
    private struct SectionHeader {
        let itemCode: String
        let drawName: String
        let drawNo: String
        let drawDate: String
        let drawTime: DrawTime
        let seriesCountFromCode: Int?
    }

    static func parse(data: Data) throws -> [StockItem] {
        guard let document = PDFDocument(data: data), document.pageCount > 0 else {
            throw PurchasePDFError.invalidPDF
        }

        var rawLinesAll: [String] = []
        var visualLinesAll: [String] = []
        var pagesMissingText: [PDFPage] = []

        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            if let pageString = page.string,
               !pageString.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                rawLinesAll.append(contentsOf: splitRawTextLines(pageString))
                let visual = reconstructVisualLines(from: page, rawText: pageString)
                visualLinesAll.append(contentsOf: visual.isEmpty ? splitRawTextLines(pageString) : visual)
            } else {
                pagesMissingText.append(page)
            }
        }

        let expectedGrandTotal = extractGrandTotal(from: rawLinesAll + visualLinesAll)

        // Compare both raw PDF string lines and visual Y/X geometry lines so any OS-specific
        // PDFKit bounds quirk cannot drop rows when raw text already contains them cleanly.
        let rawParsed = try? parseLines(rawLinesAll)
        let visualParsed = try? parseLines(visualLinesAll)

        if let bestTextResult = chooseBestResult(
            candidates: [rawParsed, visualParsed].compactMap { $0 },
            expectedGrandTotal: expectedGrandTotal
        ) {
            let textQty = bestTextResult.reduce(0) { $0 + $1.totalQty }
            // Only invoke heavier Vision OCR fallback if neither text strategy matched an explicit Grand Total
            if pagesMissingText.isEmpty && (expectedGrandTotal == nil || textQty == expectedGrandTotal) {
                return bestTextResult
            }

            // If some pages had no embedded text or totals mismatched, also try Vision OCR across pages
            var visionLines: [String] = []
            for pageIndex in 0..<document.pageCount {
                guard let page = document.page(at: pageIndex) else { continue }
                visionLines.append(contentsOf: recognizeLinesWithVision(from: page))
            }
            let visionParsed = try? parseLines(visionLines)
            let combinedCandidates = [rawParsed, visualParsed, visionParsed].compactMap { $0 }
            if let winner = chooseBestResult(candidates: combinedCandidates, expectedGrandTotal: expectedGrandTotal) {
                return winner
            }
            return bestTextResult
        }

        // Scanned / image-only PDF fallback
        var ocrLines: [String] = []
        for pageIndex in 0..<document.pageCount {
            guard let page = document.page(at: pageIndex) else { continue }
            ocrLines.append(contentsOf: recognizeLinesWithVision(from: page))
        }

        guard ocrLines.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else {
            throw PurchasePDFError.noReadableText
        }

        return try parseLines(ocrLines)
    }

    /// Parses pre-extracted text (useful for unit tests and plain-text diagnostics).
    static func parseText(_ text: String) throws -> [StockItem] {
        let lines = splitRawTextLines(text)
        guard !lines.isEmpty else {
            throw PurchasePDFError.noReadableText
        }
        return try parseLines(lines)
    }

    private static func chooseBestResult(candidates: [[StockItem]], expectedGrandTotal: Int?) -> [StockItem]? {
        guard !candidates.isEmpty else { return nil }
        if let expectedGrandTotal {
            if let exact = candidates.first(where: { $0.reduce(0) { $0 + $1.totalQty } == expectedGrandTotal }) {
                return exact
            }
        }
        return candidates.max { a, b in
            let qtyA = a.reduce(0) { $0 + $1.totalQty }
            let qtyB = b.reduce(0) { $0 + $1.totalQty }
            if qtyA != qtyB { return qtyA < qtyB }
            return a.count < b.count
        }
    }

    private static func extractGrandTotal(from lines: [String]) -> Int? {
        let pattern = #"Grand\s*Total[.\s:]*([0-9,]+)"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]) else {
            return nil
        }
        for line in lines.reversed() {
            let ns = line as NSString
            if let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: ns.length)) {
                let raw = ns.substring(with: match.range(at: 1)).replacingOccurrences(of: ",", with: "")
                if let val = Int(raw), val > 0 {
                    return val
                }
            }
        }
        return nil
    }

    /// Splits raw PDF text into logical lines, isolating any `Lottery :` / `Grand Total` headers
    /// that PDF generators occasionally concatenate onto the same stream line as table column headers.
    private static func splitRawTextLines(_ text: String) -> [String] {
        var prepared = text
            .replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")

        if let lotteryRegex = try? NSRegularExpression(pattern: #"(?<!\n)(Lotter[ywv]\s*:)"#, options: [.caseInsensitive]) {
            prepared = lotteryRegex.stringByReplacingMatches(
                in: prepared,
                range: NSRange(location: 0, length: (prepared as NSString).length),
                withTemplate: "\n$1"
            )
        }
        if let grandRegex = try? NSRegularExpression(pattern: #"(?<!\n)(Grand\s*Total\b)"#, options: [.caseInsensitive]) {
            prepared = grandRegex.stringByReplacingMatches(
                in: prepared,
                range: NSRange(location: 0, length: (prepared as NSString).length),
                withTemplate: "\n$1"
            )
        }

        return prepared
            .components(separatedBy: "\n")
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    static func parseLines(_ rawLines: [String]) throws -> [StockItem] {
        let expandedLines = rawLines.flatMap { splitRawTextLines($0) }
        var items: [StockItem] = []
        var currentSection: SectionHeader? = nil
        var fallbackPeriodDate = ""
        var runningLineNo = 0

        for rawLine in expandedLines {
            let line = normalizeSpaces(rawLine)
            guard !line.isEmpty else { continue }

            if let periodDate = parsePeriodDate(from: line) {
                fallbackPeriodDate = periodDate
                continue
            }

            if let header = parseSectionHeader(line, fallbackDate: fallbackPeriodDate) {
                currentSection = header
                continue
            }

            if isNonDataLine(line) {
                continue
            }

            guard let section = currentSection else { continue }
            let tuples = extractRowTuples(from: line, expectedSeriesCount: section.seriesCountFromCode)
            guard !tuples.isEmpty else { continue }

            for tuple in tuples {
                runningLineNo += 1
                let fromVal = min(tuple.fromParsed.value, tuple.toParsed.value)
                let toVal = max(tuple.fromParsed.value, tuple.toParsed.value)
                let width = max(tuple.fromParsed.width, tuple.toParsed.width)
                let uniqueCount = max(1, toVal - fromVal + 1)

                let inferredSeries: Int
                if tuple.qty > 0 && tuple.qty % uniqueCount == 0 {
                    inferredSeries = max(1, tuple.qty / uniqueCount)
                } else {
                    inferredSeries = max(1, section.seriesCountFromCode ?? 1)
                }

                let scheme = section.drawName.isEmpty
                    ? section.itemCode
                    : "\(section.itemCode) \(section.drawName)"

                items.append(
                    StockItem(
                        invoiceNo: "PDF",
                        lineNo: runningLineNo,
                        purchaseDate: section.drawDate,
                        schemeCode: scheme,
                        drawCode: section.itemCode,
                        drawDate: section.drawDate,
                        drawNo: section.drawNo,
                        groupCode: tuple.groupCode,
                        seriesNumbers: "",
                        seriesLetters: "",
                        fromNumber: fromVal,
                        toNumber: toVal,
                        numberWidth: width,
                        totalQty: tuple.qty,
                        seriesCount: inferredSeries,
                        rate: 0,
                        amount: 0,
                        drawTime: section.drawTime
                    )
                )
            }
        }

        guard !items.isEmpty else {
            throw PurchasePDFError.noValidRowsFound
        }

        return items
    }

    // MARK: - PDF Geometry & Vision OCR Extraction

    /// Reconstructs visual top-to-bottom, left-to-right text lines from PDFPage character bounds so
    /// headers/columns laid out out-of-order in the PDF content stream are read in natural order.
    private static func reconstructVisualLines(from page: PDFPage, rawText: String) -> [String] {
        struct PlacedChar {
            let char: String
            let rect: CGRect
            let hadLeadingSpace: Bool
        }

        let nsText = rawText as NSString
        guard nsText.length > 0 else { return [] }

        var charsWithBounds: [PlacedChar] = []
        var nonWhitespaceCount = 0
        var pendingSpace = false

        for idx in 0..<nsText.length {
            let codeUnit = nsText.character(at: idx)
            guard let scalar = UnicodeScalar(codeUnit) else { continue }
            if CharacterSet.whitespacesAndNewlines.contains(scalar) {
                pendingSpace = true
                continue
            }
            nonWhitespaceCount += 1

            let bounds = page.characterBounds(at: idx)
            if (bounds.width > 0 || bounds.height > 0), bounds.origin.x.isFinite, bounds.origin.y.isFinite {
                charsWithBounds.append(PlacedChar(char: String(scalar), rect: bounds, hadLeadingSpace: pendingSpace))
            }
            pendingSpace = false
        }

        // Only use visual reconstruction if the page provided reliable character geometry.
        guard nonWhitespaceCount > 0,
              Double(charsWithBounds.count) / Double(nonWhitespaceCount) >= 0.5 else {
            return []
        }

        // Group into rows by midY (PDF coordinates increase upward -> sort descending by midY).
        let sortedByY = charsWithBounds.sorted { $0.rect.midY > $1.rect.midY }
        var rows: [(anchorY: CGFloat, chars: [PlacedChar])] = []
        let rowTolerance: CGFloat = 4.0

        for item in sortedByY {
            if let lastIdx = rows.indices.last,
               abs(rows[lastIdx].anchorY - item.rect.midY) <= rowTolerance {
                rows[lastIdx].chars.append(item)
            } else {
                rows.append((anchorY: item.rect.midY, chars: [item]))
            }
        }

        var outputLines: [String] = []
        for row in rows {
            let sortedChars = row.chars.sorted { $0.rect.minX < $1.rect.minX }
            var line = ""
            var previousRect: CGRect?

            for item in sortedChars {
                if let prev = previousRect {
                    let gap = item.rect.minX - prev.maxX
                    let charWidth = max(3.0, min(prev.width, item.rect.width))
                    if gap > charWidth * 0.20 || (item.hadLeadingSpace && gap > 0.5) {
                        line.append(" ")
                    }
                }
                line.append(item.char)
                previousRect = item.rect
            }

            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                outputLines.append(trimmed)
            }
        }

        return outputLines
    }

    private static func recognizeLinesWithVision(from page: PDFPage) -> [String] {
        let bounds = page.bounds(for: .mediaBox)
        let scale: CGFloat = 3.5
        let pixelWidth = max(1, Int(bounds.width * scale))
        let pixelHeight = max(1, Int(bounds.height * scale))

        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: pixelWidth,
            height: pixelHeight,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else {
            return []
        }

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: pixelWidth, height: pixelHeight))
        ctx.scaleBy(x: scale, y: scale)
        ctx.translateBy(x: -bounds.origin.x, y: -bounds.origin.y)
        page.draw(with: .mediaBox, to: ctx)

        guard let cgImage = ctx.makeImage() else { return [] }

        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.usesLanguageCorrection = false
        request.recognitionLanguages = ["en-US"]

        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        do {
            try handler.perform([request])
        } catch {
            return []
        }

        let observations = request.results ?? []
        struct ObsBox {
            let text: String
            let box: CGRect
        }

        var boxes: [ObsBox] = []
        for obs in observations {
            guard let top = obs.topCandidates(1).first else { continue }
            let trimmed = top.string.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                boxes.append(ObsBox(text: trimmed, box: obs.boundingBox))
            }
        }

        // Vision boundingBox uses normalized [0, 1] bottom-left origin -> higher midY = higher on page.
        boxes.sort { $0.box.midY > $1.box.midY }
        var rows: [(anchorY: CGFloat, items: [ObsBox])] = []
        for item in boxes {
            if let lastIdx = rows.indices.last,
               abs(rows[lastIdx].anchorY - item.box.midY) <= 0.012 {
                rows[lastIdx].items.append(item)
            } else {
                rows.append((anchorY: item.box.midY, items: [item]))
            }
        }

        return rows.map { row in
            row.items
                .sorted { $0.box.minX < $1.box.minX }
                .map(\.text)
                .joined(separator: " ")
        }
    }

    // MARK: - Section Header & Row Parsing

    private static func normalizeOCRItemCode(_ raw: String) -> String {
        let upper = raw.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard upper.count >= 2 else { return upper }
        let prefix = String(upper.prefix(1))
        let fixedSuffix = String(upper.dropFirst())
            .replacingOccurrences(of: "O", with: "0")
            .replacingOccurrences(of: "I", with: "1")
            .replacingOccurrences(of: "L", with: "1")
        if prefix == "M" || prefix == "E" || prefix == "D" || prefix == "O" {
            // Vision sometimes reads "M30" as "MO" or "D30" as "DO" if '3' merged
            if fixedSuffix == "0" { return "\(prefix)30" }
            return "\(prefix)\(fixedSuffix)"
        }
        return upper
    }

    private static func parseSectionHeader(_ line: String, fallbackDate: String) -> SectionHeader? {
        let lower = line.lowercased()
        guard lower.contains("lottery") || lower.contains("lotterw") || lower.contains("lotterv") else {
            return nil
        }

        let pattern = #"^\s*Lotter[ywv]\s*:\s*([A-Za-z0-9]+)\s*(.*?)\bDraw\s*N[o0]\s*:\s*([A-Za-z0-9-]+)\s*-\s*Draw\s*Dat[ec]\s*[:-]+\s*(\d{1,2}[./-]\d{1,2}[./-]\d{2,4})"#
        if let regex = try? NSRegularExpression(pattern: pattern, options: [.caseInsensitive]),
           let match = regex.firstMatch(in: line, range: NSRange(location: 0, length: (line as NSString).length)) {
            let ns = line as NSString
            let itemCode = normalizeOCRItemCode(ns.substring(with: match.range(at: 1)))
            let rawName = ns.substring(with: match.range(at: 2))
                .trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-")))
                .uppercased()
            let drawNo = ns.substring(with: match.range(at: 3)).trimmingCharacters(in: .whitespacesAndNewlines)
            let rawDate = ns.substring(with: match.range(at: 4))
            let drawDate = normalizePDFDate(rawDate)

            let parsedType = TypeMappingConfig.default.parseTypeCode(itemCode)
            let drawTime = parsedType?.drawTime ?? inferDrawTime(fromTypeCode: itemCode)

            return SectionHeader(
                itemCode: itemCode,
                drawName: rawName,
                drawNo: drawNo,
                drawDate: drawDate.isEmpty ? fallbackDate : drawDate,
                drawTime: drawTime,
                seriesCountFromCode: parsedType?.seriesCount
            )
        }

        // Looser fallback if "Draw No" or "Draw Date" formatting varies slightly
        guard let colonRange = line.range(of: ":") else { return nil }
        let afterColon = line[colonRange.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
        let tokens = afterColon.components(separatedBy: .whitespaces).filter { !$0.isEmpty }
        guard let rawCode = tokens.first, !rawCode.isEmpty else { return nil }
        let itemCode = normalizeOCRItemCode(rawCode)

        let extractedDate = extractFirstDate(in: line) ?? fallbackDate
        let parsedType = TypeMappingConfig.default.parseTypeCode(itemCode)
        let drawTime = parsedType?.drawTime ?? inferDrawTime(fromTypeCode: itemCode)

        return SectionHeader(
            itemCode: itemCode,
            drawName: "",
            drawNo: "",
            drawDate: extractedDate,
            drawTime: drawTime,
            seriesCountFromCode: parsedType?.seriesCount
        )
    }

    private struct RowTuple {
        let groupCode: String
        let fromParsed: (value: Int, width: Int)
        let toParsed: (value: Int, width: Int)
        let qty: Int
    }

    /// Extracts 1, 2, 3, or more `(Grp From To Qty)` tuples on a single line, even if
    /// adjacent table cells touch without whitespace (e.g., `"25072G"` -> `qty=250`, next group `"72G"`).
    private static func extractRowTuples(from line: String, expectedSeriesCount: Int?) -> [RowTuple] {
        var queue = line
            .replacingOccurrences(of: ",", with: "")
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }

        var tuples: [RowTuple] = []

        while queue.count >= 4 {
            let groupCandidate = queue[0].uppercased()
            let fromToken = queue[1]
            let toToken = queue[2]
            guard isValidGroupCode(groupCandidate),
                  isPureTicketDigits(fromToken),
                  isPureTicketDigits(toToken),
                  let fromParsed = TicketNumberFormatter.parse(fromToken),
                  let toParsed = TicketNumberFormatter.parse(toToken),
                  fromParsed.value <= toParsed.value else {
                queue.removeFirst()
                continue
            }

            let rawQtyToken = queue[3].uppercased()
            let uniqueCount = max(1, abs(toParsed.value - fromParsed.value) + 1)

            if let qty = Int(rawQtyToken), qty > 0 {
                tuples.append(
                    RowTuple(
                        groupCode: groupCandidate,
                        fromParsed: fromParsed,
                        toParsed: toParsed,
                        qty: qty
                    )
                )
                queue.removeFirst(4)
                continue
            }

            // Handle glued `qty` + `nextGroup`, e.g. "25072G" -> qty "250" + group "72G"
            if let series = expectedSeriesCount, series > 0 {
                let expectedQtyStr = String(uniqueCount * series)
                if rawQtyToken.hasPrefix(expectedQtyStr),
                   rawQtyToken.count > expectedQtyStr.count {
                    let remainder = String(rawQtyToken.dropFirst(expectedQtyStr.count))
                    if isValidGroupCode(remainder), let qty = Int(expectedQtyStr) {
                        tuples.append(
                            RowTuple(
                                groupCode: groupCandidate,
                                fromParsed: fromParsed,
                                toParsed: toParsed,
                                qty: qty
                            )
                        )
                        queue.removeFirst(4)
                        queue.insert(remainder, at: 0)
                        continue
                    }
                }
            }

            // Cannot parse tuple starting at queue[0]; advance by one token.
            queue.removeFirst()
        }

        return tuples
    }

    private static func isPureTicketDigits(_ token: String) -> Bool {
        (4...6).contains(token.count) && token.allSatisfy(\.isNumber)
    }

    private static func isValidGroupCode(_ token: String) -> Bool {
        let upper = token.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        guard upper.count >= 2 && upper.count <= 5 else { return false }
        let hasDigit = upper.contains(where: \.isNumber)
        let hasLetter = upper.contains(where: \.isLetter)
        let allAlnum = upper.allSatisfy { $0.isNumber || $0.isLetter }
        return hasDigit && hasLetter && allAlnum
    }

    private static func isNonDataLine(_ line: String) -> Bool {
        let lower = line.lowercased().trimmingCharacters(in: .whitespacesAndNewlines)
        return lower.hasPrefix("total ") ||
            lower == "total" ||
            lower.hasPrefix("grand total") ||
            lower.hasPrefix("grp ") ||
            lower.hasPrefix("stock details ") ||
            lower.hasPrefix("page ")
    }

    private static func parsePeriodDate(from line: String) -> String? {
        guard line.lowercased().contains("stock details") else { return nil }
        return extractFirstDate(in: line)
    }

    private static func extractFirstDate(in text: String) -> String? {
        let pattern = #"\b\d{1,2}[./-]\d{1,2}[./-]\d{2,4}\b"#
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let match = regex.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) else {
            return nil
        }
        let raw = (text as NSString).substring(with: match.range)
        return normalizePDFDate(raw)
    }

    static func normalizePDFDate(_ raw: String) -> String {
        let normalized = PurchaseCSVParser.normalizeDate(raw)
        let parts = normalized.components(separatedBy: "/")
        guard parts.count == 3 else { return normalized }
        let day = parts[0].count == 1 ? "0" + parts[0] : parts[0]
        let month = parts[1].count == 1 ? "0" + parts[1] : parts[1]
        let year = parts[2].count == 2 ? "20" + parts[2] : parts[2]
        return "\(day)/\(month)/\(year)"
    }

    private static func inferDrawTime(fromTypeCode code: String) -> DrawTime {
        guard let first = code.uppercased().first else { return .other }
        return DrawTime(rawValue: String(first)) ?? .other
    }

    private static func normalizeSpaces(_ text: String) -> String {
        text
            .replacingOccurrences(of: "\u{00A0}", with: " ")
            .components(separatedBy: .whitespaces)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}
