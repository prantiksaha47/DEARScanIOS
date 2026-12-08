import SwiftUI

struct CodesListView: View {
    @EnvironmentObject private var store: AppStore

    @State private var showNewCodeSheet = false
    @State private var sweepContext: SweepDayContext? = nil
    @State private var shareFile: ShareableFile? = nil

    private var activeDayFilter: String {
        PurchaseCSVParser.normalizeDate(store.workspace.settings.activeDrawDateFilter)
    }

    private var displayedCodes: [SellerCode] {
        store.filteredSellerCodes(drawDateFilter: activeDayFilter)
    }

    private var totalLines: Int {
        displayedCodes.reduce(0) { $0 + $1.lineCount }
    }

    private var totalUnique: Int {
        displayedCodes.reduce(0) { $0 + $1.uniqueNosCount }
    }

    private var totalQty: Int {
        displayedCodes.reduce(0) { $0 + $1.totalQty }
    }

    var body: some View {
        NavigationStack {
            List {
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
                    }
                    .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 4, trailing: 16))
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                }

                // Hero Workbook Summary Card
                Section {
                    VStack(alignment: .leading, spacing: 14) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(activeDayFilter.isEmpty ? "ALL DRAW DAYS" : "DRAW DATE • \(activeDayFilter)")
                                    .font(.system(size: 11, weight: .bold))
                                    .tracking(0.8)
                                    .foregroundColor(.white.opacity(0.75))
                                Text("Workbook Ledger")
                                    .font(.system(.title3, design: .rounded).weight(.bold))
                                    .foregroundColor(.white)
                            }
                            Spacer()
                            Image(systemName: "chart.bar.doc.horizontal.fill")
                                .font(.title2)
                                .foregroundColor(.white.opacity(0.85))
                        }

                        HStack(spacing: 8) {
                            StatPill(title: "Stockists", value: "\(store.workspace.sellerCodes.count)", onDarkBackground: true)
                            StatPill(title: "Lines", value: "\(totalLines)", onDarkBackground: true)
                            StatPill(title: "Unique", value: "\(totalUnique)", onDarkBackground: true)
                            StatPill(title: "Qty", value: "\(totalQty)", onDarkBackground: true)
                        }

                        if !store.workspace.stockItems.isEmpty {
                            let stockTotal = max(1, store.totalStockTickets)
                            let assigned = store.totalAssignedTickets
                            let pct = min(100, Int((Double(assigned) / Double(stockTotal)) * 100.0))

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Text(activeDayFilter.isEmpty ? "Stock Coverage" : "\(activeDayFilter) Coverage")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(.white.opacity(0.9))
                                    Spacer()
                                    Text("\(assigned) / \(store.totalStockTickets) qty (\(pct)%)")
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundColor(.white)
                                }
                                ProgressView(value: min(1.0, Double(assigned) / Double(stockTotal)))
                                    .tint(.white)
                                    .background(Color.white.opacity(0.22))
                                    .clipShape(Capsule())
                            }
                        } else {
                            HStack(spacing: 8) {
                                Image(systemName: "doc.badge.plus")
                                    .foregroundColor(.white.opacity(0.9))
                                Text("Import a CSV or Stock PDF in the Stock tab to enable stock cross-checking.")
                                    .font(.caption)
                                    .foregroundColor(.white.opacity(0.88))
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Color.white.opacity(0.13))
                            .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
                        }
                    }
                    .padding(16)
                    .background(AppTheme.heroGradient)
                    .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                    .shadow(color: AppTheme.accent.opacity(0.24), radius: 12, x: 0, y: 6)

                    if !store.workspace.stockItems.isEmpty && !activeDayFilter.isEmpty {
                        let rem = store.remainingStockRanges(forDay: activeDayFilter)
                        if !rem.isEmpty {
                            let remQty = rem.reduce(0) { $0 + $1.totalTickets }
                            Button {
                                sweepContext = SweepDayContext(day: activeDayFilter)
                            } label: {
                                HStack(spacing: 12) {
                                    SettingIconBadge(systemName: "arrow.down.doc.fill", color: AppTheme.gold)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("Sweep \(activeDayFilter) Remaining Stock")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.primary)
                                        Text("\(rem.count) unassigned ranges • \(remQty) qty")
                                            .font(.caption.monospacedDigit())
                                            .foregroundColor(.secondary)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(AppTheme.gold)
                                }
                                .appCard(cornerRadius: 14, padding: 12)
                            }
                            .buttonStyle(.plain)
                            .padding(.top, 4)
                        }
                    }
                }
                .listRowInsets(EdgeInsets(top: 8, leading: 16, bottom: 8, trailing: 16))
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)

                // Worksheets List Section
                Section {
                    if store.workspace.sellerCodes.isEmpty {
                        VStack(spacing: 14) {
                            Image(systemName: "folder.badge.plus")
                                .font(.system(size: 36))
                                .foregroundStyle(AppTheme.heroGradient)
                            Text("Create Stockists for Worksheets")
                                .font(.headline)
                            Text("Each Stockist becomes one worksheet tab in your exported Excel workbook. Create custom Stockists or load your 14 standard Stockists.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                                .multilineTextAlignment(.center)

                            HStack(spacing: 10) {
                                Button {
                                    showNewCodeSheet = true
                                } label: {
                                    Label("New Stockist", systemImage: "plus")
                                        .frame(maxWidth: .infinity)
                                }
                                .buttonStyle(.borderedProminent)
                                .tint(AppTheme.accent)

                                Button("14 Preset Stockists") {
                                    store.loadDefaultSellerPresetCodes()
                                }
                                .buttonStyle(.bordered)
                            }
                        }
                        .frame(maxWidth: .infinity)
                        .appCard(cornerRadius: 18, padding: 20)
                        .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 8, trailing: 16))
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    } else {
                        ForEach(displayedCodes) { code in
                            let codeDone = code.isDone(forDay: activeDayFilter)
                            ZStack {
                                NavigationLink {
                                    CodeDetailView(codeId: code.id)
                                } label: {
                                    EmptyView()
                                }
                                .opacity(0)

                                HStack(spacing: 13) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 13, style: .continuous)
                                            .fill(codeDone ? Color.green.opacity(0.14) : AppTheme.softAccent)
                                            .frame(width: 48, height: 48)
                                        Text(code.code)
                                            .font(.system(.headline, design: .monospaced).weight(.bold))
                                            .foregroundColor(codeDone ? Color(red: 0.10, green: 0.60, blue: 0.32) : AppTheme.accent)
                                    }

                                    VStack(alignment: .leading, spacing: 4) {
                                        HStack(spacing: 6) {
                                            Text(code.displayTitle)
                                                .font(.subheadline.weight(.semibold))
                                                .foregroundColor(.primary)
                                                .lineLimit(1)
                                            if codeDone {
                                                Image(systemName: "checkmark.seal.fill")
                                                    .font(.caption)
                                                    .foregroundColor(.green)
                                            }
                                        }
                                        HStack(spacing: 8) {
                                            Label("\(code.lineCount) lines", systemImage: "list.bullet")
                                            Text("•")
                                            Text("\(code.uniqueNosCount) unique")
                                        }
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                    }

                                    Spacer()

                                    VStack(alignment: .trailing, spacing: 1) {
                                        Text("\(code.totalQty)")
                                            .font(.system(.headline, design: .rounded).weight(.bold).monospacedDigit())
                                            .foregroundColor(.primary)
                                        Text("QTY")
                                            .font(.system(size: 9, weight: .bold))
                                            .tracking(0.6)
                                            .foregroundColor(.secondary)
                                    }

                                    Image(systemName: "chevron.right")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(Color(.tertiaryLabel))
                                }
                                .appCard(cornerRadius: 15, padding: 12)
                            }
                            .listRowInsets(EdgeInsets(top: 5, leading: 16, bottom: 5, trailing: 16))
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                        .onDelete(perform: store.deleteCodes)
                    }
                } header: {
                    HStack {
                        Text("Stockists")
                            .font(.subheadline.weight(.bold))
                            .foregroundColor(.primary)
                            .textCase(nil)
                        Spacer()
                        if !store.workspace.sellerCodes.isEmpty {
                            Button("+ Preset Stockists") {
                                store.loadDefaultSellerPresetCodes()
                            }
                            .font(.caption.weight(.semibold))
                            .textCase(nil)
                        }
                    }
                }
            }
            .listStyle(.plain)
            .scrollContentBackground(.hidden)
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Stockist")
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Menu {
                        if !activeDayFilter.isEmpty {
                            Button {
                                if let url = store.generateExcelFile(drawDateFilter: activeDayFilter) {
                                    shareFile = ShareableFile(url: url)
                                }
                            } label: {
                                Label("Export \(activeDayFilter) (.xlsx)", systemImage: "tablecells")
                            }

                            Button {
                                if let url = store.generateCSVFile(drawDateFilter: activeDayFilter) {
                                    shareFile = ShareableFile(url: url)
                                }
                            } label: {
                                Label("Export \(activeDayFilter) (.csv)", systemImage: "doc.plaintext")
                            }

                            Divider()
                        }

                        Button {
                            if let url = store.generateExcelFile(drawDateFilter: nil) {
                                shareFile = ShareableFile(url: url)
                            }
                        } label: {
                            Label("Export All Days (.xlsx)", systemImage: "tablecells")
                        }

                        Button {
                            if let url = store.generateCSVFile(drawDateFilter: nil) {
                                shareFile = ShareableFile(url: url)
                            }
                        } label: {
                            Label("Export All Days (.csv)", systemImage: "doc.plaintext")
                        }
                    } label: {
                        Label("Export", systemImage: "square.and.arrow.up")
                    }
                    .disabled(store.workspace.sellerCodes.isEmpty)
                }

                ToolbarItem(placement: .topBarTrailing) {
                    Button {
                        showNewCodeSheet = true
                    } label: {
                        Image(systemName: "plus.circle.fill")
                            .font(.title3)
                    }
                }
            }
            .sheet(isPresented: $showNewCodeSheet) {
                NewCodeSheet()
            }
            .sheet(item: $sweepContext) { ctx in
                SweepRemainingStockSheet(day: ctx.day)
            }
            .sheet(item: $shareFile) { file in
                ShareSheet(activityItems: [file.url])
            }
        }
    }
}

struct NewCodeSheet: View {
    @EnvironmentObject private var store: AppStore
    @Environment(\.dismiss) private var dismiss

    @State private var codeText: String = ""
    @State private var stockistName: String = ""

    var body: some View {
        NavigationStack {
            Form {
                Section("New Seller / Worksheet Code") {
                    TextField("Code (e.g. BI, A, MS)", text: $codeText)
                        .textInputAutocapitalization(.characters)
                    TextField("Stockist Name (e.g. BI BISWAJIT DAS)", text: $stockistName)
                        .textInputAutocapitalization(.characters)
                }

                Section {
                    Text("Each Code gets its own worksheet tab in the exported Excel workbook and shows up in the Summary sheet.")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("Create Stockist")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Create") {
                        if store.createCode(code: codeText, stockistName: stockistName) != nil {
                            dismiss()
                        }
                    }
                    .fontWeight(.semibold)
                    .disabled(codeText.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
        }
    }
}
