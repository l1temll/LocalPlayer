import SwiftUI

struct ManageOfflineView: View {
    @Environment(\.bottomScrollClearance) private var bottomScrollClearance
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var downloads: DownloadManager
    @EnvironmentObject private var theme: ThemeManager

    private struct OfflineTrackEntry: Identifiable, Sendable {
        let track: Track
        let bytes: Int64
        var id: String { track.id }
    }

    @State private var entries: [OfflineTrackEntry] = []
    @State private var totalBytes: Int64 = 0
    @State private var localBytes: Int64 = 0
    @State private var localCount: Int = 0
    @State private var isLoading: Bool = true
    @State private var isSelecting: Bool = false
    @State private var selectedIDs: Set<String> = []
    @State private var showDeleteAllConfirm: Bool = false
    @State private var reloadTask: Task<Void, Never>?
    @State private var reloadToken = UUID()

    private var selectedBytes: Int64 {
        entries.filter { selectedIDs.contains($0.id) }.reduce(0) { $0 + $1.bytes }
    }

    var body: some View {
        ZStack {
            theme.backgroundColor.ignoresSafeArea()

            if isLoading && entries.isEmpty && localCount == 0 {
                ProgressView("Подсчёт размеров...")
                    .tint(theme.accentColor)
            } else {
                List {
                    Section {
                        VStack(alignment: .leading, spacing: 8) {
                            HStack {
                                VStack(alignment: .leading, spacing: 3) {
                                    Text("Загрузки: \(entries.count) треков")
                                        .font(.headline)
                                        .foregroundStyle(theme.primaryTextColor)
                                    Text("Занято загрузками: \(StorageManager.formatBytes(totalBytes))")
                                        .font(.caption)
                                        .foregroundStyle(.secondary)
                                    if localCount > 0 {
                                        Text("Локальные файлы: \(localCount) (\(StorageManager.formatBytes(localBytes)))")
                                            .font(.caption2)
                                            .foregroundStyle(.secondary)
                                    }
                                }
                                Spacer()
                            }

                            if !entries.isEmpty {
                                if isSelecting {
                                    HStack(spacing: 10) {
                                        Button(selectedIDs.count == entries.count ? "Снять все" : "Выбрать все") {
                                            if selectedIDs.count == entries.count {
                                                selectedIDs.removeAll()
                                            } else {
                                                selectedIDs = Set(entries.map(\.id))
                                            }
                                        }
                                        .font(.caption.weight(.semibold))
                                        .padding(.horizontal, 12)
                                        .padding(.vertical, 8)
                                        .background(theme.elevatedColor, in: RoundedRectangle(cornerRadius: 10, style: .continuous))

                                        Button(role: .destructive) {
                                            deleteSelected()
                                        } label: {
                                            Text("Удалить выбранные загрузки (\(selectedIDs.count)) • \(StorageManager.formatBytes(selectedBytes))")
                                                .font(.caption.weight(.semibold))
                                                .lineLimit(1)
                                                .minimumScaleFactor(0.8)
                                                .frame(maxWidth: .infinity)
                                                .padding(.vertical, 8)
                                                .padding(.horizontal, 10)
                                                .background(
                                                    selectedIDs.isEmpty ? Color.gray.opacity(0.2) : theme.dangerColor.opacity(0.22),
                                                    in: RoundedRectangle(cornerRadius: 10, style: .continuous)
                                                )
                                                .foregroundStyle(selectedIDs.isEmpty ? .secondary : theme.dangerColor)
                                        }
                                        .disabled(selectedIDs.isEmpty)
                                    }
                                } else {
                                    Button(role: .destructive) {
                                        showDeleteAllConfirm = true
                                    } label: {
                                        Label("Удалить всю загруженную музыку (\(StorageManager.formatBytes(totalBytes)))", systemImage: "trash")
                                            .font(.caption.weight(.semibold))
                                            .frame(maxWidth: .infinity)
                                            .padding(.vertical, 10)
                                            .background(theme.dangerColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                                            .foregroundStyle(theme.dangerColor)
                                    }
                                    .buttonStyle(.plain)
                                }
                            }
                        }
                        .padding(14)
                        .lplayCalmSurface(cornerRadius: 16)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                    }

                    if entries.isEmpty {
                        Section {
                            VStack(spacing: 8) {
                                Image(systemName: "arrow.down.circle")
                                    .font(.largeTitle)
                                    .foregroundStyle(.secondary)
                                Text("Загруженных треков нет")
                                    .font(.headline)
                                    .foregroundStyle(theme.primaryTextColor)
                                Text("Скачанные треки будут отображаться здесь от самых тяжёлых к лёгким.")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .multilineTextAlignment(.center)
                            }
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 32)
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                        }
                    } else {
                        Section("По размеру (от тяжёлых к лёгким)") {
                            ForEach(entries) { entry in
                                HStack(spacing: 12) {
                                    if isSelecting {
                                        Image(systemName: selectedIDs.contains(entry.id) ? "checkmark.circle.fill" : "circle")
                                            .font(.system(size: 20))
                                            .foregroundStyle(selectedIDs.contains(entry.id) ? theme.accentColor : .secondary)
                                    }

                                    ArtworkView(track: entry.track, cornerRadius: 8, size: 44)

                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(entry.track.title)
                                            .font(.system(size: 14, weight: .semibold))
                                            .foregroundStyle(theme.primaryTextColor)
                                            .lineLimit(1)
                                        Text("\(entry.track.artist) • \(entry.track.format.isEmpty ? entry.track.sourceBadge : entry.track.format)")
                                            .font(.caption)
                                            .foregroundStyle(.secondary)
                                            .lineLimit(1)
                                    }

                                    Spacer()

                                    Text(StorageManager.formatBytes(entry.bytes))
                                        .font(.caption.weight(.semibold).monospacedDigit())
                                        .foregroundStyle(theme.secondaryTextColor)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture {
                                    guard isSelecting else { return }
                                    if selectedIDs.contains(entry.id) {
                                        selectedIDs.remove(entry.id)
                                    } else {
                                        selectedIDs.insert(entry.id)
                                    }
                                }
                                .listRowBackground(Color.clear)
                                .listRowSeparatorTint(Color.white.opacity(0.08))
                                .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                                    Button(role: .destructive) {
                                        deleteSingle(entry)
                                    } label: {
                                        Label("Удалить загрузку", systemImage: "trash")
                                    }
                                }
                            }
                        }
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .contentMargins(.bottom, bottomScrollClearance, for: .scrollContent)
            }
        }
        .navigationTitle("Управление памятью")
        .navigationBarTitleDisplayMode(.inline)
        .trackPushedDetail(container)
        .toolbar {
            if !entries.isEmpty {
                ToolbarItem(placement: .topBarTrailing) {
                    Button(isSelecting ? "Отмена" : "Выбрать") {
                        isSelecting.toggle()
                        if !isSelecting { selectedIDs.removeAll() }
                    }
                    .fontWeight(.semibold)
                }
            }
        }
        .confirmationDialog(
            "Удалить всю загруженную музыку?",
            isPresented: $showDeleteAllConfirm,
            titleVisibility: .visible
        ) {
            Button("Удалить (\(StorageManager.formatBytes(totalBytes)))", role: .destructive) {
                entries = []
                totalBytes = 0
                isSelecting = false
                selectedIDs.removeAll()
                Task {
                    let res = await downloads.removeAllOfflineCopies()
                    container.showToast("Удалено загрузок: \(res.count) (освобождено \(StorageManager.formatBytes(res.freedBytes)))")
                }
            }
            Button("Отмена", role: .cancel) {}
        } message: {
            Text("Освободится \(StorageManager.formatBytes(totalBytes)). Треки останутся в плейлистах и избранном; локально импортированные файлы не будут затронуты.")
        }
        .onAppear {
            reloadEntries()
        }
        .onDisappear {
            reloadTask?.cancel()
        }
        .onChange(of: container.offlineTracksCount) { _, newCount in
            guard newCount != entries.count + localCount else { return }
            reloadEntries()
        }
    }

    private func reloadEntries() {
        reloadTask?.cancel()
        let token = UUID()
        reloadToken = token
        isLoading = true
        reloadTask = Task.detached(priority: .utility) {
            guard !Task.isCancelled else { return }
            let all = DatabaseManager.shared.fetchAllTracks().filter { $0.isAvailableOffline }
            guard !Task.isCancelled else { return }
            var streamEntries: [OfflineTrackEntry] = []
            var streamSum: Int64 = 0
            var locCount = 0
            var locBytes: Int64 = 0

            for track in all {
                let bytes = DownloadManager.diskBytesForTrack(track)
                if track.sourceID != "local" {
                    streamEntries.append(OfflineTrackEntry(track: track, bytes: bytes))
                    streamSum += bytes
                } else {
                    locCount += 1
                    locBytes += bytes
                }
            }
            streamEntries.sort { $0.bytes > $1.bytes }
            guard !Task.isCancelled else { return }
            await MainActor.run {
                guard !Task.isCancelled, reloadToken == token else { return }
                entries = streamEntries
                totalBytes = streamSum
                localCount = locCount
                localBytes = locBytes
                isLoading = false
                if entries.isEmpty {
                    isSelecting = false
                    selectedIDs.removeAll()
                }
            }
        }
    }

    private func deleteSingle(_ entry: OfflineTrackEntry) {
        entries.removeAll { $0.id == entry.id }
        totalBytes = max(0, totalBytes - entry.bytes)
        selectedIDs.remove(entry.id)
        if entries.isEmpty {
            isSelecting = false
        }
        downloads.removeOfflineCopy(for: entry.track)
        container.showToast("Загрузка удалена (\(StorageManager.formatBytes(entry.bytes)))")
    }

    private func deleteSelected() {
        let targetIDs = selectedIDs
        let targets = entries.filter { targetIDs.contains($0.id) }.map(\.track)
        guard !targets.isEmpty else { return }
        let removedBytes = entries.filter { targetIDs.contains($0.id) }.reduce(0) { $0 + $1.bytes }
        entries.removeAll { targetIDs.contains($0.id) }
        totalBytes = max(0, totalBytes - removedBytes)
        isSelecting = false
        selectedIDs.removeAll()
        Task {
            let res = await downloads.removeOfflineCopies(for: targets)
            container.showToast("Удалено загрузок: \(res.count) (освобождено \(StorageManager.formatBytes(res.freedBytes)))")
        }
    }
}
