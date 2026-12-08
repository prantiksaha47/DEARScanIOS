import XCTest
@testable import LotteryStockScanner

final class LotteryStockScannerTests: XCTestCase {

    private var sampleStock: [StockItem] = []

    override func setUpWithError() throws {
        let csvURL = try XCTUnwrap(Bundle(for: Self.self).url(forResource: "sample_purchase", withExtension: "csv")
            ?? Bundle.main.url(forResource: "sample_purchase", withExtension: "csv"))
        let content = try String(contentsOf: csvURL, encoding: .utf8)
        sampleStock = try PurchaseCSVParser.parse(content)
    }

    func testPurchaseCSVParsesAllRowsAndPreservesLeadingZeros() throws {
        XCTAssertGreaterThan(sampleStock.count, 100)
        let zeroPadded = try XCTUnwrap(sampleStock.first { $0.groupCode == "62G" && $0.drawDate == "06/12/2026" })
        XCTAssertEqual(zeroPadded.fromNumber, 9000)
        XCTAssertEqual(zeroPadded.fromFormatted, "09000")
        XCTAssertEqual(zeroPadded.toFormatted, "09599")
        XCTAssertEqual(zeroPadded.seriesCount, 5)
        XCTAssertEqual(zeroPadded.drawTime, .evening)
    }

    func testFiveSamePlusFourAndTenSamePlusOneRules() {
        let settings = AppSettings()

        // Photo 1: 69G 55550..55565 (5same M5) -> 55550..55569
        let c5 = ParsedTicketCandidate(
            id: UUID(), groupCode: "69G", drawTime: .morning, drawDate: "30/11/2026",
            rawStartText: "55550", rawEndText: "55565",
            spelledWordsStart: "", spelledWordsEnd: "", confidence: 0.99, notes: ""
        )
        let v5 = ValidationEngine.validate(candidate: c5, stockItems: sampleStock, existingCodes: [], settings: settings)
        XCTAssertEqual(v5.entry.status, .verified)
        XCTAssertEqual(v5.entry.typeCode, "M5")
        XCTAssertEqual(v5.entry.actualStart, 55550)
        XCTAssertEqual(v5.entry.actualEnd, 55569)
        XCTAssertEqual(v5.entry.endOffsetApplied, 4)
        XCTAssertEqual(v5.entry.totalQty, 100)

        // Photo 3: 86A 36390..36398 (10same M10) -> 36390..36399
        let c10 = ParsedTicketCandidate(
            id: UUID(), groupCode: "86A", drawTime: .morning, drawDate: "30/11/2026",
            rawStartText: "36390", rawEndText: "36398",
            spelledWordsStart: "", spelledWordsEnd: "", confidence: 0.99, notes: ""
        )
        let v10 = ValidationEngine.validate(candidate: c10, stockItems: sampleStock, existingCodes: [], settings: settings)
        XCTAssertEqual(v10.entry.status, .verified)
        XCTAssertEqual(v10.entry.typeCode, "M10")
        XCTAssertEqual(v10.entry.actualStart, 36390)
        XCTAssertEqual(v10.entry.actualEnd, 36399)
        XCTAssertEqual(v10.entry.endOffsetApplied, 1)
        XCTAssertEqual(v10.entry.totalQty, 100)

        // Photo 5: 55A 31493..31494 (50same M501) -> no offset
        let c50 = ParsedTicketCandidate(
            id: UUID(), groupCode: "55A", drawTime: .morning, drawDate: "30/11/2026",
            rawStartText: "31493", rawEndText: "31494",
            spelledWordsStart: "", spelledWordsEnd: "", confidence: 0.99, notes: ""
        )
        let v50 = ValidationEngine.validate(candidate: c50, stockItems: sampleStock, existingCodes: [], settings: settings)
        XCTAssertEqual(v50.entry.status, .verified)
        XCTAssertEqual(v50.entry.typeCode, "M501")
        XCTAssertEqual(v50.entry.actualEnd, 31494)
        XCTAssertEqual(v50.entry.endOffsetApplied, 0)
        XCTAssertEqual(v50.entry.totalQty, 100)
    }

