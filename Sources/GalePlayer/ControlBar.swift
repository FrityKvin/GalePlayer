import SwiftUI
import GaleCore

/// 播放控制条。
///
/// 三区均衡重组：
/// - 左：当前影片星标 + 截图 + 静音 + 宽音量滑条（+ 百分比）
/// - 中：5 键对称主播放控制（上一集 · 快退 · 播放/暂停 · 快进 · 下一集）
/// - 右：关键帧胶囊组 + 全屏 + 侧栏开关
struct ControlBar: View {
    @EnvironmentObject private var core: PlayerCore
    @Binding var sidebarVisible: Bool
    @Binding var sidebarTab: SidebarTab

    /// 全屏浮层里不显示「面板」按钮（全屏没有侧栏）。
    var showsSidebarToggle: Bool = true

    /// 布局密度
    private enum Density {
        case full      // ≥ 880
        case medium    // 640 – 879
        case compact   // < 640

        init(width: CGFloat) {
            if width >= 880 {
                self = .full
            } else if width >= 640 {
                self = .medium
            } else {
                self = .compact
            }
        }

        var spacing: CGFloat {
            switch self {
            case .full: 12
            case .medium: 8
            case .compact: 5
            }
        }

        var volumeWidth: CGFloat {
            switch self {
            case .full: ControlBarLayout.volumeWidthFull
            case .medium: ControlBarLayout.volumeWidthMedium
            case .compact: ControlBarLayout.volumeWidthCompact
            }
        }

        var showsVolumePercent: Bool { self == .full }
        var showsTime: Bool { self != .compact }
        var showsChapterCount: Bool { self == .full }
    }

    var body: some View {
        RenderCounters.controlBar += 1    // 资源自检用
        return GeometryReader { geometry in
            let width = geometry.size.width
            let density = Density(width: width)
            VStack(spacing: 0) {
                seekBar(showsTime: density.showsTime)
                    .padding(.top, ControlBarLayout.topPadding)
                    .frame(height: ControlBarLayout.seekBarBottom, alignment: .top)

                Spacer(minLength: 0)
                HStack(spacing: density.spacing) {
                    leading(density: density)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    transport(density: density)
                    trailing(density: density, compactMenu: width < 540)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                }
                .frame(height: ControlBarLayout.buttonRowHeight)
                .padding(.horizontal, ControlBarLayout.horizontalPadding)
                Spacer(minLength: 0)
            }
            .frame(width: width, height: ControlBarLayout.totalHeight, alignment: .top)
        }
        .frame(height: ControlBarLayout.totalHeight)
        .background(.bar)
    }

    // MARK: - 进度条（含关键帧标记）

    private func seekBar(showsTime: Bool) -> some View {
        SeekBarView(showsTime: showsTime)
            .padding(.horizontal, 12)
    }

    // MARK: - 中央主控（5 键严格对称）

    private func transport(density: Density) -> some View {
        HStack(spacing: density.spacing * 0.8) {
            button("backward.end.fill", help: "上一个视频") { core.playPrevious() }
            button("gobackward.10", help: "快退 \(core.seekStepSeconds) 秒") { core.perform(.seekBackward) }
            Button {
                core.togglePlay()
            } label: {
                Image(systemName: core.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 28, height: 26)
                    .background(Circle().fill(Color.primary.opacity(0.09)))
            }
            .buttonStyle(.borderless)
            .help("播放/暂停")
            button("goforward.10", help: "快进 \(core.seekStepSeconds) 秒") { core.perform(.seekForward) }
            button("forward.end.fill", help: "下一个视频") { core.playNext() }
        }
        .fixedSize()
    }

    // MARK: - 左侧组（星标 + 截图 + 静音 + 宽音量条）

    private func leading(density: Density) -> some View {
        HStack(spacing: density == .compact ? 4 : 8) {
            CurrentFavoriteButton(core: core)
            button("camera", help: "截图") { core.screenshot() }
            VolumeControlView(
                core: core,
                sliderWidth: density.volumeWidth,
                showsPercent: density.showsVolumePercent
            )
        }
        .fixedSize()
    }

    // MARK: - 右侧组（关键帧胶囊组 + 全屏 + 侧栏）

