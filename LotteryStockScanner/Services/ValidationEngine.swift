import Foundation

/// Deterministic validation, +4/+1 end-digit logic, stock matching, and overlap barrier.
struct ValidationEngine {

    /// Validates a parsed candidate against purchase.csv stock and existing SellerCode entries.
    static func validate(
        candidate: ParsedTicketCandidate,
        stockItems: [StockItem],
        existingCodes: [SellerCode],
        settings: AppSettings,
        sourcePhotoId: UUID? = nil,
        excludingEntryId: UUID? = nil,
        additionalEntriesInBatch: [TicketEntry] = []
    ) -> ValidatedCandidate {
        let group = candidate.groupCode.uppercased().trimmingCharacters(in: .whitespacesAndNewlines)
        let normalizedCandidateDate = PurchaseCSVParser.normalizeDate(candidate.drawDate)
        let effectiveDateFilter = !settings.activeDrawDateFilter.isEmpty
            ? PurchaseCSVParser.normalizeDate(settings.activeDrawDateFilter)
            : normalizedCandidateDate

        let parsedStart = TicketNumberFormatter.parse(candidate.rawStartText)
        let parsedEnd = TicketNumberFormatter.parse(candidate.rawEndText)

        let rawStartVal = parsedStart?.value ?? 0
        let rawEndVal = parsedEnd?.value ?? rawStartVal
        let swapped = rawStartVal > rawEndVal && parsedStart != nil && parsedEnd != nil
        let orderedRawStart = min(rawStartVal, rawEndVal)
        let orderedRawEnd = max(rawStartVal, rawEndVal)

        let manualParsed = candidate.manualTypeCode.flatMap { settings.typeMapping.parseTypeCode($0) }
        let effectiveDrawTime = manualParsed?.drawTime ?? candidate.drawTime

        // Step 1: Find candidate stock rows matching Group + DrawTime (+ DrawDate if available).
        let matchingStock = findBestStockMatch(
            groupCode: group,
            drawTime: effectiveDrawTime,
            drawDate: effectiveDateFilter,
            rawStart: orderedRawStart,
            rawEnd: orderedRawEnd,
            stockItems: stockItems,
            typeMapping: settings.typeMapping
        )

        let inferredSeriesCount = manualParsed?.seriesCount
            ?? matchingStock?.seriesCount
            ?? candidate.detectedSeriesCount
            ?? inferFallbackSeriesCount(groupCode: group, stockItems: stockItems)
            ?? 5
        let offset = candidate.applyEndDigitRule ? settings.typeMapping.endOffset(for: inferredSeriesCount) : 0
        let actualStart = orderedRawStart
        let actualEnd = orderedRawEnd + offset

        let width = max(
            matchingStock?.numberWidth ?? 5,
            parsedStart?.width ?? 5,
            parsedEnd?.width ?? 5
        )

        let resolvedDrawTime = manualParsed?.drawTime ?? matchingStock?.drawTime ?? candidate.drawTime
        let typeCode: String
        if let manualCode = candidate.manualTypeCode?.uppercased().trimmingCharacters(in: .whitespacesAndNewlines),
           !manualCode.isEmpty {
            typeCode = manualCode
        } else {
            typeCode = settings.typeMapping.typeCode(
                for: resolvedDrawTime,
                groupCode: group,
                seriesCount: inferredSeriesCount
            )
        }

        let resolvedDate = !normalizedCandidateDate.isEmpty
            ? normalizedCandidateDate
            : (matchingStock?.drawDate ?? effectiveDateFilter)

        // Step 2: Check containment in purchase.csv (after +4 / +1 adjustment).
        let verifiedStock = findExactContainingStock(
            groupCode: group,
            drawTime: resolvedDrawTime,
            drawDate: effectiveDateFilter,
            actualStart: actualStart,
            actualEnd: actualEnd,
            stockItems: stockItems
        ) ?? (matchingStock?.contains(start: actualStart, end: actualEnd) == true ? matchingStock : nil)

        // Step 3: Check overlap barrier across ALL Seller Codes and earlier items in this batch.
        let overlapConflict = findOverlapConflict(
            groupCode: group,
            drawTime: verifiedStock?.drawTime ?? resolvedDrawTime,
            drawDate: resolvedDate,
            actualStart: actualStart,
            actualEnd: actualEnd,
            existingCodes: existingCodes,
            excludingEntryId: excludingEntryId,
            additionalEntriesInBatch: additionalEntriesInBatch
        )

        // Step 4: Determine validation status & clear message.
        var status: EntryValidationStatus
        var messages: [String] = []

        if parsedStart == nil || parsedEnd == nil {
            status = .outOfStock
            messages.append("Invalid ticket numbers")
        } else if let conflict = overlapConflict {
            status = .overlapBlocked
            messages.append("OVERLAP with \(conflict.ownerLabel): \(conflict.entry.fromFormatted)–\(conflict.entry.toFormatted)")
        } else if stockItems.isEmpty {
            status = .needsReview
            messages.append("No purchase.csv imported yet")
        } else if let stock = verifiedStock {
            if candidate.confidence < 0.85 || swapped {
                status = .needsReview
                if swapped { messages.append("Start/End were swapped automatically") }
                if candidate.confidence < 0.85 { messages.append("Low OCR confidence (\(Int(candidate.confidence * 100))%)") }
                messages.append("Matches stock \(stock.fromFormatted)–\(stock.toFormatted)")
            } else {
                status = .verified
                messages.append("Verified in stock (\(stock.fromFormatted)–\(stock.toFormatted))")
            }
        } else {
            status = .outOfStock
            if let nearest = matchingStock {
                messages.append("Outside stock range \(nearest.fromFormatted)–\(nearest.toFormatted) (\(nearest.drawDate))")
            } else {
                messages.append("Group \(group) (\(candidate.drawTime.rawValue)) not found in purchase.csv")
            }
        }

        if offset > 0 {
            messages.append("Applied +\(offset) end rule (\(orderedRawEnd) → \(TicketNumberFormatter.format(actualEnd, width: width)))")
        }

        let wordsSummary = [candidate.spelledWordsStart, candidate.spelledWordsEnd]
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " | ")

