import SwiftUI
import UIKit

struct ImportPlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager

    @State private var urlText: String = ""
    @State private var autoDownload: Bool = true
    @State private var playImmediately: Bool = true
    @State private var spotifySource: SpotifyMatchSource = .auto
    @State private var isLoading: Bool = false
    @State private var progressCompleted: Int = 0
    @State private var progressTotal: Int = 0
    @State private var progressText: String = ""
    @State private var errorMessage: String?

    private var isSpotifyLink: Bool {
        SpotifyImportService.shared.canHandle(urlString: urlText)
    }

    private var hasSpotifyFullCredentials: Bool {
        let cfg = ProviderRegistry.shared.remoteConfig
        let hasClient = !(cfg.spotifyClientID ?? "").isEmpty && !(cfg.spotifyClientSecret ?? "").isEmpty
        let hasCookie = !(cfg.spotifySpDc ?? "").isEmpty
        return hasClient || hasCookie
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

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

                                Text("Треки ищутся по названию, артисту и длительности в максимальном качестве.")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)

                                if !hasSpotifyFullCredentials {
                                    HStack(alignment: .top, spacing: 6) {
                                        Image(systemName: "info.circle.fill")
                                            .font(.caption)
                                            .foregroundStyle(.orange)
                                        Text("Внимание: без Spotify Client ID/Secret или sp_dc в Настройках доступен только embed-режим (до 100 треков).")
                                            .font(.caption2)
                                            .foregroundStyle(.orange)
                                    }
                                    .padding(.top, 2)
                                }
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

                        if isLoading && progressTotal > 0 {
                            VStack(alignment: .leading, spacing: 8) {
                                ProgressView(value: Double(progressCompleted), total: Double(max(progressTotal, 1)))
                                    .tint(theme.accentColor)
                                Text(progressText)
                                    .font(.caption.weight(.medium))
                                    .foregroundStyle(.secondary)
                            }
                            .padding(14)
                            .adaptiveCard()
                        }

                        VStack(alignment: .leading, spacing: 6) {
                            Label("SoundCloud (плейлисты 400+ треков, лайки профиля, треки)", systemImage: "checkmark.circle.fill")
                            Label("YouTube Music / YouTube (плейлисты и треки)", systemImage: "checkmark.circle.fill")
                            Label("Spotify (публичные плейлисты, альбомы, треки — умный подбор)", systemImage: "checkmark.circle.fill")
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
            }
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
                        Text(isLoading ? "Загрузка списка треков..." : "Импортировать плейлист")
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
            .navigationTitle("Импорт по ссылке")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Закрыть") { dismiss() }
                }
            }
            .onAppear {
                if !container.pendingImportURL.isEmpty {
                    urlText = container.pendingImportURL
                    container.pendingImportURL = ""
                }
            }
        }
    }

    private func runImport() {
        isLoading = true
        progressCompleted = 0
        progressTotal = 0
        progressText = ""
        errorMessage = nil
        let selectedSpotifySource = spotifySource
        Task {
            do {
                _ = try await container.importPlaylist(
                    from: urlText,
                    autoDownload: autoDownload,
                    playImmediately: playImmediately,
                    spotifySource: selectedSpotifySource,
                    onProgress: { done, total, msg in
                        Task { @MainActor in
                            self.progressCompleted = done
                            self.progressTotal = total
                            self.progressText = msg
                        }
                    }
                )
                await MainActor.run {
                    isLoading = false
                    dismiss()
                }
            } catch {
                await MainActor.run {
                    isLoading = false
                    errorMessage = error.localizedDescription
                }
            }
        }
    }
}