    private func trailing(density: Density, compactMenu: Bool) -> some View {
        HStack(spacing: density.spacing) {
            if compactMenu {
                Menu {
                    Button("添加关键帧") { core.addChapter() }
                    Button("删除关键帧") { core.deleteChapter() }
                    Divider()
                    Button("上一个关键帧") { core.goToPreviousChapter() }
                    Button("下一个关键帧") { core.goToNextChapter() }
                    Divider()
                    Toggle("关键帧之间循环", isOn: $core.loopChapters)
                } label: {
                    Image(systemName: "bookmark")
                        .font(.system(size: 12))
                        .frame(width: 20, height: 20)
                }
                .menuStyle(.borderlessButton)
                .frame(width: 24, height: 20)
                .help("关键帧操作")
            } else {
                chaptersCapsule(density: density)
            }

            Divider()
                .frame(height: 14)

            button("arrow.up.left.and.arrow.down.right", help: "全屏") { core.toggleFullScreen() }
            if showsSidebarToggle {
                button("list.bullet.rectangle", help: "播放列表 / 关键帧面板") {
                    if sidebarVisible && sidebarTab == .playlist {
                        sidebarVisible = false
                    } else {
                        sidebarVisible = true
                        sidebarTab = .playlist
                    }
                }
            }
        }
        .fixedSize()
    }

    private func chaptersCapsule(density: Density) -> some View {
        HStack(spacing: density.spacing * 0.55) {
            button("plus", help: "添加关键帧") { core.addChapter() }
            button("minus", help: "删除当前位置之前的关键帧") { core.deleteChapter() }
            button("backward.frame.fill", help: "上一个关键帧") { core.goToPreviousChapter() }
            button("forward.frame.fill", help: "下一个关键帧") { core.goToNextChapter() }

            Toggle(isOn: $core.loopChapters) {
                Image(systemName: "repeat")
            }
            .toggleStyle(.button)
            .controlSize(.small)
            .help("关键帧之间循环播放")

            if density.showsChapterCount {
                Text("\(core.chapterTimes.count)")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 18, alignment: .leading)
            }
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 2)
        .background(Color.primary.opacity(0.05), in: Capsule())
        .fixedSize()
    }

    private func button(_ symbol: String, help: String, large: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: large ? 16 : 12))
                .frame(width: large ? 26 : 20, height: 20)
        }
        .buttonStyle(.borderless)
        .help(help)
    }
}

// MARK: - 当前影片星标按钮（独立观察，仅在播放路径或列表星标变更时重算）

private struct CurrentFavoriteButton: View {
    let core: PlayerCore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var selectionState: PlaybackSelectionState

    private var currentNode: PlaylistNode? {
        guard let path = selectionState.playingPath else { return nil }
        return settings.node(forPath: path)
    }

    var body: some View {
        let node = currentNode
        let starred = node?.isFavorite ?? false
        Button {
            core.toggleCurrentFavorite()
        } label: {
            Image(systemName: starred ? "star.fill" : "star")
                .font(.system(size: 12))
                .foregroundStyle(starred ? Color.orange : Color.secondary)
                .frame(width: 20, height: 20)
        }
        .buttonStyle(.borderless)
        .disabled(node == nil)
        .help(node == nil ? "当前影片不在播放列表中" : (starred ? "取消当前影片星标" : "为当前影片加星标"))
    }
}

// MARK: - 独立音量控制（仅观察 AudioState，拖动零主线程阻塞）

private struct VolumeControlView: View {
    let core: PlayerCore
    let sliderWidth: CGFloat
    let showsPercent: Bool
    @EnvironmentObject private var audio: AudioState

    private var speakerSymbol: String {
        if audio.isMuted || audio.volume <= 0.5 { return "speaker.slash.fill" }
        if audio.volume < 45 { return "speaker.wave.1.fill" }
        if audio.volume < 110 { return "speaker.wave.2.fill" }
        return "speaker.wave.3.fill"
    }

