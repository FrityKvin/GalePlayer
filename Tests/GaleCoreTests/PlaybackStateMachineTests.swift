import XCTest
@testable import GaleCore

/// 播放状态机测试：重点回归「切换影片时 `MPV_EVENT_END_FILE(STOP)` 不得破坏播放状态」。
final class PlaybackStateMachineTests: XCTestCase {
    func testInitialStateIsNotPlaying() {
        let sm = PlaybackStateMachine()
        XCTAssertFalse(sm.hasActiveMedia)
        XCTAssertFalse(sm.isLoading)
        XCTAssertFalse(sm.isPlaying)
        XCTAssertTrue(sm.isIdleActive)
    }

    func testFirstLoadTransitionsToPlaying() {
        var sm = PlaybackStateMachine()
        sm.beginLoad()
        XCTAssertTrue(sm.isLoading)
        XCTAssertTrue(sm.isPlaying)

        sm.handleFileLoaded(mpvPaused: false)
        XCTAssertFalse(sm.isLoading)
        XCTAssertTrue(sm.hasActiveMedia)
        XCTAssertTrue(sm.isPlaying)
    }

    func testSwitchingVideosIgnoresPreviousEndFileStopWhileLoading() {
        var sm = PlaybackStateMachine()
        sm.beginLoad()
        sm.handleFileLoaded(mpvPaused: false)
        XCTAssertTrue(sm.isPlaying)

        // 切下一集：loadfile replace 先进入加载态，随后收到上一集的 STOP 事件
        sm.beginLoad()
        sm.handleEndFileStop()
        XCTAssertTrue(sm.isLoading, "新片仍在加载，旧片 STOP 不应清掉 loading")
        XCTAssertTrue(sm.isPlaying, "旧片 STOP 不应误把播放状态置为 false")

        // 新片加载完成，mpv 侧 pause 仍为 false（未再发 pause 属性回调，依赖主动回读）
        sm.handleFileLoaded(mpvPaused: false)
        XCTAssertFalse(sm.isLoading)
        XCTAssertTrue(sm.isPlaying)
    }

    func testSwitchingFromPausedVideoResumesPlaying() {
        var sm = PlaybackStateMachine()
        sm.beginLoad()
        sm.handleFileLoaded(mpvPaused: false)
        sm.handlePauseChanged(true)
        XCTAssertFalse(sm.isPlaying)

        sm.beginLoad()
        sm.handleEndFileStop()
        sm.handleFileLoaded(mpvPaused: false)
        XCTAssertTrue(sm.isPlaying)
    }

    func testPauseAndResumeTransitions() {
        var sm = PlaybackStateMachine()
        sm.beginLoad()
        sm.handleFileLoaded(mpvPaused: false)

        sm.handlePauseChanged(true)
        XCTAssertFalse(sm.isPlaying)

        sm.handlePauseChanged(false)
        XCTAssertTrue(sm.isPlaying)
    }

    func testStopAndIdlePreventSpuriousPlayingState() {
        var sm = PlaybackStateMachine()
        sm.beginLoad()
        sm.handleFileLoaded(mpvPaused: false)
        sm.handleStop()

        XCTAssertFalse(sm.hasActiveMedia)
        XCTAssertFalse(sm.isPlaying)
        XCTAssertTrue(sm.isIdleActive)

        // 空闲态即便收到 pause=false 也不能变成「正在播放」
        sm.handlePauseChanged(false)
        XCTAssertFalse(sm.isPlaying)
    }

    func testIdleActiveWhileNotLoadingClearsActiveMedia() {
        var sm = PlaybackStateMachine()
        sm.beginLoad()
        sm.handleFileLoaded(mpvPaused: false)
        sm.handleIdleActiveChanged(true)

        XCTAssertFalse(sm.hasActiveMedia)
        XCTAssertFalse(sm.isPlaying)
    }

    func testEndFileErrorAndEOFClearPlayingAndLoading() {
        var sm = PlaybackStateMachine()
        sm.beginLoad()
        sm.handleEndFileError()
        XCTAssertFalse(sm.isLoading)
        XCTAssertFalse(sm.isPlaying)
        XCTAssertFalse(sm.hasActiveMedia)

        sm.beginLoad()
        sm.handleFileLoaded(mpvPaused: false)
        sm.handleEOF()
        XCTAssertFalse(sm.isLoading)
        XCTAssertFalse(sm.isPlaying)
        XCTAssertFalse(sm.hasActiveMedia)
    }
}
