import SwiftUI
import UniformTypeIdentifiers

struct StockView: View {
    @EnvironmentObject private var store: AppStore

    @State private var showCSVImporter = false
    @State private var showPDFImporter = false
    @State private var showPasteCSVSheet = false
    @State private var sweepContext: SweepDayContext? = nil
    @State private var searchText = ""
    @State private var mode: StockDisplayMode = .all

    enum StockDisplayMode: String, CaseIterable, Identifiable {
        case all = "All Stock"
        case remaining = "Remaining"

        var id: String { rawValue }
    }

    private var filteredAllStock: [StockItem] {
        let base = store.filteredStockItems
        guard !searchText.isEmpty else { return base }
        let q = searchText.uppercased()
        return base.filter {
            $0.groupCode.uppercased().contains(q) ||
            $0.schemeCode.uppercased().contains(q) ||
            $0.fromFormatted.contains(q) ||
            $0.toFormatted.contains(q)
        }
    }

    private var filteredRemaining: [RemainingStockRange] {
        let base = store.remainingStockRanges
        guard !searchText.isEmpty else { return base }
        let q = searchText.uppercased()
        return base.filter {
            $0.stockItem.groupCode.uppercased().contains(q) ||
            $0.typeCode.uppercased().contains(q) ||
            $0.fromFormatted.contains(q) ||
            $0.toFormatted.contains(q)
        }
    }

    private var groupedAllStock: [(date: String, items: [StockItem], totalQty: Int)] {
        let dict = Dictionary(grouping: filteredAllStock) { $0.drawDate.isEmpty ? "No Date" : $0.drawDate }
        let sortedDates = DrawDateSort.sort(Array(dict.keys))
        return sortedDates.map { date in
            let items = dict[date] ?? []
            let qty = items.reduce(0) { $0 + $1.totalQty }
            return (date, items, qty)
        }
    }

    private var groupedRemaining: [(date: String, items: [RemainingStockRange], totalQty: Int)] {
        let dict = Dictionary(grouping: filteredRemaining) { $0.stockItem.drawDate.isEmpty ? "No Date" : $0.stockItem.drawDate }
        let sortedDates = DrawDateSort.sort(Array(dict.keys))
        return sortedDates.map { date in
            let items = dict[date] ?? []
            let qty = items.reduce(0) { $0 + $1.totalTickets }
            return (date, items, qty)
        }
    }

    private var isPDFSource: Bool {
        store.workspace.stockFileName.lowercased().hasSuffix(".pdf")
    }

