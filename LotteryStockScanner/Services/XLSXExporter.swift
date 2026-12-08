import Foundation
import zlib

enum ExportError: LocalizedError {
    case compressionFailed
    case writeFailed(String)

    var errorDescription: String? {
        switch self {
        case .compressionFailed:
            return "Failed to compress Excel workbook archive."
        case .writeFailed(let detail):
            return "Failed to write export file: \(detail)"
        }
    }
}

struct XLSXExporter {

    /// Exports all Seller Codes (plus Summary sheet) to a native `.xlsx` file at `destinationURL`.
    static func exportWorkbook(
        sellerCodes: [SellerCode],
        destinationURL: URL
    ) throws {
        var usedSheetNames: Set<String> = ["Summary"]
        var sheetEntries: [(code: SellerCode, sheetName: String, lastDataRow: Int)] = []

        for code in sellerCodes {
            let sheetName = uniqueSanitizedSheetName(code.code, used: &usedSheetNames)
            let lastRow = computeLastDataRow(for: code.entries)
            sheetEntries.append((code, sheetName, lastRow))
        }

        var zipFiles: [(path: String, data: Data)] = []

        // 1. [Content_Types].xml
        zipFiles.append(("[Content_Types].xml", Data(buildContentTypesXML(sheetCount: 1 + sheetEntries.count).utf8)))

        // 2. _rels/.rels
        zipFiles.append(("_rels/.rels", Data(buildRootRelsXML().utf8)))

        // 3. xl/workbook.xml
        let allSheetNames = ["Summary"] + sheetEntries.map { $0.sheetName }
        zipFiles.append(("xl/workbook.xml", Data(buildWorkbookXML(sheetNames: allSheetNames).utf8)))

        // 4. xl/_rels/workbook.xml.rels
        zipFiles.append(("xl/_rels/workbook.xml.rels", Data(buildWorkbookRelsXML(sheetCount: allSheetNames.count).utf8)))

        // 5. xl/styles.xml
        zipFiles.append(("xl/styles.xml", Data(buildStylesXML().utf8)))

        // 6. xl/worksheets/sheet1.xml (Summary)
        zipFiles.append(("xl/worksheets/sheet1.xml", Data(buildSummarySheetXML(sheetEntries: sheetEntries).utf8)))

        // 7. xl/worksheets/sheet2..N.xml (Per-Code Worksheets)
        for (idx, item) in sheetEntries.enumerated() {
            let xml = buildCodeSheetXML(code: item.code)
            zipFiles.append(("xl/worksheets/sheet\(idx + 2).xml", Data(xml.utf8)))
        }

        let zipData = try ZipArchiveBuilder.buildZip(entries: zipFiles)
        do {
            try zipData.write(to: destinationURL, options: .atomic)
        } catch {
            throw ExportError.writeFailed(error.localizedDescription)
        }
    }

    /// Exports the combined multi-section CSV format matching the user's template.
    static func exportCombinedCSV(sellerCodes: [SellerCode]) -> String {
        var lines: [String] = []
        lines.append("Seller Code,Stockist Name,Lines,Unique Nos.,Qty")
        var grandLines = 0
        var grandUnique = 0
        var grandQty = 0

        for code in sellerCodes {
            lines.append("\(csvEscape(code.code)),\(csvEscape(code.displayTitle)),\(code.lineCount),\(code.uniqueNosCount),\(code.totalQty)")
            grandLines += code.lineCount
            grandUnique += code.uniqueNosCount
            grandQty += code.totalQty
        }
        lines.append(",,,,")
        lines.append("Total,,\(grandLines),\(grandUnique),\(grandQty)")

        for code in sellerCodes {
            lines.append("Type,Group,From,To,Qty")
            let sorted = sortedEntries(code.entries)
            var previousType: String?
            for entry in sorted {
                if let prev = previousType, prev != entry.typeCode {
                    lines.append(",,,,")
                }
                lines.append("\(csvEscape(entry.typeCode)),\(csvEscape(entry.groupCode)),\(entry.fromFormatted),\(entry.toFormatted),\(entry.totalQty)")
                previousType = entry.typeCode
            }
            if !sorted.isEmpty {
                lines.append(",,,,")
            }
            lines.append("Total,,,,\(code.totalQty)")
        }

        return lines.joined(separator: "\n") + "\n"
    }

