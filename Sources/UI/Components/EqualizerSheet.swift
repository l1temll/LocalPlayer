import SwiftUI

struct EqualizerSheet: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var player: AudioPlayerManager
    @EnvironmentObject private var effects: AudioEffectsEngine
    @EnvironmentObject private var theme: ThemeManager

    private var isStreamingActive: Bool {
        guard let cur = player.currentTrack else { return false }
        return cur.relativeAudioPath == nil
    }

    var body: some View {
        NavigationStack {
            ZStack {
                theme.backgroundColor.ignoresSafeArea()

                ScrollView(showsIndicators: false) {
                    VStack(alignment: .leading, spacing: 18) {
                        if isStreamingActive && effects.config.isEffectActive {
                            HStack(spacing: 10) {
                                Image(systemName: "waveform.badge.exclamationmark")
                                    .font(.system(size: 16, weight: .semibold))
                                    .foregroundStyle(theme.accentColor)
                                Text("Полный EQ и Reverb активны для скачанных треков. Для онлайн-потока скорость меняет темп и тональность вместе (varispeed).")
                                    .font(.caption)
                                    .foregroundStyle(theme.secondaryTextColor)
                            }
                            .padding(12)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .adaptiveCard(radius: 12)
                        }

                        VStack(alignment: .leading, spacing: 10) {
                            Text("Пресеты")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.secondaryTextColor)

                            ScrollView(.horizontal, showsIndicators: false) {
                                HStack(spacing: 8) {
                                    ForEach(EqualizerPreset.allCases) { preset in
                                        let active = effects.config.preset == preset
                                        Button {
                                            theme.triggerHaptic(.light)
                                            withAnimation(theme.springAnimation) {
                                                effects.applyPreset(preset)
                                            }
                                            player.syncEffectsStateIfNeeded()
                                        } label: {
                                            Text(preset.rawValue)
                                                .font(.system(size: 13, weight: .semibold))
                                                .foregroundStyle(active ? theme.onAccentColor : theme.primaryTextColor)
                                                .padding(.horizontal, 14)
                                                .padding(.vertical, 8)
                                                .background(
                                                    active ? theme.accentColor : theme.elevatedColor,
                                                    in: Capsule()
                                                )
                                                .overlay(
                                                    Capsule().stroke(Color.white.opacity(active ? 0 : 0.12), lineWidth: 0.7)
                                                )
                                        }
                                        .buttonStyle(.pressScale)
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }

                        // 8-band graphic EQ
                        VStack(alignment: .leading, spacing: 12) {
                            HStack {
                                Text("8-полосный эквалайзер")
                                    .font(.subheadline.weight(.semibold))
                                    .foregroundStyle(theme.primaryTextColor)
                                Spacer()
                                Text("±12 дБ")
                                    .font(.caption2.monospacedDigit())
                                    .foregroundStyle(theme.secondaryTextColor)
                            }

                            HStack(spacing: 6) {
                                ForEach(0..<8, id: \.self) { idx in
                                    eqBandColumn(index: idx)
                                }
                            }
                            .padding(.vertical, 8)
                        }
                        .padding(14)
                        .adaptiveCard(radius: 16)

                        // Speed, Pitch, Reverb
                        VStack(alignment: .leading, spacing: 14) {
                            Text("Скорость и пространство")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(theme.primaryTextColor)

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Label("Скорость (Rate)", systemImage: "gauge.with.dots.needle.33percent")
                                        .font(.caption.weight(.medium))
                                    Spacer()
                                    Text(String(format: "%.2fx", effects.config.speedRate))
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(theme.accentColor)
                                }
                                Slider(
                                    value: Binding(
                                        get: { Double(effects.config.speedRate) },
                                        set: { val in
                                            let rounded = Float((val * 100).rounded() / 100)
                                            applyConfigUpdate { cfg in
                                                cfg.preset = .custom
                                                cfg.speedRate = rounded
                                            }
                                        }
                                    ),
                                    in: 0.60...1.50,
                                    step: 0.02
                                )
                                .tint(theme.accentColor)
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Label("Тональность (Pitch)", systemImage: "tuningfork")
                                        .font(.caption.weight(.medium))
                                    Spacer()
                                    Text("\(Int(effects.config.pitchCents)) ct")
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(theme.accentColor)
                                }
                                Slider(
                                    value: Binding(
                                        get: { Double(effects.config.pitchCents) },
                                        set: { val in
                                            let rounded = Float(val.rounded())
                                            applyConfigUpdate { cfg in
                                                cfg.preset = .custom
                                                cfg.pitchCents = rounded
                                            }
                                        }
                                    ),
                                    in: -600...600,
                                    step: 25
                                )
                                .tint(theme.accentColor)
                            }

                            VStack(alignment: .leading, spacing: 6) {
                                HStack {
                                    Label("Эхо / Reverb", systemImage: "waveform.path.ecg")
                                        .font(.caption.weight(.medium))
                                    Spacer()
                                    Text("\(Int(effects.config.reverbMix))%")
                                        .font(.caption.monospacedDigit().weight(.semibold))
                                        .foregroundStyle(theme.accentColor)
                                }
                                Slider(
                                    value: Binding(
                                        get: { Double(effects.config.reverbMix) },
                                        set: { val in
                                            let rounded = Float(val.rounded())
                                            applyConfigUpdate { cfg in
                                                cfg.preset = .custom
                                                cfg.reverbMix = rounded
                                            }
                                        }
                                    ),
                                    in: 0...60,
                                    step: 1
                                )
                                .tint(theme.accentColor)
                            }
                        }
                        .padding(14)
                        .adaptiveCard(radius: 16)

                        Button(role: .destructive) {
                            theme.triggerHaptic(.light)
                            withAnimation(theme.springAnimation) {
                                effects.resetToFlat()
                            }
                            player.syncEffectsStateIfNeeded()
                        } label: {
                            Label("Сбросить всё (Flat)", systemImage: "arrow.counterclockwise")
                                .font(.subheadline.weight(.semibold))
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 12)
                                .adaptiveCard(radius: 12)
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle("Эквалайзер и эффекты")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Готово") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
        }
    }

    private func applyConfigUpdate(_ mutate: (inout EqualizerConfig) -> Void) {
        let prev = effects.config
        var next = prev
        mutate(&next)
        guard next != prev else { return }
        effects.config = next
        if prev.isEffectActive != next.isEffectActive || abs(prev.speedRate - next.speedRate) > 0.001 {
            player.syncEffectsStateIfNeeded()
        }
    }

    private func eqBandColumn(index: Int) -> some View {
        let gain = effects.config.bandGains.indices.contains(index) ? effects.config.bandGains[index] : 0
        let label = EqualizerConfig.bandLabels.indices.contains(index) ? EqualizerConfig.bandLabels[index] : ""
        let normalized = CGFloat((gain + 12.0) / 24.0)

        return VStack(spacing: 6) {
            Text(String(format: "%+.0f", gain))
                .font(.system(size: 10, weight: .semibold, design: .monospaced))
                .foregroundStyle(abs(gain) > 0.2 ? theme.accentColor : theme.secondaryTextColor)

            GeometryReader { geo in
                let h = max(geo.size.height, 1)
                ZStack(alignment: .bottom) {
                    Capsule()
                        .fill(Color.white.opacity(0.10))
                        .frame(width: 8, height: h)

                    Capsule()
                        .fill(theme.accentColor)
                        .frame(width: 8, height: max(8, h * normalized))

                    Circle()
                        .fill(Color.white)
                        .frame(width: 16, height: 16)
                        .shadow(color: .black.opacity(0.35), radius: 3)
                        .offset(y: -max(0, min(h - 16, (h - 16) * normalized)))
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            let ratio = 1.0 - min(max(value.location.y / h, 0), 1)
                            let db = min(max(Float((ratio * 24.0 - 12.0).rounded()), -12), 12)
                            applyConfigUpdate { cfg in
                                guard cfg.bandGains.indices.contains(index) else { return }
                                cfg.preset = .custom
                                cfg.bandGains[index] = db
                            }
                        }
                )
            }
            .frame(height: 150)

            Text(label)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(theme.secondaryTextColor)
        }
        .frame(maxWidth: .infinity)
    }
}