    var body: some View {
        NavigationStack {
            List {
                // Top Import & Summary Card
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack(spacing: 10) {
                            importCardButton(
                                title: "Import CSV",
                                subtitle: "purchase.csv",
                                icon: "tablecells.badge.ellipsis",
                                color: AppTheme.accent
                            ) {
                                showCSVImporter = true
                            }

                            importCardButton(
                                title: "Import PDF",
                                subtitle: "Stock Details",
                                icon: "doc.richtext.fill",
                                color: Color(red: 0.31, green: 0.34, blue: 0.82)
                            ) {
                                showPDFImporter = true
                            }
                        }

                        HStack(spacing: 10) {
                            Button {
                                showPasteCSVSheet = true
                            } label: {
                                Label("Paste CSV Text", systemImage: "doc.on.clipboard")
                                    .font(.caption.weight(.semibold))
                                    .frame(maxWidth: .infinity)
                                    .padding(.vertical, 8)
                            }
                            .buttonStyle(.bordered)

                            if !store.workspace.stockItems.isEmpty {
                                Button(role: .destructive) {
                                    store.clearPurchaseStock()
                                } label: {
                                    Label("Clear Stock", systemImage: "trash")
                                        .font(.caption.weight(.semibold))
                                        .padding(.vertical, 8)
                                }
                                .buttonStyle(.bordered)
                            }
                        }

                        if !store.workspace.stockItems.isEmpty {
                            Divider()

                            HStack(spacing: 8) {
                                Image(systemName: isPDFSource ? "doc.richtext.fill" : "doc.text.fill")
                                    .foregroundColor(isPDFSource ? Color(red: 0.31, green: 0.34, blue: 0.82) : AppTheme.accent)
                                Text(store.workspace.stockFileName)
                                    .font(.caption.weight(.semibold))
                                    .lineLimit(1)
                                Spacer()
                                Text("\(store.filteredStockItems.count) rows")
                                    .font(.caption.weight(.semibold).monospacedDigit())
                                    .foregroundColor(.secondary)
                            }

                            HStack(spacing: 8) {
                                StatPill(title: "Purchased", value: "\(store.totalStockTickets)")
                                StatPill(title: "Assigned", value: "\(store.totalAssignedTickets)")
                                let rem = store.remainingStockRanges.reduce(0) { $0 + $1.totalTickets }
                                StatPill(title: "Remaining", value: "\(rem)")
                            }
                        }
                    }
                    .appCard(cornerRadius: 18, padding: 14)
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                if !store.availableDrawDates.isEmpty {
                    Section {
                        DrawDateChipsBar(
                            dates: store.availableDrawDates,
                            selectedDate: Binding(
                                get: { store.workspace.settings.activeDrawDateFilter },
                                set: { newVal in
                                    store.workspace.settings.activeDrawDateFilter = newVal
                                    store.save()
                                }
                            )
                        )
                    } header: {
                        Text("Select Day (\(store.availableDrawDates.count) days)")
                            .font(.caption.weight(.semibold))
                            .foregroundColor(.secondary)
                            .textCase(nil)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                if !store.workspace.stockItems.isEmpty {
                    Section {
                        Picker("Mode", selection: $mode) {
                            ForEach(StockDisplayMode.allCases) { m in
                                Text(m.rawValue).tag(m)
                            }
                        }
                        .pickerStyle(.segmented)
                    }
                    .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 8, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)

                    if mode == .all {
                        ForEach(groupedAllStock, id: \.date) { dayGroup in
                            Section {
                                ForEach(dayGroup.items) { item in
                                    let typeCode = store.workspace.settings.typeMapping.typeCode(
                                        for: item.drawTime,
                                        groupCode: item.groupCode,
                                        seriesCount: item.seriesCount
                                    )
                                    HStack(spacing: 12) {
                                        TypeCodeBadge(typeCode: typeCode)

                                        VStack(alignment: .leading, spacing: 3) {
                                            HStack(spacing: 6) {
                                                Text(item.groupCode)
                                                    .font(.subheadline.weight(.bold).monospaced())
                                                Text("\(item.fromFormatted) – \(item.toFormatted)")
                                                    .font(.subheadline.weight(.medium).monospacedDigit())
                                            }
                                            Text("\(item.schemeCode) • \(item.seriesCount) series • \(item.uniqueCount) nos")
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                                .lineLimit(1)
                                        }

                                        Spacer()

                                        Text("\(item.totalQty)")
                                            .font(.subheadline.weight(.bold).monospacedDigit())
                                            .foregroundColor(.primary)
                                    }
                                    .padding(.vertical, 3)
                                }
                            } header: {
                                HStack {
                                    Text(dayGroup.date)
                                        .font(.subheadline.weight(.bold))
                                        .foregroundColor(.primary)
                                    Spacer()
                                    Text("\(dayGroup.items.count) rows • \(dayGroup.totalQty) qty")
                                        .font(.caption.weight(.medium).monospacedDigit())
                                }
                                .textCase(nil)
                            }
                        }
                    } else {
                        if groupedRemaining.isEmpty {
                            Section {
                                HStack(spacing: 10) {
                                    Image(systemName: "checkmark.seal.fill")
                                        .font(.title3)
                                        .foregroundColor(.green)
                                    Text("All stock in this filter has been assigned!")
                                        .font(.subheadline.weight(.semibold))
                                        .foregroundColor(.green)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.vertical, 6)
                            }
                        } else {
                            ForEach(groupedRemaining, id: \.date) { dayGroup in
                                Section {
                                    ForEach(dayGroup.items) { rem in
                                        HStack(spacing: 12) {
                                            TypeCodeBadge(typeCode: rem.typeCode)

                                            VStack(alignment: .leading, spacing: 3) {
                                                HStack(spacing: 6) {
                                                    Text(rem.stockItem.groupCode)
                                                        .font(.subheadline.weight(.bold).monospaced())
                                                    Text("\(rem.fromFormatted) – \(rem.toFormatted)")
                                                        .font(.subheadline.weight(.medium).monospacedDigit())
                                                }
                                                Text("\(rem.uniqueCount) nos × \(rem.stockItem.seriesCount) series")
                                                    .font(.caption)
                                                    .foregroundColor(.secondary)
                                            }

                                            Spacer()

                                            Text("\(rem.totalTickets)")
                                                .font(.subheadline.weight(.bold).monospacedDigit())
                                                .foregroundColor(AppTheme.gold)
                                        }
                                        .padding(.vertical, 3)
                                    }

                                    if dayGroup.date != "No Date" {
                                        Button {
                                            sweepContext = SweepDayContext(day: dayGroup.date)
                                        } label: {
                                            HStack {
                                                Label("Sweep \(dayGroup.date) Remaining (\(dayGroup.totalQty) qty) → Stockist", systemImage: "arrow.down.doc.fill")
                                                    .font(.subheadline.weight(.semibold))
                                                Spacer()
                                                Image(systemName: "chevron.right")
                                                    .font(.caption)
                                            }
                                            .foregroundColor(AppTheme.gold)
                                            .padding(.vertical, 4)
                                        }
                                    }
                                } header: {
                                    HStack {
                                        Text(dayGroup.date)
                                            .font(.subheadline.weight(.bold))
                                            .foregroundColor(.primary)
                                        Spacer()
                                        Text("\(dayGroup.items.count) ranges • \(dayGroup.totalQty) qty")
                                            .font(.caption.weight(.medium).monospacedDigit())
                                    }
                                    .textCase(nil)
                                }
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .searchable(text: $searchText, prompt: "Search group or ticket number")
            .navigationTitle("Stock")
        }
        .sheet(isPresented: $showCSVImporter) {
            StockDocumentPicker(contentTypes: [.item]) { url in
                store.importStockFile(from: url)
            }
        }
        .sheet(isPresented: $showPDFImporter) {
            StockDocumentPicker(contentTypes: [.pdf]) { url in
                store.importStockFile(from: url)
            }
        }
        .sheet(isPresented: $showPasteCSVSheet) {
            PasteCSVSheet()
        }
        .sheet(item: $sweepContext) { ctx in
            SweepRemainingStockSheet(day: ctx.day)
        }
    }

    private func importCardButton(
        title: String,
        subtitle: String,
        icon: String,
        color: Color,
        action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .font(.headline.weight(.semibold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(color.gradient)
                    .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))

                VStack(alignment: .leading, spacing: 1) {
                    Text(title)
                        .font(.subheadline.weight(.bold))
                        .foregroundColor(.primary)
                    Text(subtitle)
                        .font(.caption2)
                        .foregroundColor(.secondary)
                }

                Spacer(minLength: 0)
            }
            .padding(10)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(color.opacity(0.09))
            .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 13, style: .continuous)
                    .stroke(color.opacity(0.22), lineWidth: 1)
            )
        }
        .buttonStyle(.plain)
    }
}

private struct PasteCSVSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss
    @State private var csvText: String = ""

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 10) {
                Text("Paste the contents of purchase.csv below:")
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .padding(.horizontal)

                TextEditor(text: $csvText)
                    .font(.caption.monospaced())
                    .padding(8)
                    .overlay(
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .stroke(Color.secondary.opacity(0.25))
                    )
                    .padding(.horizontal)
            }
            .padding(.top, 8)
            .navigationTitle("Paste CSV")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Import") {
                        do {
                            try store.importPurchaseCSV(content: csvText, fileName: "pasted_purchase.csv")
                            dismiss()
                        } catch {
                            store.alertMessage = error.localizedDescription
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(csvText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }
}
