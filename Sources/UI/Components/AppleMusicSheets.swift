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

                Section("Редактирование тегов") {
                    TextField("Название", text: $title)
                    TextField("Исполнитель", text: $artist)
                    TextField("Альбом", text: $album)
                    TextField("Жанр", text: $genre)

                    Button("Сохранить изменения") {
                        container.updateTrackMetadata(
                            trackID: track.id,
                            title: title.isEmpty ? track.title : title,
                            artist: artist.isEmpty ? track.artist : artist,
                            album: album,
                            genre: genre
                        )
                        dismiss()
                    }
                    .foregroundStyle(theme.accentColor)
                    .fontWeight(.semibold)
                }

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
            .onAppear {
                let tid = track.id
                Task {
                    let loaded = await Task.detached(priority: .utility) {
                        DatabaseManager.shared.fetchTrackPlayStats(trackID: tid)
                    }.value
                    stats = loaded
                }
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

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

                List {
                    Section {
                        if showCreateField {
                            HStack {
                                TextField("Название нового плейлиста", text: $newPlaylistName)
                                Button("Создать") {
                                    let trimmed = newPlaylistName.trimmingCharacters(in: .whitespacesAndNewlines)
                                    guard !trimmed.isEmpty else { return }
                                    let pl = container.createPlaylist(title: trimmed)
                                    container.addTrack(track, toPlaylist: pl)
                                    dismiss()
                                }
                                .fontWeight(.semibold)
                                .foregroundStyle(theme.accentColor)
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
                                                .foregroundStyle(.white)
                                                .fontWeight(.medium)
                                            Text("\(playlist.trackCount) треков")
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                        }
                                        Spacer()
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
        }
    }
}
