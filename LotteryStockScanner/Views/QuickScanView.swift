import PhotosUI
import SwiftUI

struct QuickScanView: View {
    @EnvironmentObject private var store: AppStore

    @State private var selectedPhotoItems: [PhotosPickerItem] = []
    @State private var showCamera = false
    @State private var activePayload: PendingScanPayload? = nil
    @State private var queue: [PendingScanPayload] = []
    @State private var showNewCodeSheet = false

    private var selectedCode: SellerCode? {
        store.activeCode
    }

    private var activeDayFilter: String {
        PurchaseCSVParser.normalizeDate(store.workspace.settings.activeDrawDateFilter)
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    // 1. Active Day Selection
                    if !store.availableDrawDates.isEmpty {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Label("Active Draw Date", systemImage: "calendar.badge.clock")
                                    .font(.subheadline.weight(.bold))
                                    .foregroundColor(.primary)
                                Spacer()
                                Text("\(store.availableDrawDates.count) days")
                                    .font(.caption)
                                    .foregroundColor(.secondary)
                            }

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
                        .appCard()
                    }

                    // 2. Target Stockist
                    VStack(alignment: .leading, spacing: 12) {
                        HStack {
                            Label("Target Stockist", systemImage: "folder.fill")
                                .font(.subheadline.weight(.bold))
                            Spacer()
                            Button {
                                showNewCodeSheet = true
                            } label: {
                                Label("New Stockist", systemImage: "plus")
                                    .font(.caption.weight(.semibold))
                            }
                        }

                        if store.workspace.sellerCodes.isEmpty {
                            Button {
                                showNewCodeSheet = true
                            } label: {
                                HStack {
                                    Image(systemName: "plus.circle.fill")
                                    Text("Create Your First Stockist")
                                        .fontWeight(.semibold)
                                    Spacer()
                                }
                                .padding(14)
                                .background(AppTheme.softAccent)
                                .foregroundColor(AppTheme.accent)
                                .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                            }
                            .buttonStyle(.plain)
                        } else {
                            Menu {
                                ForEach(store.workspace.sellerCodes) { code in
                                    let count = store.filteredEntries(for: code, drawDateFilter: activeDayFilter).count
                                    Button {
                                        store.workspace.selectedCodeId = code.id
                                        store.save()
                                    } label: {
                                        if code.id == selectedCode?.id {
                                            Label("\(code.code) — \(code.displayTitle) (\(count) lines)", systemImage: "checkmark")
                                        } else {
                                            Text("\(code.code) — \(code.displayTitle) (\(count) lines)")
                                        }
                                    }
                                }
                            } label: {
                                HStack(spacing: 12) {
                                    ZStack {
                                        RoundedRectangle(cornerRadius: 11, style: .continuous)
                                            .fill(AppTheme.softAccent)
                                            .frame(width: 44, height: 44)
                                        Text(selectedCode?.code ?? "--")
                                            .font(.headline.monospaced())
                                            .foregroundColor(AppTheme.accent)
                                    }

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(selectedCode?.displayTitle ?? "Select Stockist")
                                            .font(.subheadline.weight(.semibold))
                                            .foregroundColor(.primary)
                                        if let selectedCode {
                                            let count = store.filteredEntries(for: selectedCode, drawDateFilter: activeDayFilter).count
                                            Text("\(count) saved lines" + (activeDayFilter.isEmpty ? "" : " on \(activeDayFilter)"))
                                                .font(.caption)
                                                .foregroundColor(.secondary)
                                        }
                                    }

                                    Spacer()

                                    Image(systemName: "chevron.up.chevron.down")
                                        .font(.caption.weight(.semibold))
                                        .foregroundColor(AppTheme.accent)
                                        .padding(8)
                                        .background(AppTheme.softAccent)
                                        .clipShape(Circle())
                                }
                                .padding(10)
                                .background(Color(.tertiarySystemGroupedBackground))
                                .clipShape(RoundedRectangle(cornerRadius: 13, style: .continuous))
                            }
                        }
                    }
                    .appCard()

                    // 3. Scan / Photo Capture Cards
                    VStack(spacing: 12) {
                        Button {
                            showCamera = true
                        } label: {
                            HStack(spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(Color.white.opacity(0.18))
                                        .frame(width: 52, height: 52)
                                    Image(systemName: "camera.viewfinder")
                                        .font(.title2.weight(.semibold))
                                        .foregroundColor(.white)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Take Photo with Camera")
                                        .font(.headline)
                                        .foregroundColor(.white)
                                    Text("Reads front QR codes & peeking back tickets")
                                        .font(.caption)
                                        .foregroundColor(.white.opacity(0.82))
                                }

                                Spacer()

                                Image(systemName: "arrow.right.circle.fill")
                                    .font(.title3)
                                    .foregroundColor(.white.opacity(0.9))
                            }
                            .padding(16)
                            .background(AppTheme.heroGradient)
                            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
                            .shadow(color: AppTheme.accent.opacity(0.28), radius: 10, x: 0, y: 5)
                            .opacity(selectedCode == nil ? 0.5 : 1.0)
                        }
                        .buttonStyle(.plain)
                        .disabled(selectedCode == nil)

                        PhotosPicker(
                            selection: $selectedPhotoItems,
                            maxSelectionCount: 15,
                            matching: .images
                        ) {
                            HStack(spacing: 14) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                                        .fill(AppTheme.softAccent)
                                        .frame(width: 52, height: 52)
                                    Image(systemName: "photo.stack.fill")
                                        .font(.title3.weight(.semibold))
                                        .foregroundColor(AppTheme.accent)
                                }

                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Choose Photos from Library")
                                        .font(.headline)
                                        .foregroundColor(.primary)
                                    Text("Batch select up to 15 ticket stack photos")
                                        .font(.caption)
                                        .foregroundColor(.secondary)
                                }

                                Spacer()

                                Image(systemName: "chevron.right")
                                    .font(.caption.weight(.semibold))
                                    .foregroundColor(.secondary)
                            }
                            .appCard(cornerRadius: 18, padding: 14)
                            .opacity(selectedCode == nil ? 0.5 : 1.0)
                        }
                        .disabled(selectedCode == nil)
                    }

                    // 4. Pipeline Info Card
                    VStack(alignment: .leading, spacing: 12) {
                        Text("RECOGNITION & SAFETY PIPELINE")
                            .font(.system(size: 11, weight: .bold))
                            .tracking(0.8)
                            .foregroundColor(.secondary)

                        let useGemini = !store.workspace.settings.geminiApiKey.isEmpty && store.workspace.settings.preferGeminiWhenKeyPresent
                        pipelineRow(
                            icon: useGemini ? "brain.head.profile" : "qrcode.viewfinder",
                            color: AppTheme.accent,
                            title: useGemini ? "Gemini Vision + Offline QR Engine" : "Offline QR + Back-Ticket Vision",
                            subtitle: useGemini
                                ? "QR anchors + \(store.workspace.settings.geminiModel) with Apple Vision fallback"
                                : "QR extracts exact From no.; zoomed Vision OCR reads peeking To no."
                        )

                        Divider()

                        pipelineRow(
                            icon: "plus.forwardslash.minus",
                            color: Color(red: 0.88, green: 0.46, blue: 0.06),
                            title: "+4 & +1 End-Digit Rules",
                            subtitle: "Auto-applies +4 for 5-same stacks and +1 for 10-same stacks"
                        )

                        Divider()

                        pipelineRow(
                            icon: "hand.raised.fill",
                            color: .red,
                            title: "Hard Overlap Barrier",
                            subtitle: "Blocks duplicate ticket ranges across every Stockist"
                        )
                    }
                    .appCard()
                }
                .padding(16)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Quick Scan")
            .onChange(of: selectedPhotoItems) { newItems in
                guard !newItems.isEmpty else { return }
                Task {
                    await processPickedPhotos(newItems)
                    selectedPhotoItems = []
                }
            }
            .sheet(isPresented: $showCamera) {
                CameraImagePicker { captured in
                    Task { await processImage(captured) }
                }
            }
            .sheet(isPresented: $showNewCodeSheet) {
                NewCodeSheet()
            }
            .sheet(item: $activePayload, onDismiss: {
                if activePayload == nil && !queue.isEmpty {
                    activePayload = queue.removeFirst()
                }
            }) { payload in
                if let targetId = selectedCode?.id {
                    ScanReviewSheet(
                        targetCodeId: targetId,
                        image: payload.image,
                        photoId: payload.photoId,
                        photoFilename: payload.photoFilename,
                        parserUsed: payload.outcome.parserUsed,
                        drawDateDetected: payload.outcome.drawDateDetected,
                        fallbackNote: payload.outcome.fallbackNote,
                        initialItems: payload.validated
                    )
                }
            }
        }
    }

    private func pipelineRow(icon: String, color: Color, title: String, subtitle: String) -> some View {
        HStack(alignment: .top, spacing: 12) {
            SettingIconBadge(systemName: icon, color: color)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(subtitle)
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
        }
    }

    private func processPickedPhotos(_ items: [PhotosPickerItem]) async {
        for item in items {
            if let data = try? await item.loadTransferable(type: Data.self),
               let img = UIImage(data: data) {
                await processImage(img)
            }
        }
    }

    private func processImage(_ image: UIImage) async {
        if let result = await store.parseImage(image) {
            let payload = PendingScanPayload(
                image: image,
                photoId: result.photoId,
                photoFilename: result.filename,
                outcome: result.outcome,
                validated: result.validated
            )
            if activePayload == nil {
                activePayload = payload
            } else {
                queue.append(payload)
            }
        }
    }
}