    func testOverlapBarrierBlocksAcrossCodes() {
        let settings = AppSettings()
        let firstCandidate = ParsedTicketCandidate(
            id: UUID(), groupCode: "69G", drawTime: .morning, drawDate: "30/11/2026",
            rawStartText: "55550", rawEndText: "55565",
            spelledWordsStart: "", spelledWordsEnd: "", confidence: 0.99, notes: ""
        )
        let firstValidated = ValidationEngine.validate(candidate: firstCandidate, stockItems: sampleStock, existingCodes: [], settings: settings)
        let codeBI = SellerCode(
            id: UUID(), code: "BI", stockistName: "BI BISWAJIT DAS", isDone: false,
            entries: [firstValidated.entry], photos: [], createdAt: Date()
        )

        // Overlapping range 55560..55575 (+4 -> 55579) in another code "A"
        let overlapping = ParsedTicketCandidate(
            id: UUID(), groupCode: "69G", drawTime: .morning, drawDate: "30/11/2026",
            rawStartText: "55560", rawEndText: "55575",
            spelledWordsStart: "", spelledWordsEnd: "", confidence: 0.99, notes: ""
        )
        let result = ValidationEngine.validate(candidate: overlapping, stockItems: sampleStock, existingCodes: [codeBI], settings: settings)
        XCTAssertEqual(result.entry.status, .overlapBlocked)
        XCTAssertFalse(result.entry.status.canCommit)
        XCTAssertTrue(result.entry.statusMessage.contains("BI"))
    }

    func testOutOfStockRangeIsBlocked() {
        let settings = AppSettings()
        let badCandidate = ParsedTicketCandidate(
            id: UUID(), groupCode: "69G", drawTime: .morning, drawDate: "30/11/2026",
            rawStartText: "99000", rawEndText: "99005",
            spelledWordsStart: "", spelledWordsEnd: "", confidence: 0.99, notes: ""
        )
        let result = ValidationEngine.validate(candidate: badCandidate, stockItems: sampleStock, existingCodes: [], settings: settings)
        XCTAssertEqual(result.entry.status, .outOfStock)
        XCTAssertFalse(result.entry.status.canCommit)
    }

    func testXLSXAndCSVExportProducesValidArchive() throws {
        let settings = AppSettings()
        let cand = ParsedTicketCandidate(
            id: UUID(), groupCode: "69G", drawTime: .morning, drawDate: "30/11/2026",
            rawStartText: "55550", rawEndText: "55565",
            spelledWordsStart: "", spelledWordsEnd: "", confidence: 0.99, notes: ""
        )
        let validated = ValidationEngine.validate(candidate: cand, stockItems: sampleStock, existingCodes: [], settings: settings)
        let codeBI = SellerCode(
            id: UUID(), code: "BI", stockistName: "BI BISWAJIT DAS", isDone: true,
            entries: [validated.entry], photos: [], createdAt: Date()
        )

        let tempXLSX = FileManager.default.temporaryDirectory.appendingPathComponent("test_export_\(UUID().uuidString).xlsx")
        defer { try? FileManager.default.removeItem(at: tempXLSX) }

        try XLSXExporter.exportWorkbook(sellerCodes: [codeBI], destinationURL: tempXLSX)
        let data = try Data(contentsOf: tempXLSX)
        XCTAssertGreaterThan(data.count, 500)
        // ZIP magic bytes: PK\x03\x04
        XCTAssertEqual(data[0], 0x50)
        XCTAssertEqual(data[1], 0x4B)

        let csv = XLSXExporter.exportCombinedCSV(sellerCodes: [codeBI])
        XCTAssertTrue(csv.contains("BI,BI BISWAJIT DAS,1,20,100"))
        XCTAssertTrue(csv.contains("M5,69G,55550,55569,100"))
    }

