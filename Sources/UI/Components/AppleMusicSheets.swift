import SwiftUI
import UIKit
import AVKit
import MediaPlayer

// MARK: - Native iOS AirPlay Picker

struct AirPlayRouteButton: UIViewRepresentable {
    var tintColor: UIColor = .white
    var activeTintColor: UIColor = UIColor(red: 0.98, green: 0.14, blue: 0.24, alpha: 1.0)

    func makeUIView(context: Context) -> AVRoutePickerView {
        let picker = AVRoutePickerView()
        picker.tintColor = tintColor
        picker.activeTintColor = activeTintColor
        picker.prioritizesVideoDevices = false
        return picker
    }

    func updateUIView(_ uiView: AVRoutePickerView, context: Context) {
        uiView.tintColor = tintColor
        uiView.activeTintColor = activeTintColor
    }
}

// MARK: - Native System Volume Slider (Centered vertically for iPhone 13)

struct SystemVolumeBar: UIViewRepresentable {
    func makeUIView(context: Context) -> UIView {
        let wrapperView = UIView(frame: .zero)
        wrapperView.backgroundColor = .clear

        let volumeView = MPVolumeView(frame: .zero)
        volumeView.showsRouteButton = false
        volumeView.tintColor = .white
        volumeView.translatesAutoresizingMaskIntoConstraints = false

        wrapperView.addSubview(volumeView)
        NSLayoutConstraint.activate([
            volumeView.leadingAnchor.constraint(equalTo: wrapperView.leadingAnchor),
            volumeView.trailingAnchor.constraint(equalTo: wrapperView.trailingAnchor),
            volumeView.centerYAnchor.constraint(equalTo: wrapperView.centerYAnchor, constant: 2),
            volumeView.heightAnchor.constraint(equalToConstant: 24)
        ])
        return wrapperView
    }

    func updateUIView(_ uiView: UIView, context: Context) {
        if let vol = uiView.subviews.first as? MPVolumeView {
            vol.tintColor = .white
        }
    }
}

// MARK: - Track Inspector & Tag Editor Sheet

struct TrackInspectorSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager

    let track: Track

    @State private var title: String
    @State private var artist: String
    @State private var album: String
    @State private var genre: String
    @State private var stats: (plays: Int, completions: Int) = (0, 0)

    init(track: Track) {
        self.track = track
        _title = State(initialValue: track.title)
        _artist = State(initialValue: track.artist)
        _album = State(initialValue: track.album)
        _genre = State(initialValue: track.genre)
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    HStack(spacing: 16) {
                        ArtworkView(track: track, cornerRadius: 12, size: 74)
                        VStack(alignment: .leading, spacing: 4) {
                            Text(track.title)
                                .font(.headline)
                                .lineLimit(2)
                            Text(track.artist)
                                .font(.subheadline)
                                .foregroundStyle(.secondary)
                            Text("\(track.sourceBadge) • \(track.isAvailableOffline ? "Офлайн" : "Онлайн")")
                                .font(.caption.weight(.semibold))
                                .foregroundStyle(theme.accentColor)
                        }
                    }
                    .padding(.vertical, 4)
                }
                .listRowBackground(theme.elevatedColor)

                Section("Редактирование тегов") {
                    TextField("Название", text: $title)
                    TextField("Исполнитель", text: $artist)
                    TextField("Альбом", text: $album)
                    TextField("Жанр", text: $genre)

                    Button("Сохранить изменения") {
                        let cleanTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanAlbum = album.trimmingCharacters(in: .whitespacesAndNewlines)
                        let cleanGenre = genre.trimmingCharacters(in: .whitespacesAndNewlines)
                        container.updateTrackMetadata(
                            trackID: track.id,
                            title: cleanTitle.isEmpty ? track.title : cleanTitle,
                            artist: cleanArtist.isEmpty ? track.artist : cleanArtist,
                            album: cleanAlbum,
                            genre: cleanGenre
                        )
                        dismiss()
                    }
                    .foregroundStyle(theme.accentColor)
                    .fontWeight(.semibold)
                }
                .listRowBackground(theme.elevatedColor)

                Section("Технические данные и статистика") {
                    LabeledContent("Формат", value: track.format.isEmpty ? "Поток" : track.format)
                    LabeledContent("Длительность", value: track.formattedDuration)
                    if track.fileSize > 0 {
                        LabeledContent("Размер файла", value: StorageManager.formatBytes(track.fileSize))
                    }
                    LabeledContent("Запусков", value: "\(stats.plays)")
                    LabeledContent("Дослушано до конца", value: "\(stats.completions)")
                    if let url = track.remoteURL {
                        LabeledContent("Источник", value: url)
                    }
                }
                .listRowBackground(theme.elevatedColor)
            }
            .scrollContentBackground(.hidden)
            .background(theme.backgroundColor)
            .navigationTitle("Свойства трека")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                }
            }
            .task(id: track.id) {
                let tid = track.id
                let loaded = await Task.detached(priority: .utility) {
                    DatabaseManager.shared.fetchTrackPlayStats(trackID: tid)
                }.value
                guard !Task.isCancelled else { return }
                stats = loaded
            }
        }
    }
}

