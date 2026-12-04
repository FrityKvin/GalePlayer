import Foundation
import GaleCore

/// 音频状态（独立可观察对象，避免音量拖动/静音切换触发视频区与千行列表重算）。
@MainActor
final class AudioState: ObservableObject {
    @Published var volume: Double = 60
    @Published var isMuted: Bool = false

    /// 用户正在拖动音量滑条时置 true，屏蔽 mpv 滞后回写防止滑条回弹拉扯。
    var isEditingVolume: Bool = false
    /// 松手/滚轮/中键后短时间（180ms）内屏蔽 mpv 旧值回写。
    var volumeEchoSuppressionUntil: TimeInterval = 0
}

/// 提示浮层状态（Toast 与 statusMessage 独立观察，避免弹出「音量 65%」带动主窗口和列表重算）。
@MainActor
final class OverlayState: ObservableObject {
    @Published var toast: String?
    @Published var statusMessage: String?
}

/// 当前播放条目路径状态（已规范化），供播放列表与星标按钮轻量订阅。
@MainActor
final class PlaybackSelectionState: ObservableObject {
    @Published var playingPath: String?
}