        let entry = TicketEntry(
            id: excludingEntryId ?? candidate.id,
            typeCode: typeCode,
            groupCode: group,
            drawTime: verifiedStock?.drawTime ?? candidate.drawTime,
            drawDate: resolvedDate,
            rawStart: orderedRawStart,
            rawEnd: orderedRawEnd,
            actualStart: actualStart,
            actualEnd: actualEnd,
            numberWidth: width,
            seriesCount: verifiedStock?.seriesCount ?? inferredSeriesCount,
            endOffsetApplied: offset,
            matchedStockId: verifiedStock?.id,
            sourcePhotoId: sourcePhotoId,
            sourceBlockNormRect: candidate.sourceBlockNormRect,
            confidence: candidate.confidence,
            spelledWords: wordsSummary,
            status: status,
            statusMessage: messages.joined(separator: " • "),
            createdAt: Date()
        )

        return ValidatedCandidate(
            id: candidate.id,
            candidate: candidate,
            entry: entry,
            matchedStock: verifiedStock ?? matchingStock
        )
    }

    /// Re-validates an existing `TicketEntry` (e.g. after manual edit or stock CSV import).
    static func revalidate(
        entry: TicketEntry,
        stockItems: [StockItem],
        existingCodes: [SellerCode],
        settings: AppSettings
    ) -> TicketEntry {
        let candidate = ParsedTicketCandidate(
            id: entry.id,
            groupCode: entry.groupCode,
            drawTime: entry.drawTime,
            drawDate: entry.drawDate,
            rawStartText: TicketNumberFormatter.format(entry.rawStart, width: entry.numberWidth),
            rawEndText: TicketNumberFormatter.format(entry.rawEnd, width: entry.numberWidth),
            spelledWordsStart: "",
            spelledWordsEnd: "",
            confidence: entry.confidence,
            notes: "",
            sourceBlockNormRect: entry.sourceBlockNormRect,
            isIncluded: true,
            applyEndDigitRule: entry.endOffsetApplied > 0 || settings.typeMapping.endOffset(for: entry.seriesCount) > 0
        )
        var validated = validate(
            candidate: candidate,
            stockItems: stockItems,
            existingCodes: existingCodes,
            settings: settings,
            sourcePhotoId: entry.sourcePhotoId,
            excludingEntryId: entry.id
        ).entry
        validated.createdAt = entry.createdAt
        return validated
    }

    // MARK: - Stock Matching

    private static func findBestStockMatch(
        groupCode: String,
        drawTime: DrawTime,
        drawDate: String,
        rawStart: Int,
        rawEnd: Int,
        stockItems: [StockItem],
        typeMapping: TypeMappingConfig
    ) -> StockItem? {
        let groupMatches = stockItems.filter {
            $0.groupCode.caseInsensitiveCompare(groupCode) == .orderedSame
        }
        guard !groupMatches.isEmpty else { return nil }

        let timeMatches = groupMatches.filter { $0.drawTime == drawTime }
        let poolByTime = timeMatches.isEmpty ? groupMatches : timeMatches

        let dateMatches: [StockItem]
        if !drawDate.isEmpty {
            let filtered = poolByTime.filter { $0.drawDate == drawDate }
            dateMatches = filtered.isEmpty ? poolByTime : filtered
        } else {
            dateMatches = poolByTime
        }

        // Prefer a stock item that contains rawStart..rawEnd (and also actualEnd after offset).
        if let containingBoth = dateMatches.first(where: { item in
            let offset = typeMapping.endOffset(for: item.seriesCount)
            return item.contains(start: rawStart, end: rawEnd + offset)
        }) {
            return containingBoth
        }

        if let containingRaw = dateMatches.first(where: { $0.contains(start: rawStart, end: rawEnd) }) {
            return containingRaw
        }

        // Otherwise return the closest stock range by midpoint distance.
        let targetMid = Double(rawStart + rawEnd) / 2.0
        return dateMatches.min { a, b in
            let midA = Double(a.fromNumber + a.toNumber) / 2.0
            let midB = Double(b.fromNumber + b.toNumber) / 2.0
            return abs(midA - targetMid) < abs(midB - targetMid)
        }
    }

    private static func findExactContainingStock(
        groupCode: String,
        drawTime: DrawTime,
        drawDate: String,
        actualStart: Int,
        actualEnd: Int,
        stockItems: [StockItem]
    ) -> StockItem? {
        let matches = stockItems.filter { item in
            item.groupCode.caseInsensitiveCompare(groupCode) == .orderedSame &&
            item.drawTime == drawTime &&
            item.contains(start: actualStart, end: actualEnd)
        }
        if !drawDate.isEmpty, let dateMatch = matches.first(where: { $0.drawDate == drawDate }) {
            return dateMatch
        }
        return matches.first
    }

    private static func inferFallbackSeriesCount(groupCode: String, stockItems: [StockItem]) -> Int? {
        stockItems.first { $0.groupCode.caseInsensitiveCompare(groupCode) == .orderedSame }?.seriesCount
    }

    // MARK: - Overlap Barrier

    struct OverlapConflict {
        let ownerLabel: String
        let entry: TicketEntry
    }

    static func findOverlapConflict(
        groupCode: String,
        drawTime: DrawTime,
        drawDate: String,
        actualStart: Int,
        actualEnd: Int,
        existingCodes: [SellerCode],
        excludingEntryId: UUID? = nil,
        additionalEntriesInBatch: [TicketEntry] = []
    ) -> OverlapConflict? {
        for code in existingCodes {
            for existing in code.entries {
                if let excludingEntryId, existing.id == excludingEntryId { continue }
                if entriesOverlap(
                    groupA: groupCode, timeA: drawTime, dateA: drawDate, startA: actualStart, endA: actualEnd,
                    groupB: existing.groupCode, timeB: existing.drawTime, dateB: existing.drawDate, startB: existing.actualStart, endB: existing.actualEnd
                ) {
                    return OverlapConflict(ownerLabel: "Code \(code.code)", entry: existing)
                }
            }
        }

        for batchEntry in additionalEntriesInBatch {
            if let excludingEntryId, batchEntry.id == excludingEntryId { continue }
            if entriesOverlap(
                groupA: groupCode, timeA: drawTime, dateA: drawDate, startA: actualStart, endA: actualEnd,
                groupB: batchEntry.groupCode, timeB: batchEntry.drawTime, dateB: batchEntry.drawDate, startB: batchEntry.actualStart, endB: batchEntry.actualEnd
            ) {
                return OverlapConflict(ownerLabel: "Same Photo Batch", entry: batchEntry)
            }
        }

        return nil
    }

    static func entriesOverlap(
        groupA: String, timeA: DrawTime, dateA: String, startA: Int, endA: Int,
        groupB: String, timeB: DrawTime, dateB: String, startB: Int, endB: Int
    ) -> Bool {
        guard groupA.caseInsensitiveCompare(groupB) == .orderedSame else { return false }
        guard timeA == timeB else { return false }
        if !dateA.isEmpty && !dateB.isEmpty && dateA != dateB {
            return false
        }
        return max(startA, startB) <= min(endA, endB)
    }

    // MARK: - Remaining Unallocated Stock

    static func computeRemainingStock(
        stockItems: [StockItem],
        sellerCodes: [SellerCode],
        typeMapping: TypeMappingConfig,
        drawDateFilter: String = ""
    ) -> [RemainingStockRange] {
        let allEntries = sellerCodes.flatMap { $0.entries }
        let normalizedFilter = PurchaseCSVParser.normalizeDate(drawDateFilter)

        let filteredStock = normalizedFilter.isEmpty
            ? stockItems
            : stockItems.filter { $0.drawDate == normalizedFilter }

        var remaining: [RemainingStockRange] = []

        for stock in filteredStock {
            let overlappingEntries = allEntries.filter { entry in
                entry.groupCode.caseInsensitiveCompare(stock.groupCode) == .orderedSame &&
                entry.drawTime == stock.drawTime &&
                (entry.drawDate.isEmpty || entry.drawDate == stock.drawDate) &&
                max(entry.actualStart, stock.fromNumber) <= min(entry.actualEnd, stock.toNumber)
            }.sorted { $0.actualStart < $1.actualStart }

            var cursor = stock.fromNumber
            for entry in overlappingEntries {
                if entry.actualStart > cursor {
                    let end = min(entry.actualStart - 1, stock.toNumber)
                    if cursor <= end {
                        remaining.append(
                            RemainingStockRange(
                                stockItem: stock,
                                typeCode: typeMapping.typeCode(for: stock.drawTime, groupCode: stock.groupCode, seriesCount: stock.seriesCount),
                                fromNumber: cursor,
                                toNumber: end
                            )
                        )
                    }
                }
                cursor = max(cursor, entry.actualEnd + 1)
                if cursor > stock.toNumber { break }
            }

            if cursor <= stock.toNumber {
                remaining.append(
                    RemainingStockRange(
                        stockItem: stock,
                        typeCode: typeMapping.typeCode(for: stock.drawTime, groupCode: stock.groupCode, seriesCount: stock.seriesCount),
                        fromNumber: cursor,
                        toNumber: stock.toNumber
                    )
                )
            }
        }

        return remaining
    }
}