// MARK: - Add To Playlist Sheet

struct AddToPlaylistSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var container: AppContainer
    @EnvironmentObject private var theme: ThemeManager

    let track: Track
    @State private var newPlaylistName: String = ""
    @State private var showCreateField: Bool = false
    @State private var containingPlaylistIDs: Set<String> = []

    private var trimmedNewPlaylistName: String {
        newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func createPlaylistAndAddTrack() {
        let trimmed = trimmedNewPlaylistName
        guard !trimmed.isEmpty else { return }
        let pl = container.createPlaylist(title: trimmed)
        container.addTrack(track, toPlaylist: pl)
        dismiss()
    }

    private func russianTrackCountLabel(_ count: Int) -> String {
        let mod100 = abs(count) % 100
        let mod10 = abs(count) % 10
        let word: String
        if (11...14).contains(mod100) {
            word = "треков"
        } else {
            switch mod10 {
            case 1: word = "трек"
            case 2, 3, 4: word = "трека"
            default: word = "треков"
            }
        }
        return "\(count) \(word)"
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

                List {
                    Section {
                        if showCreateField {
                            HStack {
                                TextField("Название нового плейлиста", text: $newPlaylistName)
                                    .submitLabel(.done)
                                    .onSubmit {
                                        createPlaylistAndAddTrack()
                                    }
                                Button("Создать") {
                                    createPlaylistAndAddTrack()
                                }
                                .fontWeight(.semibold)
                                .foregroundStyle(trimmedNewPlaylistName.isEmpty ? theme.secondaryTextColor : theme.accentColor)
                                .disabled(trimmedNewPlaylistName.isEmpty)
                            }
                        } else {
                            Button {
                                showCreateField = true
                            } label: {
                                Label("Новый плейлист...", systemImage: "plus.circle.fill")
                                    .foregroundStyle(theme.accentColor)
                                    .fontWeight(.semibold)
                            }
                        }
                    }
                    .listRowBackground(theme.elevatedColor)

                    if !container.playlists.isEmpty {
                        Section("Ваши плейлисты") {
                            ForEach(container.playlists) { playlist in
                                let alreadyInPlaylist = containingPlaylistIDs.contains(playlist.id)
                                Button {
                                    container.addTrack(track, toPlaylist: playlist)
                                    dismiss()
                                } label: {
                                    HStack(spacing: 12) {
                                        RoundedRectangle(cornerRadius: 8)
                                            .fill(theme.accentColor.opacity(0.2))
                                            .frame(width: 40, height: 40)
                                            .overlay(Image(systemName: "music.note.list").foregroundStyle(theme.accentColor))

                                        VStack(alignment: .leading, spacing: 2) {
                                            Text(playlist.title)
                                                .foregroundStyle(theme.primaryTextColor)
                                                .fontWeight(.medium)
                                            Text(russianTrackCountLabel(playlist.trackCount))
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
                                        if alreadyInPlaylist {
                                            Image(systemName: "checkmark.circle.fill")
                                                .font(.system(size: 18, weight: .semibold))
                                                .foregroundStyle(theme.accentColor)
                                        }
                                    }
                                }
                                .listRowBackground(theme.elevatedColor)
                            }
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
            .navigationTitle("Добавить в плейлист")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Отмена") { dismiss() }
                }
            }
            .task(id: track.id) {
                let tid = track.id
                let playlistIDs = container.playlists.map(\.id)
                let matches = await Task.detached(priority: .utility) { () -> Set<String> in
                    var found = Set<String>()
                    for pid in playlistIDs {
                        if Task.isCancelled { break }
                        if DatabaseManager.shared.fetchTracks(inPlaylist: pid).contains(where: { $0.id == tid }) {
                            found.insert(pid)
                        }
                    }
                    return found
                }.value
                guard !Task.isCancelled else { return }
                containingPlaylistIDs = matches
            }
        }
    }
}
