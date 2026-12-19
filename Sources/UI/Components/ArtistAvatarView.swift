import SwiftUI
import UIKit

struct ArtistAvatarView: View {
    @EnvironmentObject private var theme: ThemeManager

    let group: ArtistGroup
    var size: CGFloat = 54
    var showVerifiedBadge: Bool = false
    var showBorder: Bool = true

    @State private var loadedAvatar: (artistKey: String, image: UIImage)?

    private var syncCachedImage: UIImage? {
        ArtistAvatarResolver.shared.cachedImage(for: group.artistKey)
    }

    var body: some View {
        let currentKey = group.artistKey
        let matchedLoaded = (loadedAvatar?.artistKey == currentKey) ? loadedAvatar?.image : nil
        let displayImage = matchedLoaded ?? syncCachedImage
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                Circle()
                    .fill(
                        LinearGradient(
                            colors: [
                                theme.accentColor.opacity(0.28),
                                Color(red: 0.11, green: 0.11, blue: 0.14)
                            ],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )

                if let image = displayImage {
                    Image(uiImage: image)
                        .resizable()
                        .scaledToFill()
                } else {
                    Image(systemName: "music.mic")
                        .font(.system(size: max(14, size * 0.36), weight: .semibold))
                        .foregroundStyle(.white.opacity(0.65))
                }
            }
            .frame(width: size, height: size)
            .clipShape(Circle())
            .overlay(
                Circle()
                    .stroke(Color.white.opacity(showBorder ? 0.14 : 0), lineWidth: 0.7)
            )

            if showVerifiedBadge && group.isVerified {
                Image(systemName: "checkmark.seal.fill")
                    .font(.system(size: max(12, size * 0.22), weight: .bold))
                    .foregroundStyle(theme.accentColor)
                    .background(Circle().fill(Color.black).padding(-1.5))
                    .offset(x: 2, y: 2)
            }
        }
        .task(id: group.artistKey) {
            let key = group.artistKey
            if let cached = syncCachedImage {
                if loadedAvatar?.artistKey != key || loadedAvatar?.image !== cached {
                    loadedAvatar = (artistKey: key, image: cached)
                }
                return
            }
            let resolved = await ArtistAvatarResolver.shared.resolveAvatar(for: group)
            guard !Task.isCancelled else { return }
            if let resolved {
                withAnimation(.easeIn(duration: 0.22)) {
                    loadedAvatar = (artistKey: key, image: resolved)
                }
            }
        }
    }
}