    // MARK: - Helpers

    static func sortedEntries(_ entries: [TicketEntry]) -> [TicketEntry] {
        entries.sorted { a, b in
            let rankA = TypeMappingConfig.typeSortRank(a.typeCode)
            let rankB = TypeMappingConfig.typeSortRank(b.typeCode)
            if rankA != rankB { return rankA < rankB }
            if a.groupCode != b.groupCode { return a.groupCode < b.groupCode }
            return a.actualStart < b.actualStart
        }
    }

    private static func computeLastDataRow(for entries: [TicketEntry]) -> Int {
        let sorted = sortedEntries(entries)
        guard !sorted.isEmpty else { return 1 }
        var row = 1 // header
        var prevType: String?
        for entry in sorted {
            if let prev = prevType, prev != entry.typeCode {
                row += 1 // blank separator row
            }
            row += 1
            prevType = entry.typeCode
        }
        return row
    }

    static func uniqueSanitizedSheetName(_ raw: String, used: inout Set<String>) -> String {
        let invalid = CharacterSet(charactersIn: "\\/?*[]:")
        let cleaned = raw
            .components(separatedBy: invalid)
            .joined(separator: "_")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let base = String((cleaned.isEmpty ? "Code" : cleaned).prefix(31))

        if !used.contains(base) {
            used.insert(base)
            return base
        }

        var suffix = 2
        while true {
            let tag = "_\(suffix)"
            let candidate = String(base.prefix(max(1, 31 - tag.count))) + tag
            if !used.contains(candidate) {
                used.insert(candidate)
                return candidate
            }
            suffix += 1
        }
    }