    func testTicketQRParserExtractsGroupNumberDateAndTime() {
        let p1 = TicketQRParser.parse("DEAR 1.00 PM 30-11-2026 TKT NO: 69G 55550")
        XCTAssertEqual(p1.groupCode, "69G")
        XCTAssertEqual(p1.ticketNumber, "55550")
        XCTAssertEqual(p1.drawTime, .morning)
        XCTAssertEqual(p1.drawDate, "30/11/2026")

        let p2 = TicketQRParser.parse("82G45105 8PM 301126")
        XCTAssertEqual(p2.groupCode, "82G")
        XCTAssertEqual(p2.ticketNumber, "45105")
        XCTAssertEqual(p2.drawTime, .evening)
        XCTAssertEqual(p2.drawDate, "30/11/2026")
    }

    func testPurchasePDFParserExtractsAllTwoPageRowsAndPreservesLeadingZeros() throws {
        let samplePDFText = """
        Lottery : M5 DEAR SPARK WED- Draw No : 58 - Draw Date :-09/12/2026
        72G 74400 74449 250 72G 78400 78999 3000
        Total 3250
        Lottery : M10 DEAR SPARK WEDA- Draw No : 58 - Draw Date :-09/12/2026
        48A 23000 23199 2000 48A 24330 24349 200
        Total 2200
        Lottery : M30 DEAR SPARK WEDB- Draw No : 58 - Draw Date :-09/12/2026
        34A 76200 76239 1200
        Total 1200
        Lottery : M501 DEAR SPARK WEDC- Draw No : 58 - Draw Date :-09/12/2026
        55A 39180 39199 1000
        Total 1000
        Lottery : M502 DEAR SPARK WEDD- Draw No : 58 - Draw Date :-09/12/2026
        50A 60588 60589 200
        Total 200
        Lottery : M504 DEAR SPARK WEDE- Draw No : 58 - Draw Date :-09/12/2026
        40A 93023 93023 200
        Total 200
        Lottery : E5 DEAR DREAM WED- Draw No : 58 - Draw Date :-09/12/2026
        49A 09200 09299 500 59G 22800 22849 250 59G 23000 23499 2500
        Total 3250
        Lottery : E10 DEAR DREAM WEDA- Draw No : 58 - Draw Date :-09/12/2026
        88A 46750 46999 2500
        Total 2500
        Lottery : E30 DEAR DREAM WEDB- Draw No : 58 - Draw Date :-09/12/2026
        37A 68740 68749 300 37A 68850 68879 900
        Total 1200
        Lottery : E501 DEAR DREAM WEDC- Draw No : 58 - Draw Date :-09/12/2026
        70A 88500 88519 1000
        Total 1000
        Lottery : E502 DEAR DREAM WEDD- Draw No : 58 - Draw Date :-09/12/2026
        70A 26676 26679 400
        Total 400
        Lottery : E504 DEAR DREAM WEDE- Draw No : 58 - Draw Date :-09/12/2026
        80A 89920 89920 200
        Total 200
        Lottery : D5 DEAR REGAL WED- Draw No : 62 - Draw Date :-09/12/2026
        82G 20800 20949 750
        Total 750
        Grp From No. To No. Qty. Grp From No. To No. Qty. Grp From No. To No. Qty.
        SAHA AGENCY(PAN:)
        WEST JAGADANANDOPUR , BETHUADAHARI , BETHUADAHARI - 741126 (CID-4175)
        Stock Details For The Period 09/12/26 To 09/12/26 Page 1 of 2
        Lottery : D10 DEAR REGAL WEDA- Draw No : 62 - Draw Date :-09/12/2026
        94A 09500 09529 300
        Total 300
        Lottery : D30 DEAR REGAL WEDB- Draw No : 62 - Draw Date :-09/12/2026
        94A 67790 67794 150
        Total 150
        Lottery : D501 DEAR REGAL WEDC- Draw No : 62 - Draw Date :-09/12/2026
        95A 24550 24550 50
        Total 50
        Lottery : D502 DEAR REGAL WEDD- Draw No : 62 - Draw Date :-09/12/2026
        90A 83610 83610 100
        Total 100
        Grand Total. 17950
        """

        let items = try PurchasePDFParser.parseText(samplePDFText)
        XCTAssertEqual(items.count, 22)
        XCTAssertEqual(items.reduce(0) { $0 + $1.totalQty }, 17950)

        let zeroEvening = try XCTUnwrap(items.first { $0.groupCode == "49A" })
        XCTAssertEqual(zeroEvening.fromFormatted, "09200")
        XCTAssertEqual(zeroEvening.toFormatted, "09299")
        XCTAssertEqual(zeroEvening.seriesCount, 5)
        XCTAssertEqual(zeroEvening.drawTime, .evening)
        XCTAssertEqual(zeroEvening.drawDate, "09/12/2026")

        let d501 = try XCTUnwrap(items.first { $0.groupCode == "95A" })
        XCTAssertEqual(d501.seriesCount, 50)
        XCTAssertEqual(d501.drawTime, .day)

        // Verify glued tokens like "25072G" and "50059G" also split accurately
        let gluedText = """
        Lottery : M5 DEAR SPARK WED- Draw No : 58 - Draw Date :-09/12/2026
        72G 74400 74449 25072G 78400 78999 3000
        Total 3250
        """
        let gluedItems = try PurchasePDFParser.parseText(gluedText)
        XCTAssertEqual(gluedItems.count, 2)
        XCTAssertEqual(gluedItems[0].totalQty, 250)
        XCTAssertEqual(gluedItems[1].groupCode, "72G")
        XCTAssertEqual(gluedItems[1].totalQty, 3000)

        // Verify ValidationEngine cross-checks seamlessly against PDF-parsed stock
        let settings = AppSettings()
        let cand = ParsedTicketCandidate(
            id: UUID(), groupCode: "72G", drawTime: .morning, drawDate: "09/12/2026",
            rawStartText: "74400", rawEndText: "74415",
            spelledWordsStart: "", spelledWordsEnd: "", confidence: 0.99, notes: "", fromVerifiedByQR: true
        )
        let validated = ValidationEngine.validate(candidate: cand, stockItems: items, existingCodes: [], settings: settings)
        XCTAssertEqual(validated.entry.status, .verified)
        XCTAssertEqual(validated.entry.actualEnd, 74419)
        XCTAssertEqual(validated.entry.totalQty, 100)
    }