    var body: some View {
        HStack(spacing: 6) {
            Button {
                core.toggleMute()
            } label: {
                Image(systemName: speakerSymbol)
                    .font(.system(size: 12))
                    .frame(width: 20, height: 20)
            }
            .buttonStyle(.borderless)
            .help("静音")

            VolumeSliderView(
                volume: audio.volume,
                isMuted: audio.isMuted,
                onDragStart: { audio.isEditingVolume = true },
                onChange: { newValue in
                    core.volume = newValue
                    if audio.isMuted && newValue > 0 {
                        core.isMuted = false
                    }
                },
                onDragEnd: {
                    audio.isEditingVolume = false
                    core.flushVolume()
                }
            )
            .frame(width: sliderWidth)
            .help("音量（0–200%）")

            if showsPercent {
                Text("\(audio.isMuted ? 0 : Int(audio.volume.rounded()))%")
                    .font(.system(.caption2, design: .monospaced))
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
                    .frame(width: 34, alignment: .trailing)
            }
        }
    }
}

private struct VolumeSliderView: View {
    let volume: Double
    let isMuted: Bool
    let onDragStart: () -> Void
    let onChange: (Double) -> Void
    let onDragEnd: () -> Void

    var body: some View {
        GeometryReader { geo in
            let width = max(geo.size.width, 1)
            let ratio = isMuted ? 0 : min(max(volume / 200.0, 0), 1)
            let thumbDiameter: CGFloat = 11
            let travel = max(0, width - thumbDiameter)
            let fillWidth = max(thumbDiameter / 2, CGFloat(ratio) * width)

            ZStack(alignment: .leading) {
                Capsule()
                    .fill(.quaternary)
                    .frame(height: 5)

                Capsule()
                    .fill(isMuted ? Color.secondary.opacity(0.4) : Color.accentColor)
                    .frame(width: min(width, fillWidth), height: 5)

                Circle()
                    .fill(.white)
                    .shadow(color: .black.opacity(0.25), radius: 1.5, y: 0.5)
                    .frame(width: thumbDiameter, height: thumbDiameter)
                    .offset(x: CGFloat(ratio) * travel)
            }
            .frame(height: 18)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        onDragStart()
                        let r = min(max(0, value.location.x / width), 1)
                        onChange((Double(r) * 200.0).rounded())
                    }
                    .onEnded { value in
                        let r = min(max(0, value.location.x / width), 1)
                        onChange((Double(r) * 200.0).rounded())
                        onDragEnd()
                    }
            )
        }
        .frame(height: 18)
    }
}

// MARK: - 进度条 + 关键帧标记 + 时间文本

private struct SeekBarView: View {
    @EnvironmentObject private var core: PlayerCore
    @EnvironmentObject private var clock: PlaybackClock
    let showsTime: Bool

    @State private var isScrubbing = false
    @State private var scrubValue: Double = 0

    var body: some View {
        RenderCounters.seekBar += 1      // 资源自检用
        return HStack(spacing: 8) {
            GeometryReader { geo in
                let width = geo.size.width
                ZStack(alignment: .leading) {
                    Capsule()
                        .fill(.quaternary)
                        .frame(height: 5)

                    Capsule()
                        .fill(Color.accentColor)
                        .frame(width: SeekBarGeometry.progressWidth(
                            position: isScrubbing ? scrubValue : clock.position,
                            duration: core.duration,
                            width: width
                        ), height: 5)

                    if core.duration > 0 {
                        ForEach(core.chapterTimes, id: \.self) { time in
                            Rectangle()
                                .fill(Color.orange)
                                .frame(width: 2, height: 14)
                                .offset(x: SeekBarGeometry.markerX(
                                    time: Double(time),
                                    duration: core.duration,
                                    width: width,
                                    markerWidth: 2
                                ))
                        }
                    }
                }
                .frame(height: 14)
                .contentShape(Rectangle())
                .gesture(
                    DragGesture(minimumDistance: 0)
                        .onChanged { value in
                            isScrubbing = true
                            let ratio = min(max(0, value.location.x / max(width, 1)), 1)
                            scrubValue = Double(ratio) * max(core.duration, 0)
                            core.setTimePos(scrubValue)
                        }
                        .onEnded { value in
                            let ratio = min(max(0, value.location.x / max(width, 1)), 1)
                            core.seek(to: Double(ratio) * core.duration)
                            isScrubbing = false
                        }
                )
            }
            .frame(height: 14)

            if showsTime {
                Text("\(PlaybackClock.format(isScrubbing ? scrubValue : clock.position)) / \(PlaybackClock.format(core.duration))")
                    .font(.system(.caption, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .fixedSize()
                    .frame(width: 104, alignment: .trailing)
            }
        }
    }
}
