import Foundation
import SwiftUI
import UIKit

@MainActor
final class AppStore: ObservableObject {
    @Published var workspace: PersistedWorkspace = PersistedWorkspace()
    @Published var isParsing: Bool = false
    @Published var parsingStatusText: String = ""
    @Published var alertMessage: String? = nil

    private let parserService = ImageParserService()
    private let fileManager = FileManager.default

    init() {
        load()
    }

    // MARK: - Persistence

    private var appSupportDirectory: URL {
        let base = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
        let dir = base.appendingPathComponent("LotteryStockScanner", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var photosDirectory: URL {
        let dir = appSupportDirectory.appendingPathComponent("Photos", isDirectory: true)
        if !fileManager.fileExists(atPath: dir.path) {
            try? fileManager.createDirectory(at: dir, withIntermediateDirectories: true)
        }
        return dir
    }

    private var workspaceURL: URL {
        appSupportDirectory.appendingPathComponent("workspace.json")
    }

    func load() {
        guard fileManager.fileExists(atPath: workspaceURL.path) else { return }
        do {
            let data = try Data(contentsOf: workspaceURL)
            var decoded = try JSONDecoder().decode(PersistedWorkspace.self, from: data)
            if AppSettings.legacyGeminiModels.contains(decoded.settings.geminiModel) {
                decoded.settings.geminiModel = AppSettings.defaultGeminiModel
                self.workspace = decoded
                save()
            } else {
                self.workspace = decoded
            }
        } catch {
            print("Failed to load workspace: \(error)")
        }
    }

    func save() {
        do {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted]
            let data = try encoder.encode(workspace)
            try data.write(to: workspaceURL, options: .atomic)
        } catch {
            print("Failed to save workspace: \(error)")
        }
    }

    // MARK: - Derived Properties

    var activeCode: SellerCode? {
        guard let id = workspace.selectedCodeId else {
            return workspace.sellerCodes.first
        }
        return workspace.sellerCodes.first(where: { $0.id == id }) ?? workspace.sellerCodes.first
    }

    var availableDrawDates: [String] {
        let stockDates = workspace.stockItems.map { $0.drawDate }
        let entryDates = workspace.sellerCodes.flatMap { $0.entries.map { $0.drawDate } }
        let unique = Array(Set((stockDates + entryDates).filter { !$0.isEmpty }))
        return DrawDateSort.sort(unique)
    }

    var totalStockTickets: Int {
        filteredStockItems.reduce(0) { $0 + $1.totalQty }
    }

    var filteredStockItems: [StockItem] {
        let filter = PurchaseCSVParser.normalizeDate(workspace.settings.activeDrawDateFilter)
        if filter.isEmpty { return workspace.stockItems }
        return workspace.stockItems.filter { $0.drawDate == filter }
    }

    var totalAssignedTickets: Int {
        filteredSellerCodes().reduce(0) { $0 + $1.totalQty }
    }

    func filteredEntries(for code: SellerCode, drawDateFilter: String? = nil) -> [TicketEntry] {
        let filter = PurchaseCSVParser.normalizeDate(drawDateFilter ?? workspace.settings.activeDrawDateFilter)
        if filter.isEmpty { return code.entries }
        return code.entries.filter { $0.drawDate == filter }
    }

    func filteredSellerCodes(drawDateFilter: String? = nil) -> [SellerCode] {
        let filter = PurchaseCSVParser.normalizeDate(drawDateFilter ?? workspace.settings.activeDrawDateFilter)
        if filter.isEmpty { return workspace.sellerCodes }
        return workspace.sellerCodes.map { code in
            var copy = code
            copy.entries = code.entries.filter { $0.drawDate == filter }
            return copy
        }
    }

    var remainingStockRanges: [RemainingStockRange] {
        ValidationEngine.computeRemainingStock(
            stockItems: workspace.stockItems,
            sellerCodes: workspace.sellerCodes,
            typeMapping: workspace.settings.typeMapping,
            drawDateFilter: workspace.settings.activeDrawDateFilter
        )
    }

    func remainingStockRanges(forDay day: String) -> [RemainingStockRange] {
        ValidationEngine.computeRemainingStock(
            stockItems: workspace.stockItems,
            sellerCodes: workspace.sellerCodes,
            typeMapping: workspace.settings.typeMapping,
            drawDateFilter: day
        )
    }

    // MARK: - Purchase Stock Import (CSV & PDF)

    func importPurchaseCSV(from url: URL) {
        importStockFile(from: url)
    }

    func importStockFile(from url: URL) {
        let accessing = url.startAccessingSecurityScopedResource()
        defer {
            if accessing { url.stopAccessingSecurityScopedResource() }
        }
        do {
            let data = try coordinatedReadData(from: url)
            let isPDF = url.pathExtension.lowercased() == "pdf" || data.starts(with: Data("%PDF".utf8))
            if isPDF {
                let parsed = try PurchasePDFParser.parse(data: data)
                applyImportedStock(parsed, fileName: url.lastPathComponent)
                return
            }

            guard let content = decodeCSVText(from: data) else {
                alertMessage = "Could not decode CSV text encoding in \(url.lastPathComponent)."
                return
            }
            try importPurchaseCSV(content: content, fileName: url.lastPathComponent)
        } catch {
            alertMessage = "Import failed: \(error.localizedDescription)"
        }
    }

    func clearPurchaseStock() {
        workspace.stockItems = []
        workspace.stockFileName = ""
        workspace.stockImportedAt = nil
        workspace.settings.activeDrawDateFilter = ""
        revalidateAllEntries()
        save()
    }

    private func coordinatedReadData(from url: URL) throws -> Data {
        var readError: NSError?
        var coordinatorError: NSError?
        var resultData: Data?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(readingItemAt: url, options: [], error: &coordinatorError) { coordinatedURL in
            do {
                resultData = try Data(contentsOf: coordinatedURL)
            } catch {
                readError = error as NSError
            }
        }
        if let coordinatorError { throw coordinatorError }
        if let readError { throw readError }
        guard let resultData else {
            throw PurchaseCSVError.emptyFile
        }
        return resultData
    }

    private func decodeCSVText(from data: Data) -> String? {
        let encodings: [String.Encoding] = [.utf8, .utf16, .windowsCP1252, .isoLatin1, .ascii]
        for encoding in encodings {
            if let text = String(data: data, encoding: encoding) {
                return text
            }
        }
        return nil
    }

    func importPurchaseCSV(content: String, fileName: String) throws {
        let parsed = try PurchaseCSVParser.parse(content)
        applyImportedStock(parsed, fileName: fileName)
    }

    private func applyImportedStock(_ parsed: [StockItem], fileName: String) {
        workspace.stockItems = parsed
        workspace.stockFileName = fileName
        workspace.stockImportedAt = Date()

        let importedDates = DrawDateSort.sort(Array(Set(parsed.map(\.drawDate).filter { !$0.isEmpty })))
        let dates = importedDates.isEmpty ? availableDrawDates : importedDates
        let currentFilter = PurchaseCSVParser.normalizeDate(workspace.settings.activeDrawDateFilter)
        if currentFilter.isEmpty || !dates.contains(currentFilter) {
            workspace.settings.activeDrawDateFilter = dates.first ?? ""
        }

        revalidateAllEntries()
        save()
    }

    // MARK: - Seller Codes Management

    @discardableResult
    func createCode(code: String, stockistName: String) -> SellerCode? {
        let cleanCode = code.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !cleanCode.isEmpty else { return nil }
        if workspace.sellerCodes.contains(where: { $0.code.caseInsensitiveCompare(cleanCode) == .orderedSame }) {
            alertMessage = "Code \"\(cleanCode)\" already exists."
            return nil
        }

        let cleanName = stockistName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let newCode = SellerCode(
            id: UUID(),
            code: cleanCode,
            stockistName: cleanName.isEmpty ? cleanCode : cleanName,
            isDone: false,
            entries: [],
            photos: [],
            createdAt: Date()
        )
        workspace.sellerCodes.append(newCode)
        workspace.selectedCodeId = newCode.id
        save()
        return newCode
    }

    func updateCode(_ codeId: UUID, newCode: String, newStockistName: String, isDone: Bool) {
        guard let idx = workspace.sellerCodes.firstIndex(where: { $0.id == codeId }) else { return }
        let clean = newCode.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        guard !clean.isEmpty else { return }
        if workspace.sellerCodes.contains(where: { $0.id != codeId && $0.code.caseInsensitiveCompare(clean) == .orderedSame }) {
            alertMessage = "Another Code already uses \"\(clean)\"."
            return
        }
        workspace.sellerCodes[idx].code = clean
        let cleanName = newStockistName.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        workspace.sellerCodes[idx].stockistName = cleanName.isEmpty ? clean : cleanName
        workspace.sellerCodes[idx].isDone = isDone
        save()
    }

    func toggleCodeDone(_ codeId: UUID, forDay day: String = "") {
        guard let idx = workspace.sellerCodes.firstIndex(where: { $0.id == codeId }) else { return }
        let normalized = PurchaseCSVParser.normalizeDate(day)
        if normalized.isEmpty {
            workspace.sellerCodes[idx].isDone.toggle()
        } else {
            if workspace.sellerCodes[idx].doneDates.contains(normalized) {
                workspace.sellerCodes[idx].doneDates.remove(normalized)
            } else {
                workspace.sellerCodes[idx].doneDates.insert(normalized)
            }
        }
        save()
    }

    /// Sweeps all remaining unallocated stock for a single Draw Date into the target Seller Code.
    @discardableResult
    func sweepRemainingStock(forDay day: String, toCodeId codeId: UUID) -> Int {
        let normalizedDay = PurchaseCSVParser.normalizeDate(day)
        guard !normalizedDay.isEmpty else {
            alertMessage = "Select a specific day first before sweeping remaining stock."
            return 0
        }
        guard let codeIdx = workspace.sellerCodes.firstIndex(where: { $0.id == codeId }) else {
            alertMessage = "Target Code not found."
            return 0
        }

        let remaining = remainingStockRanges(forDay: normalizedDay)
        guard !remaining.isEmpty else {
            alertMessage = "No remaining stock left on \(normalizedDay)."
            return 0
        }

        var entriesToAdd: [TicketEntry] = []
        for rem in remaining {
            let conflict = ValidationEngine.findOverlapConflict(
                groupCode: rem.stockItem.groupCode,
                drawTime: rem.stockItem.drawTime,
                drawDate: rem.stockItem.drawDate,
                actualStart: rem.fromNumber,
                actualEnd: rem.toNumber,
                existingCodes: workspace.sellerCodes,
                additionalEntriesInBatch: entriesToAdd
            )
            if conflict != nil { continue }

            entriesToAdd.append(
                TicketEntry(
                    id: UUID(),
                    typeCode: rem.typeCode,
                    groupCode: rem.stockItem.groupCode,
                    drawTime: rem.stockItem.drawTime,
                    drawDate: rem.stockItem.drawDate,
                    rawStart: rem.fromNumber,
                    rawEnd: rem.toNumber,
                    actualStart: rem.fromNumber,
                    actualEnd: rem.toNumber,
                    numberWidth: rem.stockItem.numberWidth,
                    seriesCount: rem.stockItem.seriesCount,
                    endOffsetApplied: 0,
                    matchedStockId: rem.stockItem.id,
                    sourcePhotoId: nil,
                    confidence: 1.0,
                    spelledWords: "",
                    status: .verified,
                    statusMessage: "Swept remaining stock (\(normalizedDay))",
                    createdAt: Date()
                )
            )
        }

        guard !entriesToAdd.isEmpty else {
            alertMessage = "Remaining ranges could not be swept due to an overlap."
            return 0
        }

        workspace.sellerCodes[codeIdx].entries.append(contentsOf: entriesToAdd)
        save()
        let sweptQty = entriesToAdd.reduce(0) { $0 + $1.totalQty }
        alertMessage = "Swept \(entriesToAdd.count) ranges (\(sweptQty) qty) for \(normalizedDay) into \(workspace.sellerCodes[codeIdx].code)."
        return entriesToAdd.count
    }

    func deleteCodes(at offsets: IndexSet) {
        workspace.sellerCodes.remove(atOffsets: offsets)
        if let selected = workspace.selectedCodeId,
           !workspace.sellerCodes.contains(where: { $0.id == selected }) {
            workspace.selectedCodeId = workspace.sellerCodes.first?.id
        }
        save()
    }

    func loadDefaultSellerPresetCodes() {
        let presets: [(String, String)] = [
            ("BI", "BI BISWAJIT DAS"),
            ("A", "A ARUP DUTTA"),
            ("RM", "RM RATAN MONDOL"),
            ("CD", "CD CHHAYA DAS"),
            ("SP", "SP SUBHASH PAL"),
            ("KD", "KD KEDAR DUTTA"),
            ("KJ", "KJ KHAKAN RAJOYAR"),
            ("PR", "PR PANCHU RAJOYAR"),
            ("JG", "JG JAGANNATH GHOSH"),
            ("B", "B BAPPA DEY"),
            ("PM", "PM PRAKASH MANDAL"),
            ("SS", "SS SHYAMAL SARKAR"),
            ("BH", "BH BHABANANDA BISWAS"),
            ("MS", "MS MANJU SAHA")
        ]
        for (code, name) in presets {
            if !workspace.sellerCodes.contains(where: { $0.code.caseInsensitiveCompare(code) == .orderedSame }) {
                workspace.sellerCodes.append(
                    SellerCode(id: UUID(), code: code, stockistName: name, isDone: false, entries: [], photos: [], createdAt: Date())
                )
            }
        }
        if workspace.selectedCodeId == nil {
            workspace.selectedCodeId = workspace.sellerCodes.first?.id
        }
        save()
    }

    // MARK: - Image Parsing & Review

    func parseImage(_ image: UIImage) async -> (photoId: UUID, filename: String, outcome: ImageParseOutcome, validated: [ValidatedCandidate])? {
        isParsing = true
        let useGemini = !workspace.settings.geminiApiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            workspace.settings.preferGeminiWhenKeyPresent
        parsingStatusText = useGemini
            ? "Scanning QR + Parsing with Gemini Vision..."
            : "Scanning QR (From) + Apple Vision (Back Ticket)..."
        defer {
            isParsing = false
            parsingStatusText = ""
        }

        do {
            let outcome = try await parserService.parse(
                image: image,
                settings: workspace.settings,
                stockItems: workspace.stockItems
            )
            let photoId = UUID()
            let filename = "\(photoId.uuidString).jpg"
            if let jpeg = ImagePreprocessor.preparedJPEGData(from: image, maxDimension: 1600, quality: 0.85) {
                try? jpeg.write(to: photosDirectory.appendingPathComponent(filename), options: .atomic)
            }

            let validated = revalidateBatch(
                candidates: outcome.candidates,
                sourcePhotoId: photoId
            )

            return (photoId, filename, outcome, validated)
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    func revalidateBatch(
        candidates: [ParsedTicketCandidate],
        sourcePhotoId: UUID? = nil
    ) -> [ValidatedCandidate] {
        var acceptedBatchEntries: [TicketEntry] = []
        var results: [ValidatedCandidate] = []

        for candidate in candidates {
            let validated = ValidationEngine.validate(
                candidate: candidate,
                stockItems: workspace.stockItems,
                existingCodes: workspace.sellerCodes,
                settings: workspace.settings,
                sourcePhotoId: sourcePhotoId,
                additionalEntriesInBatch: acceptedBatchEntries
            )
            if candidate.isIncluded && validated.entry.status.canCommit {
                acceptedBatchEntries.append(validated.entry)
            }
            results.append(validated)
        }
        return results
    }

    /// Commits verified entries into the target Seller Code. Strictly blocks overlaps and (when enabled) out-of-stock entries.
    func commitValidatedCandidates(
        _ items: [ValidatedCandidate],
        toCodeId codeId: UUID,
        photoRecord: ScannedPhotoRecord?
    ) -> Bool {
        guard let codeIdx = workspace.sellerCodes.firstIndex(where: { $0.id == codeId }) else {
            alertMessage = "Target Code not found."
            return false
        }

        let included = items.filter { $0.candidate.isIncluded }
        guard !included.isEmpty else {
            alertMessage = "Select at least one ticket range to save."
            return false
        }

        // Re-verify batch cleanly against current state to guarantee the overlap barrier cannot be bypassed.
        let revalidated = revalidateBatch(candidates: included.map { $0.candidate }, sourcePhotoId: photoRecord?.id)

        if let overlap = revalidated.first(where: { $0.entry.status == .overlapBlocked }) {
            alertMessage = "Blocked to prevent overlap: \(overlap.entry.groupCode) \(overlap.entry.statusMessage)"
            return false
        }

        if workspace.settings.blockOutOfStockEntries,
           let outOfStock = revalidated.first(where: { $0.entry.status == .outOfStock }) {
            alertMessage = "Blocked by stock check: \(outOfStock.entry.groupCode) \(outOfStock.entry.fromFormatted)–\(outOfStock.entry.toFormatted) (\(outOfStock.entry.statusMessage))"
            return false
        }

        let entriesToAdd = revalidated.map { $0.entry }
        workspace.sellerCodes[codeIdx].entries.append(contentsOf: entriesToAdd)
        if let photoRecord {
            let updatedRecord = ScannedPhotoRecord(
                id: photoRecord.id,
                filename: photoRecord.filename,
                parsedAt: photoRecord.parsedAt,
                parserUsed: photoRecord.parserUsed,
                drawDateDetected: photoRecord.drawDateDetected,
                itemCount: entriesToAdd.count
            )
            workspace.sellerCodes[codeIdx].photos.append(updatedRecord)
        }
        save()
        return true
    }

    func updateOrAddManualEntry(
        codeId: UUID,
        candidate: ParsedTicketCandidate,
        editingEntryId: UUID? = nil,
        sourcePhotoId: UUID? = nil
    ) -> ValidatedCandidate {
        let validated = ValidationEngine.validate(
            candidate: candidate,
            stockItems: workspace.stockItems,
            existingCodes: workspace.sellerCodes,
            settings: workspace.settings,
            sourcePhotoId: sourcePhotoId,
            excludingEntryId: editingEntryId
        )

        guard validated.entry.status != .overlapBlocked else {
            alertMessage = validated.entry.statusMessage
            return validated
        }

        if workspace.settings.blockOutOfStockEntries && validated.entry.status == .outOfStock {
            alertMessage = validated.entry.statusMessage
            return validated
        }

        guard let codeIdx = workspace.sellerCodes.firstIndex(where: { $0.id == codeId }) else {
            return validated
        }

        if let editingEntryId,
           let entryIdx = workspace.sellerCodes[codeIdx].entries.firstIndex(where: { $0.id == editingEntryId }) {
            workspace.sellerCodes[codeIdx].entries[entryIdx] = validated.entry
        } else {
            workspace.sellerCodes[codeIdx].entries.append(validated.entry)
        }
        save()
        return validated
    }

    func deleteEntry(_ entryId: UUID, fromCode codeId: UUID) {
        guard let codeIdx = workspace.sellerCodes.firstIndex(where: { $0.id == codeId }) else { return }
        workspace.sellerCodes[codeIdx].entries.removeAll { $0.id == entryId }
        save()
    }

    func revalidateAllEntries() {
        for cIdx in workspace.sellerCodes.indices {
            for eIdx in workspace.sellerCodes[cIdx].entries.indices {
                let entry = workspace.sellerCodes[cIdx].entries[eIdx]
                workspace.sellerCodes[cIdx].entries[eIdx] = ValidationEngine.revalidate(
                    entry: entry,
                    stockItems: workspace.stockItems,
                    existingCodes: workspace.sellerCodes,
                    settings: workspace.settings
                )
            }
        }
    }

    func photoImage(for filename: String) -> UIImage? {
        let url = photosDirectory.appendingPathComponent(filename)
        return UIImage(contentsOfFile: url.path)
    }

    // MARK: - Export

    func generateExcelFile(drawDateFilter: String? = nil) -> URL? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let filter = PurchaseCSVParser.normalizeDate(drawDateFilter ?? "")
        let dateSuffix = filter.isEmpty ? "All" : filter.replacingOccurrences(of: "/", with: "-")
        let filename = "Lottery_Stock_\(dateSuffix)_\(formatter.string(from: Date())).xlsx"
        let url = fileManager.temporaryDirectory.appendingPathComponent(filename)
        let codesToExport = filter.isEmpty ? workspace.sellerCodes : filteredSellerCodes(drawDateFilter: filter)
        do {
            try XLSXExporter.exportWorkbook(sellerCodes: codesToExport, destinationURL: url)
            return url
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }

    func generateCSVFile(drawDateFilter: String? = nil) -> URL? {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyyMMdd_HHmmss"
        let filter = PurchaseCSVParser.normalizeDate(drawDateFilter ?? "")
        let dateSuffix = filter.isEmpty ? "All" : filter.replacingOccurrences(of: "/", with: "-")
        let filename = "Lottery_Stock_\(dateSuffix)_\(formatter.string(from: Date())).csv"
        let url = fileManager.temporaryDirectory.appendingPathComponent(filename)
        let codesToExport = filter.isEmpty ? workspace.sellerCodes : filteredSellerCodes(drawDateFilter: filter)
        do {
            let csv = XLSXExporter.exportCombinedCSV(sellerCodes: codesToExport)
            try csv.write(to: url, atomically: true, encoding: .utf8)
            return url
        } catch {
            alertMessage = error.localizedDescription
            return nil
        }
    }
}
