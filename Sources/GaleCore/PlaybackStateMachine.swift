import Foundation

/// Authoritative playback state machine synchronized with libmpv events and properties.
///
/// Prevents UI desynchronization when switching files (`loadfile ... replace` emits
/// `MPV_EVENT_END_FILE` with `MPV_END_FILE_REASON_STOP` for the previous file while
/// the next file is already loading) or when mpv is idle.
public struct PlaybackStateMachine: Equatable, Sendable {
    public private(set) var hasActiveMedia: Bool = false
    public private(set) var isLoading: Bool = false
    public private(set) var isPaused: Bool = false
    public private(set) var isIdleActive: Bool = true

    public init() {}

    public var isPlaying: Bool {
        hasActiveMedia && !isIdleActive && !isPaused
    }

    public mutating func beginLoad() {
        hasActiveMedia = true
        isLoading = true
        isPaused = false
        isIdleActive = false
    }

    public mutating func handleFileLoaded(mpvPaused: Bool?) {
        isLoading = false
        hasActiveMedia = true
        isIdleActive = false
        if let mpvPaused {
            isPaused = mpvPaused
        }
    }

    public mutating func handlePauseChanged(_ paused: Bool) {
        isPaused = paused
    }

    public mutating func handleIdleActiveChanged(_ idle: Bool) {
        isIdleActive = idle
        if idle && !isLoading {
            hasActiveMedia = false
        }
    }

    public mutating func handleEndFileStop() {
        guard !isLoading else { return }
        hasActiveMedia = false
        isIdleActive = true
    }

    public mutating func handleEndFileError() {
        isLoading = false
        hasActiveMedia = false
        isIdleActive = true
    }

    public mutating func handleEOF() {
        isLoading = false
        hasActiveMedia = false
        isIdleActive = true
    }

    public mutating func handleStop() {
        isLoading = false
        hasActiveMedia = false
        isIdleActive = true
    }
}
