import SwiftUI
import UIKit

struct ImportPlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager

    @State private var urlText: String = ""
    @State private var autoDownload: Bool = true
    @State private var playImmediately: Bool = true
    @State private var spotifySource: SpotifyMatchSource = .soundcloud
    @State private var isLoading: Bool = false
    @State private var progressCompleted: Int = 0
    @State private var progressTotal: Int = 0
    @State private var progressText: String = ""
    @State private var errorMessage: String?

    @State private var reportMatchedCount: Int = 0
    @State private var reportUnmatchedTracks: [SpotifyTrackStub] = []
    @State private var showReport: Bool = false
    @State private var importTask: Task<Void, Never>?

    private var isSpotifyLink: Bool {
        SpotifyImportService.shared.canHandle(urlString: urlText)
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

                if showReport {
                    importReportView
                } else {
                    importFormView
                }
            }
            .navigationTitle(showReport ? "Отчёт импорта" : "Импорт по ссылке")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(showReport ? "Готово" : "Закрыть") {
                        importTask?.cancel()
                        importTask = nil
                        dismiss()
                    }
                }
            }
            .onAppear {
                if !container.pendingImportURL.isEmpty {
                    urlText = container.pendingImportURL
                    container.pendingImportURL = ""
                }
            }
            .onDisappear {
                importTask?.cancel()
                importTask = nil
            }
        }
    }

    private var importFormView: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: 20) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Ссылка на плейлист или трек")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        TextField("SoundCloud, YouTube Music или Spotify...", text: $urlText)
                            .textInputAutocapitalization(.never)
                            .autocorrectionDisabled()
                            .keyboardType(.URL)
                            .font(.system(size: 14))
                            .padding(12)
                            .background(theme.elevatedColor, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                            .disabled(isLoading)

                        Button {
                            if let pasted = UIPasteboard.general.string {
                                urlText = pasted
                            }
                        } label: {
                            Image(systemName: "doc.on.clipboard")
                                .font(.system(size: 16, weight: .medium))
                                .padding(12)
                                .background(theme.accentColor.opacity(0.18), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                                .foregroundStyle(theme.accentColor)
                        }
                        .disabled(isLoading)
                        .accessibilityLabel("Вставить ссылку из буфера обмена")
                    }
                }

                if isSpotifyLink {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Источник поиска треков для Spotify")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)

                        Picker("Источник Spotify", selection: $spotifySource) {
                            ForEach(SpotifyMatchSource.allCases) { src in
                                Text(src.rawValue).tag(src)
                            }
                        }
                        .pickerStyle(.segmented)

                        Text("Публичные плейлисты загружаются целиком (до 2000 треков). При строгом совпадении треки без подходящего кандидата попадают в отчёт и не заменяются случайными версиями.")
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                    }
                    .padding(14)
                    .adaptiveCard()
                }

                VStack(spacing: 12) {
                    Toggle("Скачать весь плейлист офлайн", isOn: $autoDownload)
                    Divider().background(Color.white.opacity(0.1))
                    Toggle("Начать воспроизведение сразу", isOn: $playImmediately)
                }
                .padding(16)
                .adaptiveCard()

                if isLoading {
                    VStack(alignment: .leading, spacing: 8) {
                        if progressTotal > 0 {
                            ProgressView(value: Double(progressCompleted), total: Double(max(progressTotal, 1)))
                                .tint(theme.accentColor)
                            Text(progressText)
                                .font(.caption.weight(.medium))
                                .foregroundStyle(.secondary)
                        } else {
                            HStack(spacing: 10) {
                                ProgressView()
                                    .tint(theme.accentColor)
                                Text(progressText.isEmpty ? "Подготовка и загрузка списка треков..." : progressText)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                        }
                    }
                    .padding(14)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .adaptiveCard()
                }

                VStack(alignment: .leading, spacing: 6) {
                    Label("SoundCloud (плейлисты 400+ треков, лайки профиля, треки)", systemImage: "checkmark.circle.fill")
                    Label("YouTube Music / YouTube (плейлисты и треки)", systemImage: "checkmark.circle.fill")
                    Label("Spotify (публичные плейлисты, альбомы, треки — строгий подбор)", systemImage: "checkmark.circle.fill")
                    Label("Музыка играет сразу, пока весь список качается в фоне", systemImage: "bolt.fill")
                }
                .font(.caption)
                .foregroundStyle(.secondary)

                if let err = errorMessage {
                    Text(err)
                        .font(.footnote)
                        .foregroundStyle(theme.dangerColor)
                        .padding(12)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(theme.dangerColor.opacity(0.14), in: RoundedRectangle(cornerRadius: 12))
                }
            }
            .padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .safeAreaInset(edge: .bottom) {
            Button {
                runImport()
            } label: {
                let isEmpty = urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                HStack(spacing: 10) {
                    if isLoading {
                        ProgressView().tint(isEmpty ? .white : theme.onAccentColor)
                    } else {
                        Image(systemName: "arrow.down.circle.fill")
                    }
                    Text(isLoading ? "Подбор и загрузка..." : "Импортировать плейлист")
                        .font(.system(size: 16, weight: .semibold))
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 15)
                .background(isEmpty ? theme.elevatedColor : theme.accentColor)
                .foregroundStyle(isEmpty ? .white : theme.onAccentColor)
                .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
            }
            .disabled(isLoading || urlText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            .padding(.horizontal, 20)
            .padding(.vertical, 10)
            .background(theme.backgroundColor.opacity(0.92))
        }
    }

    private var importReportView: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Импортировано: \(reportMatchedCount) • Не найдено: \(reportUnmatchedTracks.count)")
                        .font(.headline)
                        .foregroundStyle(theme.primaryTextColor)
                    Text("Треки ниже не прошли строгую проверку совпадения. Они сохранены в плейлисте в разделе «Не загрузилось» — там их можно найти вручную.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
                .listRowBackground(Color.clear)
            }

            if !reportUnmatchedTracks.isEmpty {
                Section("Не найдено (\(reportUnmatchedTracks.count))") {
                    ForEach(reportUnmatchedTracks) { stub in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(stub.title)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(theme.primaryTextColor)
                            Text(stub.artist.isEmpty ? "Исполнитель не указан" : stub.artist)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        .listRowBackground(Color.clear)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func runImport() {
        importTask?.cancel()
        isLoading = true
        progressCompleted = 0
        progressTotal = 0
        progressText = ""
        errorMessage = nil
        let selectedSpotifySource = spotifySource
        let targetURL = urlText
        let shouldAutoDownload = autoDownload
        let shouldPlayImmediately = playImmediately
        importTask = Task { @MainActor in
            do {
                let summary = try await container.importPlaylist(
                    from: targetURL,
                    autoDownload: shouldAutoDownload,
                    playImmediately: shouldPlayImmediately,
                    spotifySource: selectedSpotifySource,
                    onProgress: { done, total, msg in
                        Task { @MainActor in
                            self.progressCompleted = done
                            self.progressTotal = total
                            self.progressText = msg
                        }
                    }
                )
                guard !Task.isCancelled else { return }
                isLoading = false
                importTask = nil
                if !summary.unmatchedTracks.isEmpty {
                    reportMatchedCount = summary.tracks.count
                    reportUnmatchedTracks = summary.unmatchedTracks
                    showReport = true
                } else {
                    dismiss()
                }
            } catch is CancellationError {
                isLoading = false
                importTask = nil
            } catch {
                guard !Task.isCancelled else { return }
                isLoading = false
                importTask = nil
                errorMessage = error.localizedDescription
            }
        }
    }
}
