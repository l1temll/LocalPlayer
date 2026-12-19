import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// Thread-safety: all operations on the underlying `sqlite3*` handle are serialized
/// through the private serial `queue` and SQLite is opened with `SQLITE_OPEN_FULLMUTEX`.
final class DatabaseManager: @unchecked Sendable {
    static let shared = DatabaseManager()

    static let completionThreshold: Double = 0.75
    private static let latestSchemaVersion: Int32 = 7
    private static let allowedSchemaTables: Set<String> = [
        "tracks", "playlists", "playlist_tracks", "listening_events",
        "track_feedback", "track_lyrics", "followed_artists",
        "artist_profiles", "playlist_missing_tracks"
    ]

    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "dev.localplayer.sqlite", qos: .userInitiated)
    private let featuredKeysEncoder = JSONEncoder()
    private let featuredKeysDecoder = JSONDecoder()

    private init() {
        queue.sync {
            openDatabaseUnsafe()
            guard db != nil else { return }
            let isFreshDB = !tableExistsUnsafe("tracks")
            createTablesUnsafe()
            if isFreshDB {
                ensurePostMigrationIndexesUnsafe()
                executeUnsafe("PRAGMA user_version = \(Self.latestSchemaVersion);")
            } else {
                runMigrationsUnsafe()
            }
        }
    }

    deinit {
        queue.sync {
            if let db = db {
                sqlite3_close_v2(db)
                self.db = nil
            }
        }
    }

    private func openDatabaseUnsafe() {
        StorageManager.shared.ensureDirectoriesExist()
        let path = StorageManager.shared.databaseURL.path
        if sqlite3_open_v2(path, &db, SQLITE_OPEN_CREATE | SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, nil) != SQLITE_OK {
            if let db = db {
                if let cErr = sqlite3_errmsg(db) {
                    print("SQLite open error: \(String(cString: cErr))")
                } else {
                    print("SQLite open error")
                }
                sqlite3_close_v2(db)
                self.db = nil
            } else {
                print("SQLite open error")
            }
            return
        }
        sqlite3_busy_timeout(db, 5000)
        StorageManager.shared.applyFileProtection(StorageManager.shared.databaseURL)
        executeUnsafe("PRAGMA journal_mode = WAL;")
        executeUnsafe("PRAGMA foreign_keys = ON;")
        executeUnsafe("PRAGMA synchronous = NORMAL;")
    }

    @discardableResult
    private func withTransactionUnsafe(_ body: () -> Bool) -> Bool {
        guard executeUnsafe("BEGIN IMMEDIATE;") else { return false }
        if body() && executeUnsafe("COMMIT;") {
            return true
        }
        executeUnsafe("ROLLBACK;")
        return false
    }

    @discardableResult
    private func executeUnsafe(_ sql: String) -> Bool {
        guard let db = db else { return false }
        var errMsg: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &errMsg) != SQLITE_OK {
            if let errMsg = errMsg {
                print("SQLite exec error: \(String(cString: errMsg))")
                sqlite3_free(errMsg)
            }
            return false
        }
        return true
    }

    @discardableResult
    private func stepWriteUnsafe(_ stmt: OpaquePointer?, context: String) -> Bool {
        let rc = sqlite3_step(stmt)
        if rc != SQLITE_DONE && rc != SQLITE_ROW {
            if let db = db, let cErr = sqlite3_errmsg(db) {
                print("SQLite step error [\(context)] (\(rc)): \(String(cString: cErr))")
            }
            return false
        }
        return true
    }

    private func createTablesUnsafe() {
        executeUnsafe("""
        CREATE TABLE IF NOT EXISTS tracks (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            artist TEXT NOT NULL,
            album TEXT NOT NULL DEFAULT '',
            duration REAL NOT NULL DEFAULT 0,
            genre TEXT NOT NULL DEFAULT '',
            tags TEXT NOT NULL DEFAULT '',
            source_id TEXT NOT NULL,
            remote_id TEXT NOT NULL,
            remote_url TEXT,
            artwork_remote_url TEXT,
            relative_artwork_path TEXT,
            relative_audio_path TEXT,
            hls_bookmark_data BLOB,
            hls_relative_path TEXT,
            content_hash TEXT,
            format TEXT NOT NULL DEFAULT '',
            file_size INTEGER NOT NULL DEFAULT 0,
            download_state TEXT NOT NULL DEFAULT 'notDownloaded',
            download_error TEXT,
            date_added REAL NOT NULL,
            is_discovery INTEGER NOT NULL DEFAULT 0,
            canonical_artist TEXT,
            clean_title TEXT,
            artist_key TEXT,
            featured_artist_keys TEXT,
            version_tag TEXT,
            loudness_db REAL,
            peak_linear REAL,
            is_favorite INTEGER NOT NULL DEFAULT 0,
            favorited_at REAL,
            UNIQUE(source_id, remote_id)
        );
        CREATE INDEX IF NOT EXISTS idx_tracks_hash ON tracks(content_hash);
        CREATE INDEX IF NOT EXISTS idx_tracks_state ON tracks(download_state);

        CREATE TABLE IF NOT EXISTS playlists (
            id TEXT PRIMARY KEY,
            title TEXT NOT NULL,
            source_url TEXT,
            artwork_path TEXT,
            created_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS playlist_tracks (
            playlist_id TEXT NOT NULL,
            track_id TEXT NOT NULL,
            position INTEGER NOT NULL,
            PRIMARY KEY (playlist_id, track_id),
            FOREIGN KEY (playlist_id) REFERENCES playlists(id) ON DELETE CASCADE,
            FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_playlist_tracks_pos ON playlist_tracks(playlist_id, position);

        CREATE TABLE IF NOT EXISTS listening_events (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            track_id TEXT NOT NULL,
            started_at REAL NOT NULL,
            listened_duration REAL NOT NULL,
            completion_ratio REAL NOT NULL,
            was_skipped INTEGER NOT NULL DEFAULT 0,
            FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_events_track ON listening_events(track_id);
        CREATE INDEX IF NOT EXISTS idx_events_time ON listening_events(started_at DESC);

        CREATE TABLE IF NOT EXISTS track_feedback (
            track_id TEXT PRIMARY KEY,
            status INTEGER NOT NULL DEFAULT 0,
            updated_at REAL NOT NULL,
            FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE
        );

        CREATE TABLE IF NOT EXISTS track_lyrics (
            track_id TEXT PRIMARY KEY,
            source TEXT NOT NULL,
            plain_text TEXT NOT NULL DEFAULT '',
            lrc_text TEXT,
            updated_at REAL NOT NULL,
            FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE
        );

        CREATE TABLE IF NOT EXISTS followed_artists (
            artist_key TEXT PRIMARY KEY,
            display_name TEXT NOT NULL,
            followed_at REAL NOT NULL
        );

        CREATE TABLE IF NOT EXISTS artist_profiles (
            artist_key TEXT PRIMARY KEY,
            display_name TEXT NOT NULL,
            avatar_url TEXT,
            sc_user_id TEXT,
            is_verified INTEGER DEFAULT 0,
            updated_at REAL
        );

        CREATE TABLE IF NOT EXISTS playlist_missing_tracks (
            id TEXT PRIMARY KEY,
            playlist_id TEXT NOT NULL,
            original_title TEXT NOT NULL,
            original_artist TEXT NOT NULL,
            duration_ms INTEGER NOT NULL DEFAULT 0,
            source_platform TEXT NOT NULL DEFAULT '',
            reason TEXT NOT NULL DEFAULT '',
            position INTEGER NOT NULL DEFAULT 0,
            created_at REAL NOT NULL,
            FOREIGN KEY (playlist_id) REFERENCES playlists(id) ON DELETE CASCADE
        );
        CREATE INDEX IF NOT EXISTS idx_missing_tracks_playlist ON playlist_missing_tracks(playlist_id, position);
        """)
    }

    private func currentSchemaVersionUnsafe() -> Int32 {
        guard let db = db else { return 0 }
        var stmt: OpaquePointer?
        var version: Int32 = 0
        if sqlite3_prepare_v2(db, "PRAGMA user_version;", -1, &stmt, nil) == SQLITE_OK {
            if sqlite3_step(stmt) == SQLITE_ROW {
                version = sqlite3_column_int(stmt, 0)
            }
        }
        sqlite3_finalize(stmt)
        return version
    }

    private func tableExistsUnsafe(_ table: String) -> Bool {
        guard Self.allowedSchemaTables.contains(table), let db = db else { return false }
        var stmt: OpaquePointer?
        var exists = false
        if sqlite3_prepare_v2(db, "SELECT 1 FROM sqlite_master WHERE type = 'table' AND name = ? LIMIT 1;", -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, table)
            exists = (sqlite3_step(stmt) == SQLITE_ROW)
        }
        sqlite3_finalize(stmt)
        return exists
    }

    @discardableResult
    private func ensurePostMigrationIndexesUnsafe() -> Bool {
        executeUnsafe("""
        CREATE INDEX IF NOT EXISTS idx_tracks_artist_key ON tracks(artist_key);
        CREATE INDEX IF NOT EXISTS idx_tracks_favorites ON tracks(is_favorite, favorited_at DESC);
        CREATE INDEX IF NOT EXISTS idx_playlist_tracks_track ON playlist_tracks(track_id);
        DROP INDEX IF EXISTS idx_tracks_source;
        """)
    }

    private func columnExistsUnsafe(table: String, column: String) -> Bool {
        guard Self.allowedSchemaTables.contains(table), let db = db else { return false }
        var stmt: OpaquePointer?
        var exists = false
        if sqlite3_prepare_v2(db, "PRAGMA table_info(\(table));", -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let name = colText(stmt, 1), name == column {
                    exists = true
                    break
                }
            }
        }
        sqlite3_finalize(stmt)
        return exists
    }

    private func runMigrationsUnsafe() {
        let version = currentSchemaVersionUnsafe()
        if version < 1 {
            let committed = withTransactionUnsafe {
                var ok = true
                if !columnExistsUnsafe(table: "tracks", column: "hls_relative_path") {
                    ok = executeUnsafe("ALTER TABLE tracks ADD COLUMN hls_relative_path TEXT;") && ok
                }
                if ok {
                    ok = executeUnsafe("PRAGMA user_version = 1;")
                }
                return ok
            }
            guard committed else { return }
        }
        if version < 2 {
            let committed = withTransactionUnsafe {
                var ok = executeUnsafe("""
                CREATE TABLE IF NOT EXISTS track_lyrics (
                    track_id TEXT PRIMARY KEY,
                    source TEXT NOT NULL,
                    plain_text TEXT NOT NULL DEFAULT '',
                    lrc_text TEXT,
                    updated_at REAL NOT NULL,
                    FOREIGN KEY (track_id) REFERENCES tracks(id) ON DELETE CASCADE
                );
                """)
                if ok {
                    ok = executeUnsafe("PRAGMA user_version = 2;")
                }
                return ok
            }
            guard committed else { return }
        }
        if version < 3 {
            let committed = withTransactionUnsafe {
                var ok = executeUnsafe("""
                CREATE TABLE IF NOT EXISTS followed_artists (
                    artist_key TEXT PRIMARY KEY,
                    display_name TEXT NOT NULL,
                    followed_at REAL NOT NULL
                );
                """)
                if !columnExistsUnsafe(table: "tracks", column: "is_discovery") {
                    ok = executeUnsafe("ALTER TABLE tracks ADD COLUMN is_discovery INTEGER NOT NULL DEFAULT 0;") && ok
                }
                if ok {
                    ok = executeUnsafe("PRAGMA user_version = 3;")
                }
                return ok
            }
            guard committed else { return }
        }
        if version < 4 {
            let committed = withTransactionUnsafe {
                var ok = true
                let newCols: [(String, String)] = [
                    ("canonical_artist", "TEXT"),
                    ("clean_title", "TEXT"),
                    ("artist_key", "TEXT"),
                    ("featured_artist_keys", "TEXT"),
                    ("version_tag", "TEXT")
                ]
                for (col, type) in newCols where !columnExistsUnsafe(table: "tracks", column: col) {
                    ok = executeUnsafe("ALTER TABLE tracks ADD COLUMN \(col) \(type);") && ok
                }
                ok = executeUnsafe("CREATE INDEX IF NOT EXISTS idx_tracks_artist_key ON tracks(artist_key);") && ok
                ok = executeUnsafe("""
                CREATE TABLE IF NOT EXISTS artist_profiles (
                    artist_key TEXT PRIMARY KEY,
                    display_name TEXT NOT NULL,
                    avatar_url TEXT,
                    sc_user_id TEXT,
                    is_verified INTEGER DEFAULT 0,
                    updated_at REAL
                );
                """) && ok
                if ok {
                    ok = executeUnsafe("PRAGMA user_version = 4;")
                }
                return ok
            }
            guard committed else { return }
        }
        if version < 5 {
            let committed = withTransactionUnsafe {
                var ok = executeUnsafe("""
                CREATE TABLE IF NOT EXISTS playlist_missing_tracks (
                    id TEXT PRIMARY KEY,
                    playlist_id TEXT NOT NULL,
                    original_title TEXT NOT NULL,
                    original_artist TEXT NOT NULL,
                    duration_ms INTEGER NOT NULL DEFAULT 0,
                    source_platform TEXT NOT NULL DEFAULT '',
                    reason TEXT NOT NULL DEFAULT '',
                    position INTEGER NOT NULL DEFAULT 0,
                    created_at REAL NOT NULL,
                    FOREIGN KEY (playlist_id) REFERENCES playlists(id) ON DELETE CASCADE
                );
                CREATE INDEX IF NOT EXISTS idx_missing_tracks_playlist ON playlist_missing_tracks(playlist_id, position);
                """)
                if ok {
                    ok = executeUnsafe("PRAGMA user_version = 5;")
                }
                return ok
            }
            guard committed else { return }
        }
        if version < 6 {
            let committed = withTransactionUnsafe {
                var ok = true
                let newCols: [(String, String)] = [
                    ("loudness_db", "REAL"),
                    ("peak_linear", "REAL"),
                    ("is_favorite", "INTEGER NOT NULL DEFAULT 0"),
                    ("favorited_at", "REAL")
                ]
                for (col, type) in newCols where !columnExistsUnsafe(table: "tracks", column: col) {
                    ok = executeUnsafe("ALTER TABLE tracks ADD COLUMN \(col) \(type);") && ok
                }
                ok = executeUnsafe("CREATE INDEX IF NOT EXISTS idx_tracks_favorites ON tracks(is_favorite, favorited_at DESC);") && ok
                ok = executeUnsafe("""
                    UPDATE tracks
                    SET is_favorite = 1,
                        favorited_at = COALESCE(
                            (SELECT tf.updated_at FROM track_feedback tf WHERE tf.track_id = tracks.id AND tf.status = 1),
                            date_added
                        )
                    WHERE id IN (SELECT track_id FROM track_feedback WHERE status = 1)
                      AND is_favorite = 0;
                """) && ok
                ok = executeUnsafe("""
                    UPDATE tracks
                    SET favorited_at = date_added
                    WHERE is_favorite = 1 AND favorited_at IS NULL;
                """) && ok
                if ok {
                    ok = executeUnsafe("PRAGMA user_version = 6;")
                }
                return ok
            }
            guard committed else { return }
        }
        if version < 7 {
            let committed = withTransactionUnsafe {
                var ok = ensurePostMigrationIndexesUnsafe()
                ok = executeUnsafe("""
                    UPDATE tracks
                    SET favorited_at = date_added
                    WHERE is_favorite = 1 AND favorited_at IS NULL;
                """) && ok
                if ok {
                    ok = executeUnsafe("PRAGMA user_version = 7;")
                }
                return ok
            }
            guard committed else { return }
        }
        ensurePostMigrationIndexesUnsafe()
    }

    // MARK: - Binding Helpers

    private func bindText(_ stmt: OpaquePointer?, _ index: Int32, _ value: String?) {
        if let v = value {
            let utf8 = Array(v.utf8)
            if utf8.isEmpty {
                sqlite3_bind_text(stmt, index, "", 0, SQLITE_TRANSIENT)
            } else {
                utf8.withUnsafeBytes { raw in
                    if let base = raw.bindMemory(to: CChar.self).baseAddress {
                        sqlite3_bind_text(stmt, index, base, Int32(clamping: raw.count), SQLITE_TRANSIENT)
                    } else {
                        sqlite3_bind_text(stmt, index, "", 0, SQLITE_TRANSIENT)
                    }
                }
            }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func bindBlob(_ stmt: OpaquePointer?, _ index: Int32, _ data: Data?) {
        if let data = data, !data.isEmpty {
            data.withUnsafeBytes { ptr in
                sqlite3_bind_blob(stmt, index, ptr.baseAddress, Int32(data.count), SQLITE_TRANSIENT)
            }
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func colText(_ stmt: OpaquePointer?, _ index: Int32) -> String? {
        guard let cStr = sqlite3_column_text(stmt, index) else { return nil }
        return String(cString: cStr)
    }

    private func colDoubleOptional(_ stmt: OpaquePointer?, _ index: Int32) -> Double? {
        guard sqlite3_column_type(stmt, index) != SQLITE_NULL else { return nil }
        return sqlite3_column_double(stmt, index)
    }

    private func bindDoubleOptional(_ stmt: OpaquePointer?, _ index: Int32, _ value: Double?) {
        if let v = value, v.isFinite {
            sqlite3_bind_double(stmt, index, v)
        } else {
            sqlite3_bind_null(stmt, index)
        }
    }

    private func colBlob(_ stmt: OpaquePointer?, _ index: Int32) -> Data? {
        guard let bytes = sqlite3_column_blob(stmt, index) else { return nil }
        let count = Int(sqlite3_column_bytes(stmt, index))
        guard count > 0 else { return nil }
        return Data(bytes: bytes, count: count)
    }

    private func encodeFeaturedKeys(_ keys: [String]) -> String? {
        guard !keys.isEmpty,
              let data = try? featuredKeysEncoder.encode(keys),
              let str = String(data: data, encoding: .utf8) else {
            return nil
        }
        return str
    }

    private func decodeFeaturedKeys(_ raw: String?) -> [String] {
        guard let raw = raw?.trimmingCharacters(in: .whitespacesAndNewlines), !raw.isEmpty else {
            return []
        }
        if raw.hasPrefix("["),
           let data = raw.data(using: .utf8),
           let decoded = try? featuredKeysDecoder.decode([String].self, from: data) {
            return decoded.filter { !$0.isEmpty }
        }
        return raw.components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
    }

    private func readTrack(_ stmt: OpaquePointer?) -> Track {
        let rawTitle = (colText(stmt, 1) ?? "Без названия").trimmingCharacters(in: .whitespacesAndNewlines)
        let rawArtist = (colText(stmt, 2) ?? "Неизвестный исполнитель").trimmingCharacters(in: .whitespacesAndNewlines)
        let canonical = colText(stmt, 22)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = colText(stmt, 23)?.trimmingCharacters(in: .whitespacesAndNewlines)
        let artistKey = colText(stmt, 24)?.trimmingCharacters(in: .whitespacesAndNewlines)
        return Track(
            id: colText(stmt, 0) ?? UUID().uuidString,
            title: rawTitle.isEmpty ? "Без названия" : rawTitle,
            artist: rawArtist.isEmpty ? "Неизвестный исполнитель" : rawArtist,
            album: colText(stmt, 3) ?? "",
            duration: sqlite3_column_double(stmt, 4),
            genre: colText(stmt, 5) ?? "",
            tags: colText(stmt, 6) ?? "",
            sourceID: colText(stmt, 7) ?? "local",
            remoteID: colText(stmt, 8) ?? "",
            remoteURL: colText(stmt, 9),
            artworkRemoteURL: colText(stmt, 10),
            relativeArtworkPath: colText(stmt, 11),
            relativeAudioPath: colText(stmt, 12),
            hlsBookmarkData: colBlob(stmt, 13),
            hlsRelativePath: colText(stmt, 14),
            contentHash: colText(stmt, 15),
            format: colText(stmt, 16) ?? "",
            fileSize: sqlite3_column_int64(stmt, 17),
            downloadState: DownloadState(rawValue: colText(stmt, 18) ?? "") ?? .notDownloaded,
            downloadError: colText(stmt, 19),
            dateAdded: sqlite3_column_double(stmt, 20),
            isDiscovery: sqlite3_column_int(stmt, 21) == 1,
            canonicalArtist: canonical?.isEmpty == false ? canonical : nil,
            cleanTitle: cleanTitle?.isEmpty == false ? cleanTitle : nil,
            artistKey: artistKey?.isEmpty == false ? artistKey : nil,
            featuredArtistKeys: decodeFeaturedKeys(colText(stmt, 25)),
            versionTag: colText(stmt, 26),
            loudnessDB: colDoubleOptional(stmt, 27),
            peakLinear: colDoubleOptional(stmt, 28),
            isFavorite: sqlite3_column_int(stmt, 29) == 1,
            favoritedAt: colDoubleOptional(stmt, 30)
        )
    }

    private static let trackColumns = """
        id, title, artist, album, duration, genre, tags, source_id, remote_id,
        remote_url, artwork_remote_url, relative_artwork_path, relative_audio_path,
        hls_bookmark_data, hls_relative_path, content_hash, format, file_size,
        download_state, download_error, date_added, is_discovery,
        canonical_artist, clean_title, artist_key, featured_artist_keys, version_tag,
        loudness_db, peak_linear, is_favorite, favorited_at
    """

    // MARK: - Tracks CRUD

    @discardableResult
    func upsertTrack(_ track: Track, restoreBackupFields: Bool = false) -> Track {
        queue.sync {
            upsertTrackUnsafe(track, restoreBackupFields: restoreBackupFields)
        }
    }

    private func ensureResolvedMetadata(_ track: Track) -> (canonical: String, cleanTitle: String, artistKey: String, featuredNames: [String], featuredKeys: [String], versionTag: String?) {
        if let key = track.artistKey?.trimmingCharacters(in: .whitespacesAndNewlines), !key.isEmpty,
           let canonical = track.canonicalArtist?.trimmingCharacters(in: .whitespacesAndNewlines), !canonical.isEmpty,
           let clean = track.cleanTitle?.trimmingCharacters(in: .whitespacesAndNewlines), !clean.isEmpty {
            return (canonical, clean, key, [], track.featuredArtistKeys, track.versionTag)
        }
        let resolved = ArtistResolver.resolve(track: track)
        return (
            resolved.canonicalArtist.trimmingCharacters(in: .whitespacesAndNewlines),
            resolved.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines),
            resolved.artistKey.trimmingCharacters(in: .whitespacesAndNewlines),
            resolved.featuredArtists,
            resolved.featuredArtistKeys,
            resolved.versionTag
        )
    }

    private func seedArtistDisplayNamesUnsafe(_ pairs: [(String, String)]) {
        guard let db = db, !pairs.isEmpty else { return }
        let sql = "INSERT OR IGNORE INTO artist_profiles (artist_key, display_name, updated_at) VALUES (?, ?, 0);"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            for (key, name) in pairs where !key.isEmpty && !name.isEmpty {
                sqlite3_reset(stmt)
                bindText(stmt, 1, key)
                bindText(stmt, 2, name)
                stepWriteUnsafe(stmt, context: "seedArtistDisplayNames")
            }
        }
        sqlite3_finalize(stmt)
    }

    private func upsertTrackUnsafe(_ track: Track, restoreBackupFields: Bool = false) -> Track {
        guard let db = db else { return track }
        let meta = ensureResolvedMetadata(track)
        let featuredJSON = encodeFeaturedKeys(meta.featuredKeys)

        var seedPairs: [(String, String)] = [(meta.artistKey, meta.canonical)]
        for (idx, fKey) in meta.featuredKeys.enumerated() where idx < meta.featuredNames.count {
            seedPairs.append((fKey, meta.featuredNames[idx]))
        }

        let trimmedTitle = track.title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArtist = track.artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeTitle = trimmedTitle.isEmpty ? "Без названия" : trimmedTitle
        let safeArtist = trimmedArtist.isEmpty ? "Неизвестный исполнитель" : trimmedArtist

        if let existing = fetchTrackBySourceUnsafe(sourceID: track.sourceID, remoteID: track.remoteID) {
            let updateSQL: String
            if restoreBackupFields {
                updateSQL = """
                UPDATE tracks
                SET title = ?, artist = ?, album = CASE WHEN ? != '' THEN ? ELSE album END,
                    duration = CASE WHEN ? > 0 THEN ? ELSE duration END,
                    genre = CASE WHEN ? != '' THEN ? ELSE genre END,
                    tags = CASE WHEN ? != '' THEN ? ELSE tags END,
                    remote_url = COALESCE(?, remote_url),
                    artwork_remote_url = COALESCE(?, artwork_remote_url),
                    is_discovery = CASE WHEN ? = 0 THEN 0 ELSE is_discovery END,
                    canonical_artist = ?,
                    clean_title = ?,
                    artist_key = ?,
                    featured_artist_keys = ?,
                    version_tag = ?,
                    loudness_db = COALESCE(loudness_db, ?),
                    peak_linear = COALESCE(peak_linear, ?),
                    is_favorite = CASE WHEN ? = 1 THEN 1 ELSE is_favorite END,
                    favorited_at = COALESCE(favorited_at, ?)
                WHERE id = ?;
                """
            } else {
                updateSQL = """
                UPDATE tracks
                SET title = ?, artist = ?, album = CASE WHEN ? != '' THEN ? ELSE album END,
                    duration = CASE WHEN ? > 0 THEN ? ELSE duration END,
                    genre = CASE WHEN ? != '' THEN ? ELSE genre END,
                    tags = CASE WHEN ? != '' THEN ? ELSE tags END,
                    remote_url = COALESCE(?, remote_url),
                    artwork_remote_url = COALESCE(?, artwork_remote_url),
                    is_discovery = CASE WHEN ? = 0 THEN 0 ELSE is_discovery END,
                    canonical_artist = ?,
                    clean_title = ?,
                    artist_key = ?,
                    featured_artist_keys = ?,
                    version_tag = ?
                WHERE id = ?;
                """
            }
            let backupFavoritedAt: Double? = track.isFavorite ? (track.favoritedAt ?? track.dateAdded) : nil
            var stmt: OpaquePointer?
            var didUpdate = false
            if sqlite3_prepare_v2(db, updateSQL, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, safeTitle)
                bindText(stmt, 2, safeArtist)
                bindText(stmt, 3, track.album)
                bindText(stmt, 4, track.album)
                sqlite3_bind_double(stmt, 5, track.duration)
                sqlite3_bind_double(stmt, 6, track.duration)
                bindText(stmt, 7, track.genre)
                bindText(stmt, 8, track.genre)
                bindText(stmt, 9, track.tags)
                bindText(stmt, 10, track.tags)
                bindText(stmt, 11, track.remoteURL)
                bindText(stmt, 12, track.artworkRemoteURL)
                sqlite3_bind_int(stmt, 13, track.isDiscovery ? 1 : 0)
                bindText(stmt, 14, meta.canonical)
                bindText(stmt, 15, meta.cleanTitle)
                bindText(stmt, 16, meta.artistKey)
                bindText(stmt, 17, featuredJSON)
                bindText(stmt, 18, meta.versionTag)
                if restoreBackupFields {
                    bindDoubleOptional(stmt, 19, track.loudnessDB)
                    bindDoubleOptional(stmt, 20, track.peakLinear)
                    sqlite3_bind_int(stmt, 21, track.isFavorite ? 1 : 0)
                    bindDoubleOptional(stmt, 22, backupFavoritedAt)
                    bindText(stmt, 23, existing.id)
                } else {
                    bindText(stmt, 19, existing.id)
                }
                didUpdate = stepWriteUnsafe(stmt, context: "upsertTrack.update")
            }
            sqlite3_finalize(stmt)
            guard didUpdate else { return existing }
            seedArtistDisplayNamesUnsafe(seedPairs)
            var updated = existing
            updated.title = safeTitle
            updated.artist = safeArtist
            if !track.album.isEmpty { updated.album = track.album }
            if track.duration > 0 { updated.duration = track.duration }
            if !track.genre.isEmpty { updated.genre = track.genre }
            if !track.tags.isEmpty { updated.tags = track.tags }
            if let remoteURL = track.remoteURL { updated.remoteURL = remoteURL }
            if let artworkRemoteURL = track.artworkRemoteURL { updated.artworkRemoteURL = artworkRemoteURL }
            if !track.isDiscovery { updated.isDiscovery = false }
            updated.canonicalArtist = meta.canonical
            updated.cleanTitle = meta.cleanTitle
            updated.artistKey = meta.artistKey
            updated.featuredArtistKeys = meta.featuredKeys
            updated.versionTag = meta.versionTag
            if restoreBackupFields {
                if updated.loudnessDB == nil { updated.loudnessDB = track.loudnessDB }
                if updated.peakLinear == nil { updated.peakLinear = track.peakLinear }
                if track.isFavorite { updated.isFavorite = true }
                if updated.favoritedAt == nil { updated.favoritedAt = backupFavoritedAt }
            }
            return updated
        }

        let insertSQL = """
        INSERT INTO tracks (\(Self.trackColumns))
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        var stmt: OpaquePointer?
        var didInsert = false
        let effectiveFavoritedAt: Double? = track.isFavorite ? (track.favoritedAt ?? track.dateAdded) : nil
        if sqlite3_prepare_v2(db, insertSQL, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, track.id)
            bindText(stmt, 2, safeTitle)
            bindText(stmt, 3, safeArtist)
            bindText(stmt, 4, track.album)
            sqlite3_bind_double(stmt, 5, track.duration)
            bindText(stmt, 6, track.genre)
            bindText(stmt, 7, track.tags)
            bindText(stmt, 8, track.sourceID)
            bindText(stmt, 9, track.remoteID)
            bindText(stmt, 10, track.remoteURL)
            bindText(stmt, 11, track.artworkRemoteURL)
            bindText(stmt, 12, track.relativeArtworkPath)
            bindText(stmt, 13, track.relativeAudioPath)
            bindBlob(stmt, 14, track.hlsBookmarkData)
            bindText(stmt, 15, track.hlsRelativePath)
            bindText(stmt, 16, track.contentHash)
            bindText(stmt, 17, track.format)
            sqlite3_bind_int64(stmt, 18, track.fileSize)
            bindText(stmt, 19, track.downloadState.rawValue)
            bindText(stmt, 20, track.downloadError)
            sqlite3_bind_double(stmt, 21, track.dateAdded)
            sqlite3_bind_int(stmt, 22, track.isDiscovery ? 1 : 0)
            bindText(stmt, 23, meta.canonical)
            bindText(stmt, 24, meta.cleanTitle)
            bindText(stmt, 25, meta.artistKey)
            bindText(stmt, 26, featuredJSON)
            bindText(stmt, 27, meta.versionTag)
            bindDoubleOptional(stmt, 28, track.loudnessDB)
            bindDoubleOptional(stmt, 29, track.peakLinear)
            sqlite3_bind_int(stmt, 30, track.isFavorite ? 1 : 0)
            bindDoubleOptional(stmt, 31, effectiveFavoritedAt)
            didInsert = stepWriteUnsafe(stmt, context: "upsertTrack.insert")
        }
        sqlite3_finalize(stmt)
        if didInsert {
            seedArtistDisplayNamesUnsafe(seedPairs)
        }
        var resolvedTrack = track
        resolvedTrack.title = safeTitle
        resolvedTrack.artist = safeArtist
        resolvedTrack.canonicalArtist = meta.canonical
        resolvedTrack.cleanTitle = meta.cleanTitle
        resolvedTrack.artistKey = meta.artistKey
        resolvedTrack.featuredArtistKeys = meta.featuredKeys
        resolvedTrack.versionTag = meta.versionTag
        resolvedTrack.favoritedAt = effectiveFavoritedAt
        return resolvedTrack
    }

    func batchUpsertTracks(_ tracks: [Track], restoreBackupFields: Bool = false) -> [Track] {
        queue.sync {
            var result: [Track] = []
            result.reserveCapacity(tracks.count)
            let committed = withTransactionUnsafe {
                for t in tracks {
                    result.append(upsertTrackUnsafe(t, restoreBackupFields: restoreBackupFields))
                }
                return true
            }
            return committed ? result : []
        }
    }

    private func fetchTrackBySourceUnsafe(sourceID: String, remoteID: String) -> Track? {
        guard let db = db else { return nil }
        let sql = "SELECT \(Self.trackColumns) FROM tracks WHERE source_id = ? AND remote_id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        var track: Track?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, sourceID)
            bindText(stmt, 2, remoteID)
            if sqlite3_step(stmt) == SQLITE_ROW {
                track = readTrack(stmt)
            }
        }
        sqlite3_finalize(stmt)
        return track
    }

    private func fetchTrackUnsafe(id: String) -> Track? {
        guard let db = db else { return nil }
        let sql = "SELECT \(Self.trackColumns) FROM tracks WHERE id = ? LIMIT 1;"
        var stmt: OpaquePointer?
        var track: Track?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, id)
            if sqlite3_step(stmt) == SQLITE_ROW {
                track = readTrack(stmt)
            }
        }
        sqlite3_finalize(stmt)
        return track
    }

    func fetchTrack(id: String) -> Track? {
        queue.sync { fetchTrackUnsafe(id: id) }
    }

    func fetchTrackDownloadState(id: String) -> DownloadState? {
        queue.sync {
            guard let db = db else { return nil }
            let sql = "SELECT download_state FROM tracks WHERE id = ? LIMIT 1;"
            var stmt: OpaquePointer?
            var state: DownloadState?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, id)
                if sqlite3_step(stmt) == SQLITE_ROW, let raw = colText(stmt, 0) {
                    state = DownloadState(rawValue: raw)
                }
            }
            sqlite3_finalize(stmt)
            return state
        }
    }

    func fetchTrack(byContentHash hash: String) -> Track? {
        queue.sync {
            guard let db = db else { return nil }
            let sql = "SELECT \(Self.trackColumns) FROM tracks WHERE content_hash = ? LIMIT 1;"
            var stmt: OpaquePointer?
            var track: Track?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, hash)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    track = readTrack(stmt)
                }
            }
            sqlite3_finalize(stmt)
            return track
        }
    }

    func fetchTracks(ids: [String]) -> [Track] {
        guard !ids.isEmpty else { return [] }
        var seen = Set<String>()
        var uniqueIDs: [String] = []
        uniqueIDs.reserveCapacity(ids.count)
        for id in ids where !id.isEmpty && seen.insert(id).inserted {
            uniqueIDs.append(id)
        }
        guard !uniqueIDs.isEmpty else { return [] }

        return queue.sync {
            guard let db = db else { return [] }
            var list: [Track] = []
            list.reserveCapacity(uniqueIDs.count)
            let chunkSize = 400
            for start in stride(from: 0, to: uniqueIDs.count, by: chunkSize) {
                let end = min(start + chunkSize, uniqueIDs.count)
                let chunk = uniqueIDs[start..<end]
                let placeholders = Array(repeating: "?", count: chunk.count).joined(separator: ",")
                let sql = "SELECT \(Self.trackColumns) FROM tracks WHERE id IN (\(placeholders));"
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    for (offset, tid) in chunk.enumerated() {
                        bindText(stmt, Int32(offset + 1), tid)
                    }
                    while sqlite3_step(stmt) == SQLITE_ROW {
                        list.append(readTrack(stmt))
                    }
                }
                sqlite3_finalize(stmt)
            }
            return list
        }
    }

    private func fetchAllTracksUnsafe() -> [Track] {
        guard let db = db else { return [] }
        let sql = "SELECT \(Self.trackColumns) FROM tracks ORDER BY date_added DESC;"
        var stmt: OpaquePointer?
        var list: [Track] = []
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                list.append(readTrack(stmt))
            }
        }
        sqlite3_finalize(stmt)
        return list
    }

    func fetchAllTracks() -> [Track] {
        queue.sync { fetchAllTracksUnsafe() }
    }

    func fetchTracks(byDownloadStates states: [DownloadState]) -> [Track] {
        guard !states.isEmpty else { return [] }
        return queue.sync {
            guard let db = db else { return [] }
            let placeholders = states.map { _ in "?" }.joined(separator: ",")
            let sql = "SELECT \(Self.trackColumns) FROM tracks WHERE download_state IN (\(placeholders)) ORDER BY date_added ASC;"
            var stmt: OpaquePointer?
            var list: [Track] = []
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                for (i, state) in states.enumerated() {
                    bindText(stmt, Int32(i + 1), state.rawValue)
                }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    list.append(readTrack(stmt))
                }
            }
            sqlite3_finalize(stmt)
            return list
        }
    }

    func updateDownloadState(
        trackID: String,
        state: DownloadState,
        relativeAudioPath: String? = nil,
        hlsBookmarkData: Data? = nil,
        hlsRelativePath: String? = nil,
        format: String? = nil,
        fileSize: Int64? = nil,
        error: String? = nil,
        clearMediaPaths: Bool = false
    ) {
        queue.sync {
            guard let db = db else { return }
            if clearMediaPaths {
                let sql = """
                UPDATE tracks
                SET download_state = ?, relative_audio_path = NULL, hls_bookmark_data = NULL,
                    hls_relative_path = NULL, file_size = 0, download_error = ?
                WHERE id = ?;
                """
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    bindText(stmt, 1, state.rawValue)
                    bindText(stmt, 2, error)
                    bindText(stmt, 3, trackID)
                    stepWriteUnsafe(stmt, context: "updateDownloadState.clear")
                }
                sqlite3_finalize(stmt)
                return
            }

            let clearsDiscovery = (state == .queued || state == .downloading || state == .downloaded)
            let sql = """
            UPDATE tracks
            SET download_state = ?,
                relative_audio_path = COALESCE(?, relative_audio_path),
                hls_bookmark_data = COALESCE(?, hls_bookmark_data),
                hls_relative_path = COALESCE(?, hls_relative_path),
                format = COALESCE(?, format),
                file_size = COALESCE(?, file_size),
                download_error = ?\(clearsDiscovery ? ", is_discovery = 0" : "")
            WHERE id = ?;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, state.rawValue)
                bindText(stmt, 2, relativeAudioPath)
                bindBlob(stmt, 3, hlsBookmarkData)
                bindText(stmt, 4, hlsRelativePath)
                bindText(stmt, 5, format)
                if let size = fileSize {
                    sqlite3_bind_int64(stmt, 6, size)
                } else {
                    sqlite3_bind_null(stmt, 6)
                }
                bindText(stmt, 7, error)
                bindText(stmt, 8, trackID)
                stepWriteUnsafe(stmt, context: "updateDownloadState")
            }
            sqlite3_finalize(stmt)
        }
    }

    func updateArtworkPath(trackID: String, relativeArtworkPath: String) {
        queue.sync {
            guard let db = db else { return }
            let sql = "UPDATE tracks SET relative_artwork_path = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, relativeArtworkPath)
                bindText(stmt, 2, trackID)
                stepWriteUnsafe(stmt, context: "updateArtworkPath")
            }
            sqlite3_finalize(stmt)
        }
    }

    func fetchLocalOrUnrecoverableArtworkFilenames() -> Set<String> {
        queue.sync {
            guard let db = db else { return [] }
            let sql = """
            SELECT DISTINCT relative_artwork_path
            FROM tracks
            WHERE relative_artwork_path IS NOT NULL
              AND relative_artwork_path != ''
              AND (source_id = 'local' OR artwork_remote_url IS NULL OR artwork_remote_url = '');
            """
            var stmt: OpaquePointer?
            var set = Set<String>()
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let path = colText(stmt, 0), !path.isEmpty {
                        set.insert(path)
                    }
                }
            }
            sqlite3_finalize(stmt)
            return set
        }
    }

    func clearAllArtworkPaths() {
        queue.sync {
            executeUnsafe("""
            UPDATE tracks
            SET relative_artwork_path = NULL
            WHERE source_id != 'local'
              AND artwork_remote_url IS NOT NULL
              AND artwork_remote_url != '';
            """)
        }
    }

    func deleteTrack(id: String) {
        let deletedTrack: Track? = queue.sync {
            guard let db = db else { return nil }
            let existing = fetchTrackUnsafe(id: id)
            let sql = "DELETE FROM tracks WHERE id = ?;"
            var stmt: OpaquePointer?
            var deleted = false
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, id)
                deleted = stepWriteUnsafe(stmt, context: "deleteTrack") && sqlite3_changes(db) > 0
            }
            sqlite3_finalize(stmt)
            return deleted ? existing : nil
        }
        if let track = deletedTrack {
            StorageManager.shared.deleteAllMedia(for: track)
        }
    }

    // MARK: - Integrity Verification & Orphan Cleanup

    func verifyOfflineIntegrity(activeDownloadTrackIDs: Set<String> = []) -> Int {
        let downloaded = fetchTracks(byDownloadStates: [.downloaded])
        let stuck = fetchTracks(byDownloadStates: [.downloading]).filter { !activeDownloadTrackIDs.contains($0.id) }
        let fm = FileManager.default

        var invalidTracks: [Track] = []
        var refreshedHLS: [(id: String, bookmark: Data?, relPath: String?)] = []

        for track in downloaded {
            var valid = false
            if let rel = track.relativeAudioPath {
                let url = StorageManager.shared.resolveAudioURL(relativePath: rel)
                valid = fm.fileExists(atPath: url.path)
            } else if track.hlsBookmarkData != nil || track.hlsRelativePath != nil {
                if let resolved = StorageManager.shared.resolveHLSAsset(
                    bookmarkData: track.hlsBookmarkData,
                    fallbackRelativePath: track.hlsRelativePath,
                    refreshBookmark: true
                ) {
                    valid = true
                    let needsBookmarkUpdate = resolved.refreshedBookmark != nil
                    let needsPathUpdate = (track.hlsRelativePath == nil && resolved.relativePath != nil)
                    if needsBookmarkUpdate || needsPathUpdate {
                        refreshedHLS.append((track.id, resolved.refreshedBookmark, resolved.relativePath))
                    }
                }
            }
            if !valid {
                invalidTracks.append(track)
            }
        }

        if invalidTracks.isEmpty && refreshedHLS.isEmpty && stuck.isEmpty {
            return 0
        }

        return queue.sync {
            guard let db = db else { return 0 }
            var resetCount = 0
            let committed = withTransactionUnsafe {
                var ok = true
                if !invalidTracks.isEmpty {
                    let sql = """
                    UPDATE tracks
                    SET download_state = 'notDownloaded', relative_audio_path = NULL, hls_bookmark_data = NULL,
                        hls_relative_path = NULL, file_size = 0, download_error = NULL
                    WHERE id = ?
                      AND download_state = 'downloaded'
                      AND relative_audio_path IS ?
                      AND hls_relative_path IS ?;
                    """
                    var stmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                        for track in invalidTracks {
                            sqlite3_reset(stmt)
                            bindText(stmt, 1, track.id)
                            bindText(stmt, 2, track.relativeAudioPath)
                            bindText(stmt, 3, track.hlsRelativePath)
                            if stepWriteUnsafe(stmt, context: "verifyOfflineIntegrity.invalid") {
                                resetCount += Int(sqlite3_changes(db))
                            } else {
                                ok = false
                            }
                        }
                    } else {
                        ok = false
                    }
                    sqlite3_finalize(stmt)
                }

                if ok && !refreshedHLS.isEmpty {
                    let sql = """
                    UPDATE tracks
                    SET hls_bookmark_data = COALESCE(?, hls_bookmark_data),
                        hls_relative_path = COALESCE(?, hls_relative_path)
                    WHERE id = ?
                      AND download_state = 'downloaded';
                    """
                    var stmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                        for item in refreshedHLS {
                            sqlite3_reset(stmt)
                            bindBlob(stmt, 1, item.bookmark)
                            bindText(stmt, 2, item.relPath)
                            bindText(stmt, 3, item.id)
                            ok = stepWriteUnsafe(stmt, context: "verifyOfflineIntegrity.refreshHLS") && ok
                        }
                    } else {
                        ok = false
                    }
                    sqlite3_finalize(stmt)
                }

                if ok && !stuck.isEmpty {
                    let sql = "UPDATE tracks SET download_state = 'queued' WHERE id = ? AND download_state = 'downloading';"
                    var stmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                        for t in stuck {
                            sqlite3_reset(stmt)
                            bindText(stmt, 1, t.id)
                            ok = stepWriteUnsafe(stmt, context: "verifyOfflineIntegrity.stuck") && ok
                        }
                    } else {
                        ok = false
                    }
                    sqlite3_finalize(stmt)
                }
                return ok
            }
            return committed ? resetCount : 0
        }
    }

    /// Deep decodability check for manually triggered integrity verification in Settings.
    /// Removes corrupted files and resets their state to `.notDownloaded`.
    func verifyOfflineAudioDecodability() async -> Int {
        let downloaded = fetchTracks(byDownloadStates: [.downloaded])
        var brokenTracks: [Track] = []

        for track in downloaded {
            if Task.isCancelled { break }
            if let rel = track.relativeAudioPath {
                let url = StorageManager.shared.resolveAudioURL(relativePath: rel)
                if await StorageManager.validateAudioDecodability(at: url, fileExtension: url.pathExtension) != nil {
                    brokenTracks.append(track)
                }
            } else if track.hlsBookmarkData != nil || track.hlsRelativePath != nil {
                if let resolved = StorageManager.shared.resolveHLSAsset(
                    bookmarkData: track.hlsBookmarkData,
                    fallbackRelativePath: track.hlsRelativePath
                ) {
                    if await StorageManager.validateAudioDecodability(at: resolved.url, fileExtension: "movpkg") != nil {
                        brokenTracks.append(track)
                    }
                } else {
                    brokenTracks.append(track)
                }
            } else {
                brokenTracks.append(track)
            }
        }

        guard !brokenTracks.isEmpty else { return 0 }

        let confirmedResetTracks: [Track] = queue.sync {
            guard let db = db else { return [] }
            var resetList: [Track] = []
            let committed = withTransactionUnsafe {
                let sql = """
                UPDATE tracks
                SET download_state = 'notDownloaded', relative_audio_path = NULL, hls_bookmark_data = NULL,
                    hls_relative_path = NULL, file_size = 0, download_error = NULL
                WHERE id = ?
                  AND download_state = 'downloaded'
                  AND relative_audio_path IS ?
                  AND hls_relative_path IS ?;
                """
                var stmt: OpaquePointer?
                var ok = true
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    for track in brokenTracks {
                        sqlite3_reset(stmt)
                        bindText(stmt, 1, track.id)
                        bindText(stmt, 2, track.relativeAudioPath)
                        bindText(stmt, 3, track.hlsRelativePath)
                        if stepWriteUnsafe(stmt, context: "verifyOfflineAudioDecodability") {
                            if sqlite3_changes(db) > 0 {
                                resetList.append(track)
                            }
                        } else {
                            ok = false
                        }
                    }
                } else {
                    ok = false
                }
                sqlite3_finalize(stmt)
                return ok
            }
            return committed ? resetList : []
        }

        for track in confirmedResetTracks {
            StorageManager.shared.deleteAudio(for: track)
        }
        return confirmedResetTracks.count
    }

    @discardableResult
    func cleanupOrphanedDiskFiles() -> Int {
        let all = fetchAllTracks()
        let audioRefs = Set(all.compactMap(\.relativeAudioPath))
        let artRefs = Set(all.compactMap(\.relativeArtworkPath))
        return StorageManager.shared.cleanupOrphanedFiles(
            referencedAudioPaths: audioRefs,
            referencedArtworkPaths: artRefs
        )
    }

    // MARK: - Playlists

    @discardableResult
    func createPlaylist(title: String, sourceURL: String? = nil) -> Playlist {
        let playlist = Playlist(
            id: UUID().uuidString,
            title: title.isEmpty ? "Новый плейлист" : title,
            sourceURL: sourceURL,
            artworkPath: nil,
            createdAt: Date().timeIntervalSince1970
        )
        insertPlaylist(playlist)
        return playlist
    }

    private func insertPlaylistUnsafe(_ playlist: Playlist) {
        guard let db = db else { return }
        let sql = "INSERT OR IGNORE INTO playlists (id, title, source_url, artwork_path, created_at) VALUES (?, ?, ?, ?, ?);"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, playlist.id)
            bindText(stmt, 2, playlist.title)
            bindText(stmt, 3, playlist.sourceURL)
            bindText(stmt, 4, playlist.artworkPath)
            sqlite3_bind_double(stmt, 5, playlist.createdAt)
            stepWriteUnsafe(stmt, context: "insertPlaylist")
        }
        sqlite3_finalize(stmt)
    }

    func insertPlaylist(_ playlist: Playlist) {
        queue.sync { insertPlaylistUnsafe(playlist) }
    }

    private func fetchPlaylistsUnsafe() -> [Playlist] {
        guard let db = db else { return [] }
        let sql = """
        SELECT p.id, p.title, p.source_url, p.artwork_path, p.created_at,
               COUNT(pt.track_id) AS total_count,
               SUM(CASE WHEN t.download_state = 'downloaded' THEN 1 ELSE 0 END) AS offline_count,
               (SELECT COUNT(*) FROM playlist_missing_tracks pmt WHERE pmt.playlist_id = p.id) AS missing_count
        FROM playlists p
        LEFT JOIN playlist_tracks pt ON p.id = pt.playlist_id
        LEFT JOIN tracks t ON pt.track_id = t.id
        GROUP BY p.id
        ORDER BY p.created_at DESC;
        """
        var stmt: OpaquePointer?
        var list: [Playlist] = []
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                list.append(Playlist(
                    id: colText(stmt, 0) ?? "",
                    title: colText(stmt, 1) ?? "",
                    sourceURL: colText(stmt, 2),
                    artworkPath: colText(stmt, 3),
                    createdAt: sqlite3_column_double(stmt, 4),
                    trackCount: Int(sqlite3_column_int(stmt, 5)),
                    offlineCount: Int(sqlite3_column_int(stmt, 6)),
                    missingCount: Int(sqlite3_column_int(stmt, 7))
                ))
            }
        }
        sqlite3_finalize(stmt)
        return list
    }

    func fetchPlaylists() -> [Playlist] {
        queue.sync { fetchPlaylistsUnsafe() }
    }

    func deletePlaylist(id: String) {
        queue.sync {
            guard let db = db else { return }
            let sql = "DELETE FROM playlists WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, id)
                stepWriteUnsafe(stmt, context: "deletePlaylist")
            }
            sqlite3_finalize(stmt)
        }
    }

    @discardableResult
    private func setPlaylistTracksUnsafe(playlistID: String, trackIDs: [String]) -> Bool {
        guard let db = db else { return false }
        var ok = true
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM playlist_tracks WHERE playlist_id = ?;", -1, &delStmt, nil) == SQLITE_OK {
            bindText(delStmt, 1, playlistID)
            ok = stepWriteUnsafe(delStmt, context: "setPlaylistTracks.delete") && ok
        } else {
            ok = false
        }
        sqlite3_finalize(delStmt)

        guard ok else { return false }

        var insStmt: OpaquePointer?
        let sql = "INSERT OR IGNORE INTO playlist_tracks (playlist_id, track_id, position) VALUES (?, ?, ?);"
        if sqlite3_prepare_v2(db, sql, -1, &insStmt, nil) == SQLITE_OK {
            for (idx, tid) in trackIDs.enumerated() {
                sqlite3_reset(insStmt)
                bindText(insStmt, 1, playlistID)
                bindText(insStmt, 2, tid)
                sqlite3_bind_int(insStmt, 3, Int32(clamping: idx))
                ok = stepWriteUnsafe(insStmt, context: "setPlaylistTracks.insert") && ok
            }
        } else {
            ok = false
        }
        sqlite3_finalize(insStmt)

        guard ok else { return false }

        var clearStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "UPDATE tracks SET is_discovery = 0 WHERE id = ?;", -1, &clearStmt, nil) == SQLITE_OK {
            for tid in trackIDs {
                sqlite3_reset(clearStmt)
                bindText(clearStmt, 1, tid)
                ok = stepWriteUnsafe(clearStmt, context: "setPlaylistTracks.clearDiscovery") && ok
            }
        } else {
            ok = false
        }
        sqlite3_finalize(clearStmt)
        return ok
    }

    func setPlaylistTracks(playlistID: String, trackIDs: [String]) {
        queue.sync {
            withTransactionUnsafe {
                setPlaylistTracksUnsafe(playlistID: playlistID, trackIDs: trackIDs)
            }
        }
    }

    func addTrackToPlaylist(playlistID: String, trackID: String) {
        queue.sync {
            guard let db = db else { return }
            let sql = """
            INSERT OR IGNORE INTO playlist_tracks (playlist_id, track_id, position)
            VALUES (?, ?, COALESCE((SELECT MAX(position) + 1 FROM playlist_tracks WHERE playlist_id = ?), 0));
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, playlistID)
                bindText(stmt, 2, trackID)
                bindText(stmt, 3, playlistID)
                stepWriteUnsafe(stmt, context: "addTrackToPlaylist")
            }
            sqlite3_finalize(stmt)
            clearDiscoveryFlagUnsafe(trackID: trackID)
        }
    }

    func addTracksToPlaylist(playlistID: String, trackIDs: [String]) {
        guard !trackIDs.isEmpty else { return }
        queue.sync {
            guard let db = db else { return }
            withTransactionUnsafe {
                var ok = true
                var nextPos: Int32 = 0
                var maxStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(position) + 1, 0) FROM playlist_tracks WHERE playlist_id = ?;", -1, &maxStmt, nil) == SQLITE_OK {
                    bindText(maxStmt, 1, playlistID)
                    if sqlite3_step(maxStmt) == SQLITE_ROW {
                        nextPos = sqlite3_column_int(maxStmt, 0)
                    }
                } else {
                    ok = false
                }
                sqlite3_finalize(maxStmt)
                guard ok else { return false }

                var insStmt: OpaquePointer?
                let insSql = "INSERT OR IGNORE INTO playlist_tracks (playlist_id, track_id, position) VALUES (?, ?, ?);"
                if sqlite3_prepare_v2(db, insSql, -1, &insStmt, nil) == SQLITE_OK {
                    for tid in trackIDs {
                        sqlite3_reset(insStmt)
                        bindText(insStmt, 1, playlistID)
                        bindText(insStmt, 2, tid)
                        sqlite3_bind_int(insStmt, 3, nextPos)
                        if stepWriteUnsafe(insStmt, context: "addTracksToPlaylist.insert") {
                            if sqlite3_changes(db) > 0 {
                                nextPos = nextPos &+ 1
                            }
                        } else {
                            ok = false
                        }
                    }
                } else {
                    ok = false
                }
                sqlite3_finalize(insStmt)
                guard ok else { return false }

                var clearStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "UPDATE tracks SET is_discovery = 0 WHERE id = ?;", -1, &clearStmt, nil) == SQLITE_OK {
                    for tid in trackIDs {
                        sqlite3_reset(clearStmt)
                        bindText(clearStmt, 1, tid)
                        ok = stepWriteUnsafe(clearStmt, context: "addTracksToPlaylist.clearDiscovery") && ok
                    }
                } else {
                    ok = false
                }
                sqlite3_finalize(clearStmt)
                return ok
            }
        }
    }

    func fetchPlaylistTrackIDs() -> Set<String> {
        queue.sync {
            guard let db = db else { return [] }
            let sql = "SELECT DISTINCT track_id FROM playlist_tracks;"
            var stmt: OpaquePointer?
            var set = Set<String>()
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let tid = colText(stmt, 0) {
                        set.insert(tid)
                    }
                }
            }
            sqlite3_finalize(stmt)
            return set
        }
    }

    func removeTrackFromPlaylist(playlistID: String, trackID: String) {
        queue.sync {
            guard let db = db else { return }
            let sql = "DELETE FROM playlist_tracks WHERE playlist_id = ? AND track_id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, playlistID)
                bindText(stmt, 2, trackID)
                stepWriteUnsafe(stmt, context: "removeTrackFromPlaylist")
            }
            sqlite3_finalize(stmt)
        }
    }

    func fetchTracks(inPlaylist playlistID: String, limit: Int? = nil) -> [Track] {
        queue.sync {
            guard let db = db else { return [] }
            let cols = Self.trackColumns
                .split(separator: ",")
                .map { "t." + $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .joined(separator: ", ")
            let limitClause = (limit.map { $0 > 0 } == true) ? " LIMIT ?" : ""
            let sql = """
            SELECT \(cols)
            FROM playlist_tracks pt
            JOIN tracks t ON t.id = pt.track_id
            WHERE pt.playlist_id = ?
            ORDER BY pt.position ASC\(limitClause);
            """
            var stmt: OpaquePointer?
            var list: [Track] = []
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, playlistID)
                if let limit, limit > 0 {
                    sqlite3_bind_int(stmt, 2, Int32(clamping: limit))
                }
                while sqlite3_step(stmt) == SQLITE_ROW {
                    list.append(readTrack(stmt))
                }
            }
            sqlite3_finalize(stmt)
            return list
        }
    }

    // MARK: - Listening Events & Feedback

    func recordListeningEvent(trackID: String, startedAt: TimeInterval, listenedDuration: Double, completionRatio: Double, wasSkipped: Bool) {
        queue.sync {
            guard let db = db else { return }
            let sql = "INSERT INTO listening_events (track_id, started_at, listened_duration, completion_ratio, was_skipped) VALUES (?, ?, ?, ?, ?);"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, trackID)
                sqlite3_bind_double(stmt, 2, startedAt)
                sqlite3_bind_double(stmt, 3, listenedDuration)
                sqlite3_bind_double(stmt, 4, completionRatio)
                sqlite3_bind_int(stmt, 5, wasSkipped ? 1 : 0)
                stepWriteUnsafe(stmt, context: "recordListeningEvent")
            }
            sqlite3_finalize(stmt)
        }
    }

    func fetchListeningEvents(limit: Int = 2000) -> [ListeningEvent] {
        queue.sync {
            guard let db = db else { return [] }
            let sql = "SELECT id, track_id, started_at, listened_duration, completion_ratio, was_skipped FROM listening_events ORDER BY started_at DESC LIMIT ?;"
            var stmt: OpaquePointer?
            var list: [ListeningEvent] = []
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, Int32(clamping: limit))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    list.append(ListeningEvent(
                        id: sqlite3_column_int64(stmt, 0),
                        trackID: colText(stmt, 1) ?? "",
                        startedAt: sqlite3_column_double(stmt, 2),
                        listenedDuration: sqlite3_column_double(stmt, 3),
                        completionRatio: sqlite3_column_double(stmt, 4),
                        wasSkipped: sqlite3_column_int(stmt, 5) == 1
                    ))
                }
            }
            sqlite3_finalize(stmt)
            return list
        }
    }

    func fetchRecentlyPlayedTracks(limit: Int = 12) -> [Track] {
        queue.sync {
            guard let db = db else { return [] }
            let cols = Self.trackColumns
                .split(separator: ",")
                .map { "t." + $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .joined(separator: ", ")
            let sql = """
            SELECT \(cols)
            FROM tracks t
            JOIN (
                SELECT track_id, MAX(started_at) AS last_played
                FROM listening_events
                GROUP BY track_id
            ) le ON t.id = le.track_id
            ORDER BY le.last_played DESC
            LIMIT ?;
            """
            var stmt: OpaquePointer?
            var list: [Track] = []
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, Int32(clamping: limit))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    list.append(readTrack(stmt))
                }
            }
            sqlite3_finalize(stmt)
            return list
        }
    }

    func fetchTopTrackIDs(since timestamp: TimeInterval, limit: Int = 25) -> [String] {
        queue.sync {
            guard let db = db else { return [] }
            let sql = """
            SELECT track_id,
                   SUM(CASE WHEN completion_ratio >= ? THEN 1 ELSE 0 END) AS completions,
                   COUNT(*) AS total_plays
            FROM listening_events
            WHERE started_at >= ?
            GROUP BY track_id
            ORDER BY completions DESC, total_plays DESC
            LIMIT ?;
            """
            var stmt: OpaquePointer?
            var list: [String] = []
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_double(stmt, 1, Self.completionThreshold)
                sqlite3_bind_double(stmt, 2, timestamp)
                sqlite3_bind_int(stmt, 3, Int32(clamping: limit))
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let tid = colText(stmt, 0) {
                        list.append(tid)
                    }
                }
            }
            sqlite3_finalize(stmt)
            return list
        }
    }

    func fetchPlayedTrackIDs() -> Set<String> {
        queue.sync {
            guard let db = db else { return [] }
            let sql = "SELECT DISTINCT track_id FROM listening_events;"
            var stmt: OpaquePointer?
            var set = Set<String>()
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let tid = colText(stmt, 0) {
                        set.insert(tid)
                    }
                }
            }
            sqlite3_finalize(stmt)
            return set
        }
    }

    private func setFeedbackUnsafe(trackID: String, status: TrackFeedbackStatus) {
        guard let db = db else { return }
        let sql = """
        INSERT INTO track_feedback (track_id, status, updated_at)
        VALUES (?, ?, ?)
        ON CONFLICT(track_id) DO UPDATE SET status = excluded.status, updated_at = excluded.updated_at;
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, trackID)
            sqlite3_bind_int(stmt, 2, Int32(status.rawValue))
            sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
            stepWriteUnsafe(stmt, context: "setFeedback")
        }
        sqlite3_finalize(stmt)
        if status == .liked {
            clearDiscoveryFlagUnsafe(trackID: trackID)
        }
    }

    func setFeedback(trackID: String, status: TrackFeedbackStatus) {
        queue.sync { setFeedbackUnsafe(trackID: trackID, status: status) }
    }

    func setFavorite(trackID: String, isFavorite: Bool, favoritedAt: TimeInterval = Date().timeIntervalSince1970) {
        queue.sync {
            guard let db = db else { return }
            let sql = """
            UPDATE tracks
            SET is_favorite = ?,
                favorited_at = ?\(isFavorite ? ", is_discovery = 0" : "")
            WHERE id = ?;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_int(stmt, 1, isFavorite ? 1 : 0)
                if isFavorite {
                    sqlite3_bind_double(stmt, 2, favoritedAt)
                } else {
                    sqlite3_bind_null(stmt, 2)
                }
                bindText(stmt, 3, trackID)
                stepWriteUnsafe(stmt, context: "setFavorite")
            }
            sqlite3_finalize(stmt)
        }
    }

    func fetchFavoriteTracks() -> [Track] {
        queue.sync {
            guard let db = db else { return [] }
            let sql = """
            SELECT \(Self.trackColumns)
            FROM tracks
            WHERE is_favorite = 1
            ORDER BY favorited_at DESC;
            """
            var stmt: OpaquePointer?
            var list: [Track] = []
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    list.append(readTrack(stmt))
                }
            }
            sqlite3_finalize(stmt)
            return list
        }
    }

    func updateTrackLoudness(trackID: String, loudnessDB: Double, peakLinear: Double) {
        guard loudnessDB.isFinite && peakLinear.isFinite else { return }
        queue.sync {
            guard let db = db else { return }
            let sql = "UPDATE tracks SET loudness_db = ?, peak_linear = ? WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindDoubleOptional(stmt, 1, loudnessDB)
                bindDoubleOptional(stmt, 2, peakLinear)
                bindText(stmt, 3, trackID)
                stepWriteUnsafe(stmt, context: "updateTrackLoudness")
            }
            sqlite3_finalize(stmt)
        }
    }

    func fetchNextTrackNeedingLoudnessAnalysis(excludingIDs: Set<String> = []) -> Track? {
        queue.sync {
            guard let db = db else { return nil }
            let maxSQLParams = 400
            if excludingIDs.count > maxSQLParams {
                let idSQL = """
                SELECT id
                FROM tracks
                WHERE download_state = 'downloaded'
                  AND relative_audio_path IS NOT NULL
                  AND loudness_db IS NULL
                ORDER BY date_added DESC;
                """
                var idStmt: OpaquePointer?
                var candidateID: String?
                if sqlite3_prepare_v2(db, idSQL, -1, &idStmt, nil) == SQLITE_OK {
                    while sqlite3_step(idStmt) == SQLITE_ROW {
                        if let tid = colText(idStmt, 0), !excludingIDs.contains(tid) {
                            candidateID = tid
                            break
                        }
                    }
                }
                sqlite3_finalize(idStmt)
                guard let targetID = candidateID else { return nil }
                return fetchTrackUnsafe(id: targetID)
            }

            let sql: String
            if excludingIDs.isEmpty {
                sql = """
                SELECT \(Self.trackColumns)
                FROM tracks
                WHERE download_state = 'downloaded'
                  AND relative_audio_path IS NOT NULL
                  AND loudness_db IS NULL
                ORDER BY date_added DESC
                LIMIT 1;
                """
            } else {
                let placeholders = Array(repeating: "?", count: excludingIDs.count).joined(separator: ",")
                sql = """
                SELECT \(Self.trackColumns)
                FROM tracks
                WHERE download_state = 'downloaded'
                  AND relative_audio_path IS NOT NULL
                  AND loudness_db IS NULL
                  AND id NOT IN (\(placeholders))
                ORDER BY date_added DESC
                LIMIT 1;
                """
            }
            var stmt: OpaquePointer?
            var result: Track?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                for (idx, eid) in excludingIDs.enumerated() {
                    bindText(stmt, Int32(idx + 1), eid)
                }
                if sqlite3_step(stmt) == SQLITE_ROW {
                    result = readTrack(stmt)
                }
            }
            sqlite3_finalize(stmt)
            return result
        }
    }

    private func fetchAllFeedbackUnsafe() -> [String: TrackFeedbackStatus] {
        guard let db = db else { return [:] }
        let sql = "SELECT track_id, status FROM track_feedback;"
        var stmt: OpaquePointer?
        var map: [String: TrackFeedbackStatus] = [:]
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            while sqlite3_step(stmt) == SQLITE_ROW {
                if let id = colText(stmt, 0),
                   let st = TrackFeedbackStatus(rawValue: Int(sqlite3_column_int(stmt, 1))) {
                    map[id] = st
                }
            }
        }
        sqlite3_finalize(stmt)
        return map
    }

    func fetchAllFeedback() -> [String: TrackFeedbackStatus] {
        queue.sync { fetchAllFeedbackUnsafe() }
    }

    func resetRecommendations() {
        queue.sync {
            withTransactionUnsafe {
                var ok = executeUnsafe("DELETE FROM listening_events;")
                ok = executeUnsafe("DELETE FROM track_feedback;") && ok
                return ok
            }
        }
    }

    func exportBackupJSON() -> Data? {
        let payload: LibraryBackupPayload? = queue.sync {
            guard let db = db else { return nil }
            let began = executeUnsafe("BEGIN DEFERRED;")
            defer {
                if began && !executeUnsafe("COMMIT;") {
                    executeUnsafe("ROLLBACK;")
                }
            }

            let rawTracks = fetchAllTracksUnsafe()
            let idToPair = Dictionary(
                rawTracks.map { ($0.id, "\($0.sourceID)::\($0.remoteID)") },
                uniquingKeysWith: { first, _ in first }
            )
            let tracks = rawTracks.map { t -> Track in
                var copy = t
                if copy.sourceID != "local" {
                    copy.relativeAudioPath = nil
                    copy.hlsBookmarkData = nil
                    copy.hlsRelativePath = nil
                    copy.relativeArtworkPath = nil
                }
                return copy
            }

            let playlists = fetchPlaylistsUnsafe()
            var playlistPairsMap: [String: [String]] = [:]
            let ptSQL = """
            SELECT pt.playlist_id, t.source_id, t.remote_id
            FROM playlist_tracks pt
            JOIN tracks t ON t.id = pt.track_id
            ORDER BY pt.playlist_id, pt.position ASC;
            """
            var ptStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, ptSQL, -1, &ptStmt, nil) == SQLITE_OK {
                while sqlite3_step(ptStmt) == SQLITE_ROW {
                    if let pid = colText(ptStmt, 0),
                       let src = colText(ptStmt, 1),
                       let rid = colText(ptStmt, 2) {
                        playlistPairsMap[pid, default: []].append("\(src)::\(rid)")
                    }
                }
            }
            sqlite3_finalize(ptStmt)

            let playlistBackups = playlists.map { pl in
                LibraryBackupPayload.PlaylistBackup(
                    title: pl.title,
                    sourceURL: pl.sourceURL,
                    trackSourcePairs: playlistPairsMap[pl.id] ?? [],
                    createdAt: pl.createdAt,
                    artworkPath: pl.artworkPath
                )
            }

            let feedback = fetchAllFeedbackUnsafe().mapValues { $0.rawValue }
            var feedbackByPair: [String: Int] = [:]
            for (tid, st) in feedback {
                if let pair = idToPair[tid] {
                    feedbackByPair[pair] = st
                }
            }

            var listeningEvents: [LibraryBackupPayload.ListeningEventBackup] = []
            let evSQL = "SELECT track_id, started_at, listened_duration, completion_ratio, was_skipped FROM listening_events ORDER BY started_at ASC;"
            var evStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, evSQL, -1, &evStmt, nil) == SQLITE_OK {
                while sqlite3_step(evStmt) == SQLITE_ROW {
                    if let tid = colText(evStmt, 0), let pair = idToPair[tid] {
                        listeningEvents.append(LibraryBackupPayload.ListeningEventBackup(
                            trackSourcePair: pair,
                            startedAt: sqlite3_column_double(evStmt, 1),
                            listenedDuration: sqlite3_column_double(evStmt, 2),
                            completionRatio: sqlite3_column_double(evStmt, 3),
                            wasSkipped: sqlite3_column_int(evStmt, 4) == 1
                        ))
                    }
                }
            }
            sqlite3_finalize(evStmt)

            var followedArtists: [LibraryBackupPayload.FollowedArtistBackup] = []
            let faSQL = "SELECT artist_key, display_name, followed_at FROM followed_artists ORDER BY followed_at DESC;"
            var faStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, faSQL, -1, &faStmt, nil) == SQLITE_OK {
                while sqlite3_step(faStmt) == SQLITE_ROW {
                    if let key = colText(faStmt, 0), let name = colText(faStmt, 1) {
                        followedArtists.append(LibraryBackupPayload.FollowedArtistBackup(
                            artistKey: key,
                            displayName: name,
                            followedAt: sqlite3_column_double(faStmt, 2)
                        ))
                    }
                }
            }
            sqlite3_finalize(faStmt)

            var artistProfiles: [LibraryBackupPayload.ArtistProfileBackup] = []
            let apSQL = "SELECT artist_key, display_name, avatar_url, sc_user_id, is_verified, updated_at FROM artist_profiles;"
            var apStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, apSQL, -1, &apStmt, nil) == SQLITE_OK {
                while sqlite3_step(apStmt) == SQLITE_ROW {
                    if let key = colText(apStmt, 0), let name = colText(apStmt, 1) {
                        artistProfiles.append(LibraryBackupPayload.ArtistProfileBackup(
                            artistKey: key,
                            displayName: name,
                            avatarURL: colText(apStmt, 2),
                            scUserID: colText(apStmt, 3),
                            isVerified: sqlite3_column_int(apStmt, 4) == 1,
                            updatedAt: sqlite3_column_double(apStmt, 5)
                        ))
                    }
                }
            }
            sqlite3_finalize(apStmt)

            var missingTracks: [LibraryBackupPayload.MissingTrackBackup] = []
            let mtSQL = """
            SELECT p.title, p.source_url, m.original_title, m.original_artist, m.duration_ms,
                   m.source_platform, m.reason, m.position, m.created_at
            FROM playlist_missing_tracks m
            JOIN playlists p ON p.id = m.playlist_id
            ORDER BY p.id, m.position ASC, m.created_at ASC;
            """
            var mtStmt: OpaquePointer?
            if sqlite3_prepare_v2(db, mtSQL, -1, &mtStmt, nil) == SQLITE_OK {
                while sqlite3_step(mtStmt) == SQLITE_ROW {
                    missingTracks.append(LibraryBackupPayload.MissingTrackBackup(
                        playlistTitle: colText(mtStmt, 0) ?? "",
                        playlistSourceURL: colText(mtStmt, 1),
                        originalTitle: colText(mtStmt, 2) ?? "",
                        originalArtist: colText(mtStmt, 3) ?? "",
                        durationMs: Int(sqlite3_column_int(mtStmt, 4)),
                        sourcePlatform: colText(mtStmt, 5) ?? "",
                        reason: colText(mtStmt, 6) ?? "",
                        position: Int(sqlite3_column_int(mtStmt, 7)),
                        createdAt: sqlite3_column_double(mtStmt, 8)
                    ))
                }
            }
            sqlite3_finalize(mtStmt)

            return LibraryBackupPayload(
                exportedAt: Date().timeIntervalSince1970,
                tracks: tracks,
                playlists: playlistBackups,
                feedback: feedback,
                feedbackBySourcePair: feedbackByPair,
                listeningEvents: listeningEvents,
                followedArtists: followedArtists,
                artistProfiles: artistProfiles,
                missingTracks: missingTracks
            )
        }
        guard let payload = payload else { return nil }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try? encoder.encode(payload)
    }

    func updateTrackMetadata(trackID: String, title: String, artist: String, album: String, genre: String) {
        let trimmedTitle = title.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedArtist = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let safeTitle = trimmedTitle.isEmpty ? "Без названия" : trimmedTitle
        let safeArtist = trimmedArtist.isEmpty ? "Неизвестный исполнитель" : trimmedArtist
        let resolved = ArtistResolver.resolve(title: safeTitle, uploader: safeArtist, publisherArtist: nil)
        let canonical = resolved.canonicalArtist.trimmingCharacters(in: .whitespacesAndNewlines)
        let cleanTitle = resolved.cleanTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        let artistKey = resolved.artistKey.trimmingCharacters(in: .whitespacesAndNewlines)
        queue.sync {
            guard let db = db else { return }
            let featuredJSON = encodeFeaturedKeys(resolved.featuredArtistKeys)
            let sql = """
            UPDATE tracks
            SET title = ?, artist = ?, album = ?, genre = ?,
                canonical_artist = ?, clean_title = ?, artist_key = ?,
                featured_artist_keys = ?, version_tag = ?
            WHERE id = ?;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, safeTitle)
                bindText(stmt, 2, safeArtist)
                bindText(stmt, 3, album)
                bindText(stmt, 4, genre)
                bindText(stmt, 5, canonical)
                bindText(stmt, 6, cleanTitle)
                bindText(stmt, 7, artistKey)
                bindText(stmt, 8, featuredJSON)
                bindText(stmt, 9, resolved.versionTag)
                bindText(stmt, 10, trackID)
                stepWriteUnsafe(stmt, context: "updateTrackMetadata")
            }
            sqlite3_finalize(stmt)
        }
    }

    func fetchTrackPlayStats(trackID: String) -> (plays: Int, completions: Int) {
        queue.sync {
            guard let db = db else { return (0, 0) }
            let sql = "SELECT COUNT(*), SUM(CASE WHEN completion_ratio >= ? THEN 1 ELSE 0 END) FROM listening_events WHERE track_id = ?;"
            var stmt: OpaquePointer?
            var result = (0, 0)
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_double(stmt, 1, Self.completionThreshold)
                bindText(stmt, 2, trackID)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    result = (Int(sqlite3_column_int(stmt, 0)), Int(sqlite3_column_int(stmt, 1)))
                }
            }
            sqlite3_finalize(stmt)
            return result
        }
    }

    func totalHLSBytes() -> Int64 {
        queue.sync {
            guard let db = db else { return 0 }
            let sql = "SELECT COALESCE(SUM(file_size), 0) FROM tracks WHERE download_state = 'downloaded' AND relative_audio_path IS NULL AND (hls_bookmark_data IS NOT NULL OR hls_relative_path IS NOT NULL);"
            var stmt: OpaquePointer?
            var total: Int64 = 0
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                if sqlite3_step(stmt) == SQLITE_ROW {
                    total = sqlite3_column_int64(stmt, 0)
                }
            }
            sqlite3_finalize(stmt)
            return total
        }
    }

    func importBackupJSON(_ data: Data) throws -> (tracks: Int, playlists: Int) {
        let payload = try JSONDecoder().decode(LibraryBackupPayload.self, from: data)
        let normalizedTracks = payload.tracks.map { t -> Track in
            var copy = t
            if copy.sourceID != "local" {
                copy.relativeAudioPath = nil
                copy.hlsBookmarkData = nil
                copy.hlsRelativePath = nil
                copy.downloadState = .notDownloaded
                copy.fileSize = 0
            } else if !StorageManager.shared.verifyAudioExistsOnDisk(for: copy) {
                copy.relativeAudioPath = nil
                copy.downloadState = .notDownloaded
                copy.fileSize = 0
            }
            copy.relativeArtworkPath = nil
            return copy
        }

        let oldIDToPair = Dictionary(
            payload.tracks.map { ($0.id, "\($0.sourceID)::\($0.remoteID)") },
            uniquingKeysWith: { first, _ in first }
        )

        var importedTracksCount = 0
        var importedPlaylistsCount = 0

        let committed = queue.sync { () -> Bool in
            guard let db = db else { return false }
            return withTransactionUnsafe {
                var storedTracks: [Track] = []
                storedTracks.reserveCapacity(normalizedTracks.count)
                for t in normalizedTracks {
                    storedTracks.append(upsertTrackUnsafe(t, restoreBackupFields: true))
                }
                importedTracksCount = storedTracks.count

                var pairToID: [String: String] = [:]
                for t in storedTracks {
                    pairToID["\(t.sourceID)::\(t.remoteID)"] = t.id
                }

                var playlistIDBySourceURL: [String: String] = [:]
                var playlistIDByLocalTitle: [String: String] = [:]

                for pl in payload.playlists {
                    let trackIDs = pl.trackSourcePairs.compactMap { pairToID[$0] }
                    let targetPlaylist: Playlist
                    if let sourceURL = pl.sourceURL, !sourceURL.isEmpty,
                       let existing = fetchPlaylistUnsafe(bySourceURL: sourceURL) {
                        if !pl.title.isEmpty && existing.title != pl.title {
                            updatePlaylistTitleUnsafe(id: existing.id, title: pl.title)
                        }
                        targetPlaylist = existing
                    } else if pl.sourceURL == nil, let existingLocal = fetchLocalPlaylistUnsafe(byTitle: pl.title) {
                        targetPlaylist = existingLocal
                    } else {
                        let created = Playlist(
                            id: UUID().uuidString,
                            title: pl.title.isEmpty ? "Новый плейлист" : pl.title,
                            sourceURL: pl.sourceURL,
                            artworkPath: pl.artworkPath,
                            createdAt: pl.createdAt ?? Date().timeIntervalSince1970
                        )
                        insertPlaylistUnsafe(created)
                        targetPlaylist = created
                    }

                    if !setPlaylistTracksUnsafe(playlistID: targetPlaylist.id, trackIDs: trackIDs) {
                        return false
                    }
                    if let sourceURL = pl.sourceURL, !sourceURL.isEmpty {
                        playlistIDBySourceURL[sourceURL] = targetPlaylist.id
                    } else {
                        playlistIDByLocalTitle[pl.title] = targetPlaylist.id
                    }
                    importedPlaylistsCount += 1
                }

                if let byPair = payload.feedbackBySourcePair, !byPair.isEmpty {
                    for (pair, rawStatus) in byPair {
                        if let st = TrackFeedbackStatus(rawValue: rawStatus), let newID = pairToID[pair] {
                            setFeedbackUnsafe(trackID: newID, status: st)
                        }
                    }
                } else {
                    for (oldID, rawStatus) in payload.feedback {
                        guard let st = TrackFeedbackStatus(rawValue: rawStatus) else { continue }
                        if let pair = oldIDToPair[oldID], let newID = pairToID[pair] {
                            setFeedbackUnsafe(trackID: newID, status: st)
                        } else if fetchTrackUnsafe(id: oldID) != nil {
                            setFeedbackUnsafe(trackID: oldID, status: st)
                        }
                    }
                }

                if let events = payload.listeningEvents, !events.isEmpty {
                    let evSQL = """
                    INSERT INTO listening_events (track_id, started_at, listened_duration, completion_ratio, was_skipped)
                    SELECT ?, ?, ?, ?, ?
                    WHERE NOT EXISTS (
                        SELECT 1 FROM listening_events WHERE track_id = ? AND ABS(started_at - ?) < 0.001
                    );
                    """
                    var evStmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, evSQL, -1, &evStmt, nil) == SQLITE_OK {
                        for ev in events {
                            guard let tid = pairToID[ev.trackSourcePair] else { continue }
                            sqlite3_reset(evStmt)
                            bindText(evStmt, 1, tid)
                            sqlite3_bind_double(evStmt, 2, ev.startedAt)
                            sqlite3_bind_double(evStmt, 3, ev.listenedDuration)
                            sqlite3_bind_double(evStmt, 4, ev.completionRatio)
                            sqlite3_bind_int(evStmt, 5, ev.wasSkipped ? 1 : 0)
                            bindText(evStmt, 6, tid)
                            sqlite3_bind_double(evStmt, 7, ev.startedAt)
                            stepWriteUnsafe(evStmt, context: "importBackupJSON.listeningEvent")
                        }
                    }
                    sqlite3_finalize(evStmt)
                }

                if let followed = payload.followedArtists, !followed.isEmpty {
                    let faSQL = """
                    INSERT INTO followed_artists (artist_key, display_name, followed_at)
                    VALUES (?, ?, ?)
                    ON CONFLICT(artist_key) DO UPDATE SET
                        display_name = CASE WHEN excluded.display_name != '' THEN excluded.display_name ELSE followed_artists.display_name END,
                        followed_at = MAX(followed_artists.followed_at, excluded.followed_at);
                    """
                    var faStmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, faSQL, -1, &faStmt, nil) == SQLITE_OK {
                        for fa in followed where !fa.artistKey.isEmpty {
                            sqlite3_reset(faStmt)
                            bindText(faStmt, 1, fa.artistKey)
                            bindText(faStmt, 2, fa.displayName)
                            sqlite3_bind_double(faStmt, 3, fa.followedAt)
                            stepWriteUnsafe(faStmt, context: "importBackupJSON.followedArtist")
                        }
                    }
                    sqlite3_finalize(faStmt)
                }

                if let profiles = payload.artistProfiles, !profiles.isEmpty {
                    for ap in profiles where !ap.artistKey.isEmpty {
                        upsertArtistProfileUnsafe(ArtistProfile(
                            artistKey: ap.artistKey,
                            displayName: ap.displayName,
                            avatarURL: ap.avatarURL,
                            scUserID: ap.scUserID,
                            isVerified: ap.isVerified,
                            updatedAt: ap.updatedAt
                        ))
                    }
                }

                if let missing = payload.missingTracks, !missing.isEmpty {
                    var grouped: [String: [PlaylistMissingTrack]] = [:]
                    for m in missing {
                        let pid: String?
                        if let src = m.playlistSourceURL, !src.isEmpty {
                            pid = playlistIDBySourceURL[src] ?? fetchPlaylistUnsafe(bySourceURL: src)?.id
                        } else {
                            pid = playlistIDByLocalTitle[m.playlistTitle] ?? fetchLocalPlaylistUnsafe(byTitle: m.playlistTitle)?.id
                        }
                        guard let playlistID = pid else { continue }
                        grouped[playlistID, default: []].append(PlaylistMissingTrack(
                            id: UUID().uuidString,
                            playlistID: playlistID,
                            originalTitle: m.originalTitle,
                            originalArtist: m.originalArtist,
                            durationMs: m.durationMs,
                            sourcePlatform: m.sourcePlatform,
                            reason: m.reason,
                            position: m.position,
                            createdAt: m.createdAt
                        ))
                    }
                    for (playlistID, items) in grouped {
                        if !setPlaylistMissingTracksUnsafe(playlistID: playlistID, items: items) {
                            return false
                        }
                    }
                }

                return true
            }
        }

        guard committed else {
            throw NSError(
                domain: "DatabaseManager",
                code: 1,
                userInfo: [NSLocalizedDescriptionKey: "Failed to commit backup restore transaction"]
            )
        }
        return (importedTracksCount, importedPlaylistsCount)
    }

    func batchUpdateDownloadState(trackIDs: [String], state: DownloadState, clearError: Bool = true) {
        guard !trackIDs.isEmpty else { return }
        queue.sync {
            guard let db = db else { return }
            withTransactionUnsafe {
                let clearsDiscovery = (state == .queued || state == .downloading || state == .downloaded)
                let discoveryClause = clearsDiscovery ? ", is_discovery = 0" : ""
                let sql = clearError
                    ? "UPDATE tracks SET download_state = ?, download_error = NULL\(discoveryClause) WHERE id = ?;"
                    : "UPDATE tracks SET download_state = ?\(discoveryClause) WHERE id = ?;"
                var stmt: OpaquePointer?
                var ok = true
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    for tid in trackIDs {
                        sqlite3_reset(stmt)
                        bindText(stmt, 1, state.rawValue)
                        bindText(stmt, 2, tid)
                        ok = stepWriteUnsafe(stmt, context: "batchUpdateDownloadState") && ok
                    }
                } else {
                    ok = false
                }
                sqlite3_finalize(stmt)
                return ok
            }
        }
    }

    func bulkTransitionDownloadState(from states: [DownloadState], to newState: DownloadState, clearError: Bool = true) {
        guard !states.isEmpty else { return }
        queue.sync {
            guard let db = db else { return }
            let placeholders = states.map { _ in "?" }.joined(separator: ",")
            let errClause = clearError ? ", download_error = NULL" : ""
            let sql = "UPDATE tracks SET download_state = ?\(errClause) WHERE download_state IN (\(placeholders));"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, newState.rawValue)
                for (idx, st) in states.enumerated() {
                    bindText(stmt, Int32(idx + 2), st.rawValue)
                }
                stepWriteUnsafe(stmt, context: "bulkTransitionDownloadState")
            }
            sqlite3_finalize(stmt)
        }
    }

    /// Resets download metadata for all streaming tracks (`source_id != 'local'`) while preserving playlists, feedback, and history.
    func resetAllStreamingDownloads() {
        queue.sync {
            executeUnsafe("""
            UPDATE tracks
            SET download_state = 'notDownloaded',
                relative_audio_path = NULL,
                hls_bookmark_data = NULL,
                hls_relative_path = NULL,
                file_size = 0,
                download_error = NULL
            WHERE source_id != 'local';
            """)
        }
    }

    private func fetchPlaylistUnsafe(bySourceURL sourceURL: String) -> Playlist? {
        guard let db = db else { return nil }
        let sql = "SELECT id, title, source_url, artwork_path, created_at FROM playlists WHERE source_url = ? LIMIT 1;"
        var stmt: OpaquePointer?
        var found: Playlist?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, sourceURL)
            if sqlite3_step(stmt) == SQLITE_ROW {
                found = Playlist(
                    id: colText(stmt, 0) ?? "",
                    title: colText(stmt, 1) ?? "",
                    sourceURL: colText(stmt, 2),
                    artworkPath: colText(stmt, 3),
                    createdAt: sqlite3_column_double(stmt, 4)
                )
            }
        }
        sqlite3_finalize(stmt)
        return found
    }

    func fetchPlaylist(bySourceURL sourceURL: String) -> Playlist? {
        queue.sync { fetchPlaylistUnsafe(bySourceURL: sourceURL) }
    }

    private func fetchLocalPlaylistUnsafe(byTitle title: String) -> Playlist? {
        guard let db = db else { return nil }
        let sql = "SELECT id, title, source_url, artwork_path, created_at FROM playlists WHERE source_url IS NULL AND title = ? LIMIT 1;"
        var stmt: OpaquePointer?
        var found: Playlist?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, title)
            if sqlite3_step(stmt) == SQLITE_ROW {
                found = Playlist(
                    id: colText(stmt, 0) ?? "",
                    title: colText(stmt, 1) ?? "",
                    sourceURL: colText(stmt, 2),
                    artworkPath: colText(stmt, 3),
                    createdAt: sqlite3_column_double(stmt, 4)
                )
            }
        }
        sqlite3_finalize(stmt)
        return found
    }

    func fetchLocalPlaylist(byTitle title: String) -> Playlist? {
        queue.sync { fetchLocalPlaylistUnsafe(byTitle: title) }
    }

    private func updatePlaylistTitleUnsafe(id: String, title: String) {
        guard let db = db else { return }
        let sql = "UPDATE playlists SET title = ? WHERE id = ?;"
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, title)
            bindText(stmt, 2, id)
            stepWriteUnsafe(stmt, context: "updatePlaylistTitle")
        }
        sqlite3_finalize(stmt)
    }

    func updatePlaylistTitle(id: String, title: String) {
        queue.sync { updatePlaylistTitleUnsafe(id: id, title: title) }
    }

    // MARK: - Cached Track Lyrics

    func fetchLyrics(trackID: String) -> (source: String, plainText: String, lrcText: String?)? {
        queue.sync {
            guard let db = db else { return nil }
            let sql = "SELECT source, plain_text, lrc_text FROM track_lyrics WHERE track_id = ? LIMIT 1;"
            var stmt: OpaquePointer?
            var found: (String, String, String?)?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, trackID)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    let src = colText(stmt, 0) ?? LyricsSource.lrclib.rawValue
                    let plain = colText(stmt, 1) ?? ""
                    let lrc = colText(stmt, 2)
                    found = (src, plain, lrc)
                }
            }
            sqlite3_finalize(stmt)
            return found
        }
    }

    func saveLyrics(trackID: String, source: String, plainText: String, lrcText: String?) {
        queue.sync {
            guard let db = db else { return }
            let sql = """
            INSERT INTO track_lyrics (track_id, source, plain_text, lrc_text, updated_at)
            VALUES (?, ?, ?, ?, ?)
            ON CONFLICT(track_id) DO UPDATE SET
                source = excluded.source,
                plain_text = excluded.plain_text,
                lrc_text = excluded.lrc_text,
                updated_at = excluded.updated_at;
            """
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, trackID)
                bindText(stmt, 2, source)
                bindText(stmt, 3, plainText)
                bindText(stmt, 4, lrcText)
                sqlite3_bind_double(stmt, 5, Date().timeIntervalSince1970)
                stepWriteUnsafe(stmt, context: "saveLyrics")
            }
            sqlite3_finalize(stmt)
        }
    }

    // MARK: - Followed Artists & Discovery Flag

    private func clearDiscoveryFlagUnsafe(trackID: String) {
        guard let db = db else { return }
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "UPDATE tracks SET is_discovery = 0 WHERE id = ?;", -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, trackID)
            stepWriteUnsafe(stmt, context: "clearDiscoveryFlag")
        }
        sqlite3_finalize(stmt)
    }

    static func normalizedArtistKey(_ raw: String) -> String {
        ArtistResolver.artistKey(for: raw)
    }

    func isArtistFollowed(_ artist: String) -> Bool {
        let key = Self.normalizedArtistKey(artist)
        guard !key.isEmpty else { return false }
        return queue.sync {
            guard let db = db else { return false }
            let sql = "SELECT 1 FROM followed_artists WHERE artist_key = ? LIMIT 1;"
            var stmt: OpaquePointer?
            var found = false
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, key)
                found = (sqlite3_step(stmt) == SQLITE_ROW)
            }
            sqlite3_finalize(stmt)
            return found
        }
    }

    func setArtistFollowed(_ artist: String, followed: Bool) {
        let trimmed = artist.trimmingCharacters(in: .whitespacesAndNewlines)
        let key = Self.normalizedArtistKey(trimmed)
        guard !key.isEmpty else { return }
        queue.sync {
            guard let db = db else { return }
            if followed {
                let sql = """
                INSERT INTO followed_artists (artist_key, display_name, followed_at)
                VALUES (?, ?, ?)
                ON CONFLICT(artist_key) DO UPDATE SET display_name = excluded.display_name, followed_at = excluded.followed_at;
                """
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                    bindText(stmt, 1, key)
                    bindText(stmt, 2, trimmed)
                    sqlite3_bind_double(stmt, 3, Date().timeIntervalSince1970)
                    stepWriteUnsafe(stmt, context: "setArtistFollowed.insert")
                }
                sqlite3_finalize(stmt)
            } else {
                var stmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "DELETE FROM followed_artists WHERE artist_key = ?;", -1, &stmt, nil) == SQLITE_OK {
                    bindText(stmt, 1, key)
                    stepWriteUnsafe(stmt, context: "setArtistFollowed.delete")
                }
                sqlite3_finalize(stmt)
            }
        }
    }

    func fetchFollowedArtists() -> Set<String> {
        queue.sync {
            guard let db = db else { return [] }
            let sql = "SELECT artist_key FROM followed_artists;"
            var stmt: OpaquePointer?
            var set = Set<String>()
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let key = colText(stmt, 0) {
                        set.insert(key)
                    }
                }
            }
            sqlite3_finalize(stmt)
            return set
        }
    }

    func fetchFollowedArtistDisplayNames() -> [String: String] {
        queue.sync {
            guard let db = db else { return [:] }
            let sql = "SELECT artist_key, display_name FROM followed_artists ORDER BY followed_at DESC;"
            var stmt: OpaquePointer?
            var map: [String: String] = [:]
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let key = colText(stmt, 0), let name = colText(stmt, 1) {
                        map[key] = name
                    }
                }
            }
            sqlite3_finalize(stmt)
            return map
        }
    }

    // MARK: - Artist Resolution Backfill, Reuploader Heuristic & Profiles

    @discardableResult
    func backfillArtistResolutionIfNeeded() -> Int {
        queue.sync {
            guard let db = db else { return 0 }
            let selectSQL = "SELECT id, title, artist FROM tracks WHERE artist_key IS NULL OR artist_key = '';"
            var selectStmt: OpaquePointer?
            var pending: [(id: String, title: String, artist: String)] = []
            if sqlite3_prepare_v2(db, selectSQL, -1, &selectStmt, nil) == SQLITE_OK {
                while sqlite3_step(selectStmt) == SQLITE_ROW {
                    if let tid = colText(selectStmt, 0) {
                        let t = colText(selectStmt, 1) ?? ""
                        let a = colText(selectStmt, 2) ?? ""
                        pending.append((tid, t, a))
                    }
                }
            }
            sqlite3_finalize(selectStmt)
            guard !pending.isEmpty else { return 0 }

            let committed = withTransactionUnsafe {
                let updateSQL = """
                UPDATE tracks
                SET canonical_artist = ?, clean_title = ?, artist_key = ?, featured_artist_keys = ?, version_tag = ?
                WHERE id = ?;
                """
                var updateStmt: OpaquePointer?
                var seedPairs: [(String, String)] = []
                seedPairs.reserveCapacity(pending.count)
                var ok = true

                if sqlite3_prepare_v2(db, updateSQL, -1, &updateStmt, nil) == SQLITE_OK {
                    for row in pending {
                        let resolved = ArtistResolver.resolve(title: row.title, uploader: row.artist)
                        let featuredJSON = encodeFeaturedKeys(resolved.featuredArtistKeys)

                        sqlite3_reset(updateStmt)
                        bindText(updateStmt, 1, resolved.canonicalArtist)
                        bindText(updateStmt, 2, resolved.cleanTitle)
                        bindText(updateStmt, 3, resolved.artistKey)
                        bindText(updateStmt, 4, featuredJSON)
                        bindText(updateStmt, 5, resolved.versionTag)
                        bindText(updateStmt, 6, row.id)
                        ok = stepWriteUnsafe(updateStmt, context: "backfillArtistResolution") && ok

                        seedPairs.append((resolved.artistKey, resolved.canonicalArtist))
                        for (idx, fKey) in resolved.featuredArtistKeys.enumerated() where idx < resolved.featuredArtists.count {
                            seedPairs.append((fKey, resolved.featuredArtists[idx]))
                        }
                    }
                } else {
                    ok = false
                }
                sqlite3_finalize(updateStmt)
                if ok {
                    seedArtistDisplayNamesUnsafe(seedPairs)
                }
                return ok
            }
            return committed ? pending.count : 0
        }
    }

    func fetchReuploaderUploaderKeys() -> Set<String> {
        queue.sync {
            guard let db = db else { return [] }
            let sql = "SELECT artist, artist_key FROM tracks WHERE artist IS NOT NULL AND artist != '';"
            var stmt: OpaquePointer?
            var uploaderToArtistKeys: [String: Set<String>] = [:]
            var reuploaders = Set<String>()

            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    let rawUploader = colText(stmt, 0) ?? ""
                    let aKey = colText(stmt, 1) ?? ""
                    let uKey = ArtistResolver.artistKey(for: rawUploader)
                    guard !uKey.isEmpty else { continue }
                    if ArtistResolver.isReuploaderName(rawUploader) {
                        reuploaders.insert(uKey)
                    }
                    if !aKey.isEmpty {
                        uploaderToArtistKeys[uKey, default: []].insert(aKey)
                    }
                }
            }
            sqlite3_finalize(stmt)

            for (uKey, parsedArtists) in uploaderToArtistKeys where parsedArtists.count >= 2 {
                reuploaders.insert(uKey)
            }
            return reuploaders
        }
    }

    func fetchArtistProfiles() -> [String: ArtistProfile] {
        queue.sync {
            guard let db = db else { return [:] }
            let sql = "SELECT artist_key, display_name, avatar_url, sc_user_id, is_verified, updated_at FROM artist_profiles;"
            var stmt: OpaquePointer?
            var map: [String: ArtistProfile] = [:]
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                while sqlite3_step(stmt) == SQLITE_ROW {
                    guard let key = colText(stmt, 0),
                          let name = colText(stmt, 1) else { continue }
                    map[key] = ArtistProfile(
                        artistKey: key,
                        displayName: name,
                        avatarURL: colText(stmt, 2),
                        scUserID: colText(stmt, 3),
                        isVerified: sqlite3_column_int(stmt, 4) == 1,
                        updatedAt: sqlite3_column_double(stmt, 5)
                    )
                }
            }
            sqlite3_finalize(stmt)
            return map
        }
    }

    func fetchArtistProfile(artistKey: String) -> ArtistProfile? {
        guard !artistKey.isEmpty else { return nil }
        return queue.sync {
            guard let db = db else { return nil }
            let sql = "SELECT artist_key, display_name, avatar_url, sc_user_id, is_verified, updated_at FROM artist_profiles WHERE artist_key = ? LIMIT 1;"
            var stmt: OpaquePointer?
            var profile: ArtistProfile?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, artistKey)
                if sqlite3_step(stmt) == SQLITE_ROW {
                    profile = ArtistProfile(
                        artistKey: colText(stmt, 0) ?? artistKey,
                        displayName: colText(stmt, 1) ?? artistKey,
                        avatarURL: colText(stmt, 2),
                        scUserID: colText(stmt, 3),
                        isVerified: sqlite3_column_int(stmt, 4) == 1,
                        updatedAt: sqlite3_column_double(stmt, 5)
                    )
                }
            }
            sqlite3_finalize(stmt)
            return profile
        }
    }

    private func upsertArtistProfileUnsafe(_ profile: ArtistProfile) {
        guard let db = db else { return }
        let sql = """
        INSERT INTO artist_profiles (artist_key, display_name, avatar_url, sc_user_id, is_verified, updated_at)
        VALUES (?, ?, ?, ?, ?, ?)
        ON CONFLICT(artist_key) DO UPDATE SET
            display_name = CASE WHEN excluded.display_name != '' THEN excluded.display_name ELSE artist_profiles.display_name END,
            avatar_url = COALESCE(excluded.avatar_url, artist_profiles.avatar_url),
            sc_user_id = COALESCE(excluded.sc_user_id, artist_profiles.sc_user_id),
            is_verified = MAX(artist_profiles.is_verified, excluded.is_verified),
            updated_at = excluded.updated_at;
        """
        var stmt: OpaquePointer?
        if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
            bindText(stmt, 1, profile.artistKey)
            bindText(stmt, 2, profile.displayName)
            bindText(stmt, 3, profile.avatarURL)
            bindText(stmt, 4, profile.scUserID)
            sqlite3_bind_int(stmt, 5, profile.isVerified ? 1 : 0)
            sqlite3_bind_double(stmt, 6, profile.updatedAt)
            stepWriteUnsafe(stmt, context: "upsertArtistProfile")
        }
        sqlite3_finalize(stmt)
    }

    func upsertArtistProfile(_ profile: ArtistProfile) {
        guard !profile.artistKey.isEmpty else { return }
        queue.sync { upsertArtistProfileUnsafe(profile) }
    }

    func fetchTrackPlayStatsMap() -> [String: (plays: Int, completions: Int)] {
        queue.sync {
            guard let db = db else { return [:] }
            let sql = "SELECT track_id, COUNT(*), SUM(CASE WHEN completion_ratio >= ? THEN 1 ELSE 0 END) FROM listening_events GROUP BY track_id;"
            var stmt: OpaquePointer?
            var result: [String: (plays: Int, completions: Int)] = [:]
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                sqlite3_bind_double(stmt, 1, Self.completionThreshold)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    if let tid = colText(stmt, 0) {
                        result[tid] = (Int(sqlite3_column_int(stmt, 1)), Int(sqlite3_column_int(stmt, 2)))
                    }
                }
            }
            sqlite3_finalize(stmt)
            return result
        }
    }

    // MARK: - Missing Playlist Tracks & Track Replacement

    @discardableResult
    private func setPlaylistMissingTracksUnsafe(playlistID: String, items: [PlaylistMissingTrack]) -> Bool {
        guard let db = db else { return false }
        var ok = true
        var delStmt: OpaquePointer?
        if sqlite3_prepare_v2(db, "DELETE FROM playlist_missing_tracks WHERE playlist_id = ?;", -1, &delStmt, nil) == SQLITE_OK {
            bindText(delStmt, 1, playlistID)
            ok = stepWriteUnsafe(delStmt, context: "setPlaylistMissingTracks.delete") && ok
        } else {
            ok = false
        }
        sqlite3_finalize(delStmt)
        guard ok else { return false }

        var insStmt: OpaquePointer?
        let sql = """
        INSERT OR REPLACE INTO playlist_missing_tracks
        (id, playlist_id, original_title, original_artist, duration_ms, source_platform, reason, position, created_at)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?);
        """
        if sqlite3_prepare_v2(db, sql, -1, &insStmt, nil) == SQLITE_OK {
            for item in items {
                sqlite3_reset(insStmt)
                bindText(insStmt, 1, item.id)
                bindText(insStmt, 2, playlistID)
                bindText(insStmt, 3, item.originalTitle)
                bindText(insStmt, 4, item.originalArtist)
                sqlite3_bind_int(insStmt, 5, Int32(clamping: item.durationMs))
                bindText(insStmt, 6, item.sourcePlatform)
                bindText(insStmt, 7, item.reason)
                sqlite3_bind_int(insStmt, 8, Int32(clamping: item.position))
                sqlite3_bind_double(insStmt, 9, item.createdAt)
                ok = stepWriteUnsafe(insStmt, context: "setPlaylistMissingTracks.insert") && ok
            }
        } else {
            ok = false
        }
        sqlite3_finalize(insStmt)
        return ok
    }

    func setPlaylistMissingTracks(playlistID: String, items: [PlaylistMissingTrack]) {
        queue.sync {
            withTransactionUnsafe {
                setPlaylistMissingTracksUnsafe(playlistID: playlistID, items: items)
            }
        }
    }

    func fetchMissingTracks(inPlaylist playlistID: String) -> [PlaylistMissingTrack] {
        queue.sync {
            guard let db = db else { return [] }
            let sql = """
            SELECT id, playlist_id, original_title, original_artist, duration_ms, source_platform, reason, position, created_at
            FROM playlist_missing_tracks
            WHERE playlist_id = ?
            ORDER BY position ASC, created_at ASC;
            """
            var stmt: OpaquePointer?
            var list: [PlaylistMissingTrack] = []
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, playlistID)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    list.append(PlaylistMissingTrack(
                        id: colText(stmt, 0) ?? "",
                        playlistID: colText(stmt, 1) ?? playlistID,
                        originalTitle: colText(stmt, 2) ?? "",
                        originalArtist: colText(stmt, 3) ?? "",
                        durationMs: Int(sqlite3_column_int(stmt, 4)),
                        sourcePlatform: colText(stmt, 5) ?? "",
                        reason: colText(stmt, 6) ?? "",
                        position: Int(sqlite3_column_int(stmt, 7)),
                        createdAt: sqlite3_column_double(stmt, 8)
                    ))
                }
            }
            sqlite3_finalize(stmt)
            return list
        }
    }

    func deleteMissingTrack(id: String) {
        queue.sync {
            guard let db = db else { return }
            let sql = "DELETE FROM playlist_missing_tracks WHERE id = ?;"
            var stmt: OpaquePointer?
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, id)
                stepWriteUnsafe(stmt, context: "deleteMissingTrack")
            }
            sqlite3_finalize(stmt)
        }
    }

    func insertTrackIntoPlaylist(playlistID: String, trackID: String, atPosition position: Int?) {
        queue.sync {
            guard let db = db else { return }
            withTransactionUnsafe {
                var ok = true
                var exists = false
                var checkStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "SELECT 1 FROM playlist_tracks WHERE playlist_id = ? AND track_id = ? LIMIT 1;", -1, &checkStmt, nil) == SQLITE_OK {
                    bindText(checkStmt, 1, playlistID)
                    bindText(checkStmt, 2, trackID)
                    exists = (sqlite3_step(checkStmt) == SQLITE_ROW)
                } else {
                    ok = false
                }
                sqlite3_finalize(checkStmt)
                guard ok else { return false }

                if !exists {
                    let targetPos: Int32
                    if let pos = position, pos >= 0 {
                        let clampedPos = Int32(clamping: pos)
                        var shiftStmt: OpaquePointer?
                        if sqlite3_prepare_v2(db, "UPDATE playlist_tracks SET position = position + 1 WHERE playlist_id = ? AND position >= ?;", -1, &shiftStmt, nil) == SQLITE_OK {
                            bindText(shiftStmt, 1, playlistID)
                            sqlite3_bind_int(shiftStmt, 2, clampedPos)
                            ok = stepWriteUnsafe(shiftStmt, context: "insertTrackIntoPlaylist.shift") && ok
                        } else {
                            ok = false
                        }
                        sqlite3_finalize(shiftStmt)
                        guard ok else { return false }
                        targetPos = clampedPos
                    } else {
                        var maxPos: Int32 = 0
                        var maxStmt: OpaquePointer?
                        if sqlite3_prepare_v2(db, "SELECT COALESCE(MAX(position) + 1, 0) FROM playlist_tracks WHERE playlist_id = ?;", -1, &maxStmt, nil) == SQLITE_OK {
                            bindText(maxStmt, 1, playlistID)
                            if sqlite3_step(maxStmt) == SQLITE_ROW {
                                maxPos = sqlite3_column_int(maxStmt, 0)
                            }
                        } else {
                            ok = false
                        }
                        sqlite3_finalize(maxStmt)
                        guard ok else { return false }
                        targetPos = maxPos
                    }

                    var insStmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, "INSERT OR IGNORE INTO playlist_tracks (playlist_id, track_id, position) VALUES (?, ?, ?);", -1, &insStmt, nil) == SQLITE_OK {
                        bindText(insStmt, 1, playlistID)
                        bindText(insStmt, 2, trackID)
                        sqlite3_bind_int(insStmt, 3, targetPos)
                        ok = stepWriteUnsafe(insStmt, context: "insertTrackIntoPlaylist.insert") && ok
                    } else {
                        ok = false
                    }
                    sqlite3_finalize(insStmt)
                    guard ok else { return false }
                }

                clearDiscoveryFlagUnsafe(trackID: trackID)
                return true
            }
        }
    }

    func replaceTrackInPlaylist(playlistID: String, oldTrackID: String, newTrackID: String) {
        guard oldTrackID != newTrackID else { return }
        queue.sync {
            guard let db = db else { return }
            withTransactionUnsafe {
                var ok = true
                var oldPos: Int32 = 0
                var foundOld = false
                var posStmt: OpaquePointer?
                if sqlite3_prepare_v2(db, "SELECT position FROM playlist_tracks WHERE playlist_id = ? AND track_id = ? LIMIT 1;", -1, &posStmt, nil) == SQLITE_OK {
                    bindText(posStmt, 1, playlistID)
                    bindText(posStmt, 2, oldTrackID)
                    if sqlite3_step(posStmt) == SQLITE_ROW {
                        oldPos = sqlite3_column_int(posStmt, 0)
                        foundOld = true
                    }
                } else {
                    ok = false
                }
                sqlite3_finalize(posStmt)
                guard ok else { return false }

                if foundOld {
                    var delStmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, "DELETE FROM playlist_tracks WHERE playlist_id = ? AND track_id = ?;", -1, &delStmt, nil) == SQLITE_OK {
                        bindText(delStmt, 1, playlistID)
                        bindText(delStmt, 2, oldTrackID)
                        ok = stepWriteUnsafe(delStmt, context: "replaceTrackInPlaylist.deleteOld") && ok
                    } else {
                        ok = false
                    }
                    sqlite3_finalize(delStmt)
                    guard ok else { return false }

                    var newExists = false
                    var chkStmt: OpaquePointer?
                    if sqlite3_prepare_v2(db, "SELECT 1 FROM playlist_tracks WHERE playlist_id = ? AND track_id = ? LIMIT 1;", -1, &chkStmt, nil) == SQLITE_OK {
                        bindText(chkStmt, 1, playlistID)
                        bindText(chkStmt, 2, newTrackID)
                        newExists = (sqlite3_step(chkStmt) == SQLITE_ROW)
                    } else {
                        ok = false
                    }
                    sqlite3_finalize(chkStmt)
                    guard ok else { return false }

                    if newExists {
                        var updStmt: OpaquePointer?
                        if sqlite3_prepare_v2(db, "UPDATE playlist_tracks SET position = ? WHERE playlist_id = ? AND track_id = ?;", -1, &updStmt, nil) == SQLITE_OK {
                            sqlite3_bind_int(updStmt, 1, oldPos)
                            bindText(updStmt, 2, playlistID)
                            bindText(updStmt, 3, newTrackID)
                            ok = stepWriteUnsafe(updStmt, context: "replaceTrackInPlaylist.updatePos") && ok
                        } else {
                            ok = false
                        }
                        sqlite3_finalize(updStmt)
                    } else {
                        var insStmt: OpaquePointer?
                        if sqlite3_prepare_v2(db, "INSERT INTO playlist_tracks (playlist_id, track_id, position) VALUES (?, ?, ?);", -1, &insStmt, nil) == SQLITE_OK {
                            bindText(insStmt, 1, playlistID)
                            bindText(insStmt, 2, newTrackID)
                            sqlite3_bind_int(insStmt, 3, oldPos)
                            ok = stepWriteUnsafe(insStmt, context: "replaceTrackInPlaylist.insertNew") && ok
                        } else {
                            ok = false
                        }
                        sqlite3_finalize(insStmt)
                    }
                    guard ok else { return false }
                    clearDiscoveryFlagUnsafe(trackID: newTrackID)
                }

                return true
            }
        }
    }

    func fetchPlaylistsContaining(trackID: String) -> [Playlist] {
        queue.sync {
            guard let db = db else { return [] }
            let sql = """
            SELECT p.id, p.title, p.source_url, p.artwork_path, p.created_at,
                   (SELECT COUNT(*) FROM playlist_tracks pt2 WHERE pt2.playlist_id = p.id) AS total_count,
                   (SELECT COUNT(*) FROM playlist_tracks pt3 JOIN tracks t3 ON pt3.track_id = t3.id WHERE pt3.playlist_id = p.id AND t3.download_state = 'downloaded') AS offline_count,
                   (SELECT COUNT(*) FROM playlist_missing_tracks pmt WHERE pmt.playlist_id = p.id) AS missing_count
            FROM playlists p
            JOIN playlist_tracks pt ON p.id = pt.playlist_id
            WHERE pt.track_id = ?
            ORDER BY p.created_at DESC;
            """
            var stmt: OpaquePointer?
            var list: [Playlist] = []
            if sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK {
                bindText(stmt, 1, trackID)
                while sqlite3_step(stmt) == SQLITE_ROW {
                    list.append(Playlist(
                        id: colText(stmt, 0) ?? "",
                        title: colText(stmt, 1) ?? "",
                        sourceURL: colText(stmt, 2),
                        artworkPath: colText(stmt, 3),
                        createdAt: sqlite3_column_double(stmt, 4),
                        trackCount: Int(sqlite3_column_int(stmt, 5)),
                        offlineCount: Int(sqlite3_column_int(stmt, 6)),
                        missingCount: Int(sqlite3_column_int(stmt, 7))
                    ))
                }
            }
            sqlite3_finalize(stmt)
            return list
        }
    }
}