    private static func csvEscape(_ value: String) -> String {
        if value.contains(",") || value.contains("\"") || value.contains("\n") {
            return "\"\(value.replacingOccurrences(of: "\"", with: "\"\""))\""
        }
        return value
    }

    private static func xmlEscape(_ value: String) -> String {
        value
            .replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "'", with: "&apos;")
    }

    private static func sheetFormulaRef(_ sheetName: String) -> String {
        "'\(sheetName.replacingOccurrences(of: "'", with: "''"))'"
    }

    // MARK: - OOXML Builders

    private static func buildContentTypesXML(sheetCount: Int) -> String {
        var overrides = """
          <Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>
          <Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>
        """
        for i in 1...sheetCount {
            overrides += "\n  <Override PartName=\"/xl/worksheets/sheet\(i).xml\" ContentType=\"application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml\"/>"
        }
        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">
          <Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>
          <Default Extension="xml" ContentType="application/xml"/>
        \(overrides)
        </Types>
        """
    }

    private static func buildRootRelsXML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
          <Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="xl/workbook.xml"/>
        </Relationships>
        """
    }

    private static func buildWorkbookXML(sheetNames: [String]) -> String {
        let sheetsXML = sheetNames.enumerated().map { idx, name in
            "    <sheet name=\"\(xmlEscape(name))\" sheetId=\"\(idx + 1)\" r:id=\"rId\(idx + 1)\"/>"
        }.joined(separator: "\n")

        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <workbook xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main"
                  xmlns:r="http://schemas.openxmlformats.org/officeDocument/2006/relationships">
          <sheets>
        \(sheetsXML)
          </sheets>
        </workbook>
        """
    }

    private static func buildWorkbookRelsXML(sheetCount: Int) -> String {
        var rels: [String] = []
        for i in 1...sheetCount {
            rels.append("  <Relationship Id=\"rId\(i)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/worksheet\" Target=\"worksheets/sheet\(i).xml\"/>")
        }
        rels.append("  <Relationship Id=\"rId\(sheetCount + 1)\" Type=\"http://schemas.openxmlformats.org/officeDocument/2006/relationships/styles\" Target=\"styles.xml\"/>")

        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">
        \(rels.joined(separator: "\n"))
        </Relationships>
        """
    }

    private static func buildStylesXML() -> String {
        """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <styleSheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <numFmts count="3">
            <numFmt numFmtId="164" formatCode="00000"/>
            <numFmt numFmtId="165" formatCode="#,##0"/>
            <numFmt numFmtId="166" formatCode="000000"/>
          </numFmts>
          <fonts count="3">
            <font><sz val="11"/><color rgb="FF111827"/><name val="Calibri"/></font>
            <font><b/><sz val="11"/><color rgb="FFFFFFFF"/><name val="Calibri"/></font>
            <font><b/><sz val="11"/><color rgb="FF111827"/><name val="Calibri"/></font>
          </fonts>
          <fills count="4">
            <fill><patternFill patternType="none"/></fill>
            <fill><patternFill patternType="gray125"/></fill>
            <fill><patternFill patternType="solid"><fgColor rgb="FF0F6F7D"/></patternFill></fill>
            <fill><patternFill patternType="solid"><fgColor rgb="FFE6F4F6"/></patternFill></fill>
          </fills>
          <borders count="2">
            <border><left/><right/><top/><bottom/><diagonal/></border>
            <border>
              <left style="thin"><color rgb="FFD1D5DB"/></left>
              <right style="thin"><color rgb="FFD1D5DB"/></right>
              <top style="thin"><color rgb="FFD1D5DB"/></top>
              <bottom style="thin"><color rgb="FFD1D5DB"/></bottom>
            </border>
          </borders>
          <cellStyleXfs count="1">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>
          </cellStyleXfs>
          <cellXfs count="8">
            <xf numFmtId="0" fontId="0" fillId="0" borderId="0" xfId="0"/>
            <xf numFmtId="0" fontId="1" fillId="2" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1"/>
            <xf numFmtId="0" fontId="0" fillId="0" borderId="1" xfId="0" applyBorder="1"/>
            <xf numFmtId="165" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1"/>
            <xf numFmtId="164" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1"/>
            <xf numFmtId="166" fontId="0" fillId="0" borderId="1" xfId="0" applyNumberFormat="1" applyBorder="1"/>
            <xf numFmtId="0" fontId="2" fillId="3" borderId="1" xfId="0" applyFont="1" applyFill="1" applyBorder="1"/>
            <xf numFmtId="165" fontId="2" fillId="3" borderId="1" xfId="0" applyNumberFormat="1" applyFont="1" applyFill="1" applyBorder="1"/>
          </cellXfs>
        </styleSheet>
        """
    }

    private static func buildSummarySheetXML(sheetEntries: [(code: SellerCode, sheetName: String, lastDataRow: Int)]) -> String {
        var rowsXML: [String] = []
        rowsXML.append(rowXML(1, cells: [
            inlineStrCell("A1", value: "Seller Code", style: 1),
            inlineStrCell("B1", value: "Stockist Name", style: 1),
            inlineStrCell("C1", value: "Lines", style: 1),
            inlineStrCell("D1", value: "Unique Nos.", style: 1),
            inlineStrCell("E1", value: "Qty", style: 1)
        ]))

        var rowNum = 2
        var totalLines = 0
        var totalUnique = 0
        var totalQty = 0

        for item in sheetEntries {
            let code = item.code
            let ref = sheetFormulaRef(item.sheetName)
            let lastRow = max(2, item.lastDataRow)
            let linesCell: String
            let qtyCell: String

            if code.entries.isEmpty {
                linesCell = numberCell("C\(rowNum)", value: 0, style: 3)
                qtyCell = numberCell("E\(rowNum)", value: 0, style: 3)
            } else {
                linesCell = formulaCell("C\(rowNum)", formula: "COUNT(\(ref)!C2:C\(lastRow))", cached: Double(code.lineCount), style: 3)
                qtyCell = formulaCell("E\(rowNum)", formula: "SUM(\(ref)!E2:E\(lastRow))", cached: Double(code.totalQty), style: 3)
            }

            rowsXML.append(rowXML(rowNum, cells: [
                inlineStrCell("A\(rowNum)", value: code.code, style: 2),
                inlineStrCell("B\(rowNum)", value: code.displayTitle, style: 2),
                linesCell,
                numberCell("D\(rowNum)", value: Double(code.uniqueNosCount), style: 3),
                qtyCell
            ]))

            totalLines += code.lineCount
            totalUnique += code.uniqueNosCount
            totalQty += code.totalQty
            rowNum += 1
        }

        let lastCodeRow = max(2, rowNum - 1)
        // Blank separator row
        rowNum += 1

        if sheetEntries.isEmpty {
            rowsXML.append(rowXML(rowNum, cells: [
                inlineStrCell("A\(rowNum)", value: "Total", style: 6),
                inlineStrCell("B\(rowNum)", value: "", style: 6),
                numberCell("C\(rowNum)", value: 0, style: 7),
                numberCell("D\(rowNum)", value: 0, style: 7),
                numberCell("E\(rowNum)", value: 0, style: 7)
            ]))
        } else {
            rowsXML.append(rowXML(rowNum, cells: [
                inlineStrCell("A\(rowNum)", value: "Total", style: 6),
                inlineStrCell("B\(rowNum)", value: "", style: 6),
                formulaCell("C\(rowNum)", formula: "SUM(C2:C\(lastCodeRow))", cached: Double(totalLines), style: 7),
                formulaCell("D\(rowNum)", formula: "SUM(D2:D\(lastCodeRow))", cached: Double(totalUnique), style: 7),
                formulaCell("E\(rowNum)", formula: "SUM(E2:E\(lastCodeRow))", cached: Double(totalQty), style: 7)
            ]))
        }

        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <cols>
            <col min="1" max="1" width="14" customWidth="1"/>
            <col min="2" max="2" width="28" customWidth="1"/>
            <col min="3" max="3" width="12" customWidth="1"/>
            <col min="4" max="4" width="14" customWidth="1"/>
            <col min="5" max="5" width="14" customWidth="1"/>
          </cols>
          <sheetData>
        \(rowsXML.joined(separator: "\n"))
          </sheetData>
        </worksheet>
        """
    }

    private static func buildCodeSheetXML(code: SellerCode) -> String {
        var rowsXML: [String] = []
        rowsXML.append(rowXML(1, cells: [
            inlineStrCell("A1", value: "Type", style: 1),
            inlineStrCell("B1", value: "Group", style: 1),
            inlineStrCell("C1", value: "From", style: 1),
            inlineStrCell("D1", value: "To", style: 1),
            inlineStrCell("E1", value: "Qty", style: 1)
        ]))

        let sorted = sortedEntries(code.entries)
        var rowNum = 2
        var previousType: String?

        for entry in sorted {
            if let prev = previousType, prev != entry.typeCode {
                rowNum += 1 // blank separator row between types
            }
            let numStyle = entry.numberWidth >= 6 ? 5 : 4
            rowsXML.append(rowXML(rowNum, cells: [
                inlineStrCell("A\(rowNum)", value: entry.typeCode, style: 2),
                inlineStrCell("B\(rowNum)", value: entry.groupCode, style: 2),
                numberCell("C\(rowNum)", value: Double(entry.actualStart), style: numStyle),
                numberCell("D\(rowNum)", value: Double(entry.actualEnd), style: numStyle),
                formulaCell("E\(rowNum)", formula: "(D\(rowNum)-C\(rowNum)+1)*\(max(1, entry.seriesCount))", cached: Double(entry.totalQty), style: 3)
            ]))
            previousType = entry.typeCode
            rowNum += 1
        }

        let lastDataRow = max(2, rowNum - 1)
        if !sorted.isEmpty {
            rowNum += 1 // blank separator row before Total
        }

        if sorted.isEmpty {
            rowsXML.append(rowXML(rowNum, cells: [
                inlineStrCell("A\(rowNum)", value: "Total", style: 6),
                inlineStrCell("B\(rowNum)", value: "", style: 6),
                inlineStrCell("C\(rowNum)", value: "", style: 6),
                inlineStrCell("D\(rowNum)", value: "", style: 6),
                numberCell("E\(rowNum)", value: 0, style: 7)
            ]))
        } else {
            rowsXML.append(rowXML(rowNum, cells: [
                inlineStrCell("A\(rowNum)", value: "Total", style: 6),
                inlineStrCell("B\(rowNum)", value: "", style: 6),
                inlineStrCell("C\(rowNum)", value: "", style: 6),
                inlineStrCell("D\(rowNum)", value: "", style: 6),
                formulaCell("E\(rowNum)", formula: "SUM(E2:E\(lastDataRow))", cached: Double(code.totalQty), style: 7)
            ]))
        }

        return """
        <?xml version="1.0" encoding="UTF-8" standalone="yes"?>
        <worksheet xmlns="http://schemas.openxmlformats.org/spreadsheetml/2006/main">
          <cols>
            <col min="1" max="1" width="12" customWidth="1"/>
            <col min="2" max="2" width="12" customWidth="1"/>
            <col min="3" max="3" width="14" customWidth="1"/>
            <col min="4" max="4" width="14" customWidth="1"/>
            <col min="5" max="5" width="14" customWidth="1"/>
          </cols>
          <sheetData>
        \(rowsXML.joined(separator: "\n"))
          </sheetData>
        </worksheet>
        """
    }

    private static func rowXML(_ rowIndex: Int, cells: [String]) -> String {
        "    <row r=\"\(rowIndex)\">\(cells.joined())</row>"
    }

    private static func inlineStrCell(_ ref: String, value: String, style: Int) -> String {
        "<c r=\"\(ref)\" s=\"\(style)\" t=\"inlineStr\"><is><t>\(xmlEscape(value))</t></is></c>"
    }

    private static func numberCell(_ ref: String, value: Double, style: Int) -> String {
        let formatted = value.truncatingRemainder(dividingBy: 1) == 0 ? String(Int64(value)) : String(value)
        return "<c r=\"\(ref)\" s=\"\(style)\"><v>\(formatted)</v></c>"
    }

    private static func formulaCell(_ ref: String, formula: String, cached: Double, style: Int) -> String {
        let formatted = cached.truncatingRemainder(dividingBy: 1) == 0 ? String(Int64(cached)) : String(cached)
        return "<c r=\"\(ref)\" s=\"\(style)\"><f>\(xmlEscape(formula))</f><v>\(formatted)</v></c>"
    }
}

// MARK: - Pure Swift ZIP Builder (Deflate via zlib)

enum ZipArchiveBuilder {
    static func buildZip(entries: [(path: String, data: Data)]) throws -> Data {
        var archive = Data()
        var centralDirectory = Data()

        for entry in entries {
            let nameData = Data(entry.path.utf8)
            let crc = computeCRC32(entry.data)
            let compressed = try deflateRaw(entry.data)
            let localHeaderOffset = UInt32(archive.count)

            // Local file header (30 bytes + filename)
            var localHeader = Data()
            localHeader.appendUInt32LE(0x04034B50)
            localHeader.appendUInt16LE(20) // version needed
            localHeader.appendUInt16LE(0x0800) // UTF-8 flag
            localHeader.appendUInt16LE(8) // deflate
            localHeader.appendUInt16LE(0) // mod time
            localHeader.appendUInt16LE(0) // mod date
            localHeader.appendUInt32LE(crc)
            localHeader.appendUInt32LE(UInt32(compressed.count))
            localHeader.appendUInt32LE(UInt32(entry.data.count))
            localHeader.appendUInt16LE(UInt16(nameData.count))
            localHeader.appendUInt16LE(0) // extra length
            localHeader.append(nameData)

            archive.append(localHeader)
            archive.append(compressed)

            // Central directory header (46 bytes + filename)
            var central = Data()
            central.appendUInt32LE(0x02014B50)
            central.appendUInt16LE(20) // version made by
            central.appendUInt16LE(20) // version needed
            central.appendUInt16LE(0x0800) // UTF-8 flag
            central.appendUInt16LE(8) // deflate
            central.appendUInt16LE(0)
            central.appendUInt16LE(0)
            central.appendUInt32LE(crc)
            central.appendUInt32LE(UInt32(compressed.count))
            central.appendUInt32LE(UInt32(entry.data.count))
            central.appendUInt16LE(UInt16(nameData.count))
            central.appendUInt16LE(0)
            central.appendUInt16LE(0)
            central.appendUInt16LE(0)
            central.appendUInt16LE(0)
            central.appendUInt32LE(0)
            central.appendUInt32LE(localHeaderOffset)
            central.append(nameData)

            centralDirectory.append(central)
        }

        let centralOffset = UInt32(archive.count)
        archive.append(centralDirectory)

        // End of central directory record (22 bytes)
        var eocd = Data()
        eocd.appendUInt32LE(0x06054B50)
        eocd.appendUInt16LE(0)
        eocd.appendUInt16LE(0)
        eocd.appendUInt16LE(UInt16(entries.count))
        eocd.appendUInt16LE(UInt16(entries.count))
        eocd.appendUInt32LE(UInt32(centralDirectory.count))
        eocd.appendUInt32LE(centralOffset)
        eocd.appendUInt16LE(0)
        archive.append(eocd)

        return archive
    }

    private static func computeCRC32(_ data: Data) -> UInt32 {
        data.withUnsafeBytes { rawPtr -> UInt32 in
            guard let baseAddress = rawPtr.bindMemory(to: Bytef.self).baseAddress else { return 0 }
            let result = zlib.crc32(0, baseAddress, uInt(data.count))
            return UInt32(result)
        }
    }

    private static func deflateRaw(_ data: Data) throws -> Data {
        if data.isEmpty { return Data() }

        var stream = z_stream()
        let initStatus = deflateInit2_(
            &stream,
            Z_DEFAULT_COMPRESSION,
            Z_DEFLATED,
            -MAX_WBITS,
            MAX_MEM_LEVEL,
            Z_DEFAULT_STRATEGY,
            ZLIB_VERSION,
            Int32(MemoryLayout<z_stream>.size)
        )
        guard initStatus == Z_OK else {
            throw ExportError.compressionFailed
        }
        defer { deflateEnd(&stream) }

        var output = Data()
        let chunkSize = 16384
        var buffer = [UInt8](repeating: 0, count: chunkSize)

        try data.withUnsafeBytes { srcPtr in
            guard let base = srcPtr.bindMemory(to: Bytef.self).baseAddress else {
                throw ExportError.compressionFailed
            }
            stream.next_in = UnsafeMutablePointer(mutating: base)
            stream.avail_in = uInt(data.count)

            repeat {
                let status: Int32 = buffer.withUnsafeMutableBytes { dstPtr in
                    stream.next_out = dstPtr.bindMemory(to: Bytef.self).baseAddress
                    stream.avail_out = uInt(chunkSize)
                    return deflate(&stream, Z_FINISH)
                }
                if status == Z_STREAM_ERROR {
                    throw ExportError.compressionFailed
                }
                let produced = chunkSize - Int(stream.avail_out)
                if produced > 0 {
                    output.append(buffer, count: produced)
                }
            } while stream.avail_out == 0
        }

        return output
    }
}

private extension Data {
    mutating func appendUInt16LE(_ value: UInt16) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }

    mutating func appendUInt32LE(_ value: UInt32) {
        var v = value.littleEndian
        Swift.withUnsafeBytes(of: &v) { append(contentsOf: $0) }
    }
}
