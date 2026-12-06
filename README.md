# LocalPlayer — автономный iOS-плеер

Полноценный нативный offline-first музыкальный плеер на SwiftUI без централизованных серверов. Всё хранится и обрабатывается на iPhone.

## Что уже внутри

- **Нативный плеер (`AVFoundation` + `AVAudioSession` + `MediaPlayer`):** фоновое воспроизведение, экран блокировки, управление с AirPods/Bluetooth, корректная реакция на звонки и отключение наушников, очередь с перетаскиванием, shuffle и repeat.
- **SQLite + WAL (`DatabaseManager`):** постоянная локальная база (`tracks`, `playlists`, `playlist_tracks`, `listening_events`, `track_feedback`) без дублей при повторном импорте (`UNIQUE(source_id, remote_id)`), относительные пути (библиотека не ломается после обновлений через SideStore).
- **Двойной движок загрузок (`DownloadManager`):**
  - `URLSessionConfiguration.background` для прямых файлов `.m4a` / `.mp3` (YouTube Music).
  - `AVAssetDownloadURLSession` + `URL Bookmark` для офлайн HLS-потоков (SoundCloud AAC HLS).
  - Играет сразу по сети, пока плейлист на 400+ треков докачивается в фоне.
- **Парсеры прямо на устройстве:**
  - `SoundCloudProvider`: автоизвлечение `client_id`, загрузка плейлистов 400+ треков пачками по 50 ID, AAC HLS, похожие треки.
  - `YouTubeMusicProvider`: Innertube API (поиск, плейлисты с пагинацией continuation, прямые M4A/HLS без WebM/Opus).
  - `LocalImportService`: импорт аудиофайлов и целых папок из iOS «Файлы» с дедупликацией по SHA-256 и чтением ID3/MP4 тегов.
- **Локальная «Моя волна» (`RecommendationEngine`):** полностью офлайн-алгоритм подбора по лайкам, дизлайкам, дослушиваниям, ранним пропускам, артистам, жанрам и давности прослушивания с кулдауном на повторы.
- **Защита iCloud и памяти:** тяжёлые аудиофайлы и обложки исключены из iCloud Backup (`isExcludedFromBackup = true`), обложки автоматически сжимаются до миниатюр через `ImageIO`.
- **CI без Mac (`GitHub Actions` + `XcodeGen`):** стабильный раннер `macos-15`, ускоренный `brew install xcodegen`, ad-hoc подпись с `LocalPlayer.entitlements`, готовый `.ipa` под SideStore.

## Как собрать и поставить с Windows

1. Создай **публичный** репозиторий на GitHub (на приватном macOS-раннер расходует бесплатные минуты ×10; никаких секретов и сертификатов в репозитории нет).
2. Распакуй архив и залей **все файлы напрямую в корень репозитория** (`project.yml`, `Sources/`, `Resources/`, `.github/workflows/build.yml` должны лежать в корне).
3. *(Опционально, до первой установки)* Поменяй `PRODUCT_BUNDLE_IDENTIFIER` в `project.yml` на свой уникальный (например `com.myname.localplayer`) и больше не меняй его, чтобы обновления сохраняли медиатеку.
4. Открой вкладку **Actions → Build iOS IPA → Run workflow**.
5. Скачай артефакт `LocalPlayer-IPA` (это `.zip`, внутри которого лежит `LocalPlayer.ipa`).
6. Перекинь `LocalPlayer.ipa` на iPhone и установи через **SideStore**.
7. Чтобы обновлять приложение в будущем без потери 400+ треков — просто ставь новый `.ipa` в SideStore **поверх** старого, не удаляя приложение.

## Обновление парсеров без пересборки `.ipa`

В разделе **Настройки → Обновление парсеров** можно указать ссылку на обычный raw JSON-файл на GitHub:

```json
{
  "soundCloudClientID": "",
  "youtubeIOSClientVersion": "20.10.4",
  "youtubeWebRemixVersion": "1.20260101.01.00"
}
```

Если YouTube или SoundCloud поменяют версию клиента, достаточно поправить одну строчку в этом JSON и нажать «Обновить параметры парсеров» прямо на телефоне.
