# DEARScan

**DEARScan** is an iOS/iPadOS SwiftUI app for scanning Nagaland State DEAR lottery ticket stacks, cross-checking against master purchased stock (`purchase.csv` or Stock Details `.pdf`), tracking Stockist allocations with overlap protection, and exporting formatted `.xlsx` / `.csv` workbooks.

## Key Features
- **QR + Back-Ticket Scanning**: Decodes front-ticket QR payloads (`Group`, `From`, `Draw Date`, `Draw Time`) with multi-tile `Vision` barcode detection and reads the peeking back ticket (`To`) using CoreImage-enhanced grayscale crops + `en-US` Apple Vision OCR (or optional Gemini Vision).
- **Single-Piece Handling**: Automatically falls back to `To = From` when scanning standalone tickets without a back sheet.
- **Floating Block Preview**: While manually editing any ticket field in Review or Stockist Edit, a pinned cropped preview of that exact ticket block floats above the keyboard.
- **CSV & PDF Stock Import**: Supports both `purchase.csv` and multi-page Stock Details `.pdf` reports (`PDFKit` + Vision OCR fallback), with per-day isolation and Remaining Stock sweeping.
- **Deterministic Business Rules & Overlap Barrier**: Applies configurable `+4` (5-same) and `+1` (10-same) end-digit rules and prevents duplicate ticket ranges across all Stockists.
- **Excel (.xlsx) & CSV Export**: Generates native multi-worksheet `.xlsx` workbooks (`Summary` + one tab per Stockist) and `.csv` exports.

## Requirements
- Xcode 15+
- iOS 16.0+ device

## Build
Open `LotteryStockScanner.xcodeproj` in Xcode, select your iOS device target, and run (`⌘R`).