    func testBackTicketNoisyMatcherRejectsSingleFrontPieceSelfMatches() {
        let qrBox = CGRect(x: 0.35, y: 0.50, width: 0.07, height: 0.05)
        let peekingObs = [
            BackTicketVisionService.RecognizedObservation(
                text: "6:9:G 585:516254",
                box: CGRect(x: 0.25, y: 0.39, width: 0.22, height: 0.02),
                confidence: 0.9
            )
        ]
        let stock69G = sampleStock.first { $0.groupCode == "69G" && $0.drawDate == "30/11/2026" }
        let matched = BackTicketVisionService.findBestBackTicketFromNoisyObservations(
            observations: peekingObs,
            fromValue: 55550,
            numberWidth: 5,
            groupCode: "69G",
            knownGroups: ["69G"],
            matchingStock: stock69G,
            qrBox: qrBox
        )
        XCTAssertEqual(matched?.value, 55565)

        // Single 30-same piece (`76200` with extra digit injected from front words -> "762040") must reject self-match
        let singlePieceStock = StockItem(
            invoiceNo: "PDF", lineNo: 1, purchaseDate: "09/12/2026",
            schemeCode: "M30", drawCode: "M30", drawDate: "09/12/2026", drawNo: "58",
            groupCode: "34A", seriesNumbers: "", seriesLetters: "",
            fromNumber: 76200, toNumber: 76239, numberWidth: 5,
            totalQty: 1200, seriesCount: 30, rate: 0, amount: 0, drawTime: .morning
        )
        let singleObs = [
            BackTicketVisionService.RecognizedObservation(
                text: "3:4:A 7:6:2:04:0",
                box: CGRect(x: 0.25, y: 0.39, width: 0.22, height: 0.02),
                confidence: 0.9
            )
        ]
        let bogus = BackTicketVisionService.findBestBackTicketFromNoisyObservations(
            observations: singleObs,
            fromValue: 76200,
            numberWidth: 5,
            groupCode: "34A",
            knownGroups: ["34A"],
            matchingStock: singlePieceStock,
            qrBox: qrBox
        )
        XCTAssertNil(bogus)
    }
}
