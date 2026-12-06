import Foundation
import SwiftUI
import GaleCore

/// 应用设置与播放列表状态（对 `GaleCore.Playlist` 的 SwiftUI 封装）。
@MainActor
final class AppSettings: ObservableObject {
    let directory: URL
    private let playlist: Playlist
    private let defaults = UserDefaults.standard

    @Published private(set) var playlistItems: [PlaylistNode] = []
    @Published private(set) var recents: [URL] = []
    @Published private(set) var sortOrder: PlaylistSortOrder = .nameAscending
    @Published private(set) var playlistRevision: UInt64 = 0
    @Published private(set) var isCleaningMissing: Bool = false

    @Published var imageMode: Bool = false { didSet { playlist.imageMode = imageMode } }
    @Published var clearOnExit: Bool = false
    @Published var clearRecentsOnExit: Bool = false
    @Published var clearOnOpen: Bool = false
    @Published var restartOnEnd: Bool = false
    @Published var screenshotDirectory: URL

    /// 快进/快退秒数，可在设置里调 1–60 秒。
    @Published private(set) var seekStepSeconds: Int = 10

    /// 可选范围（UI 与写入都以此为准，避免落盘脏数据）。
    nonisolated static let seekStepRange = 1...60

    private enum Key {
        static let clearOnExit = "clearOnExit"
        static let clearRecentsOnExit = "clearRecentsOnExit"
        static let clearOnOpen = "clearOnOpen"
        static let screenshotDir = "screenshotDirectory"
        static let restartOnEnd = "restartOnEnd"
        static let seekStep = "seekStepSeconds"
    }

    init(directory: URL) {
        self.directory = directory
        self.playlist = Playlist(directory: directory)
        self.imageMode = playlist.imageMode
        self.sortOrder = playlist.sortOrder
        let storedClearOnExit = defaults.bool(forKey: Key.clearOnExit)
        self.clearOnExit = storedClearOnExit
        if defaults.object(forKey: Key.clearRecentsOnExit) != nil {
            self.clearRecentsOnExit = defaults.bool(forKey: Key.clearRecentsOnExit)
        } else {
            self.clearRecentsOnExit = storedClearOnExit
        }
        self.clearOnOpen = defaults.bool(forKey: Key.clearOnOpen)
        self.restartOnEnd = defaults.bool(forKey: Key.restartOnEnd)
        let storedStep = defaults.integer(forKey: Key.seekStep)
        self.seekStepSeconds = Self.clampSeekStep(storedStep == 0 ? 10 : storedStep)

        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask).first
            ?? FileManager.default.homeDirectoryForCurrentUser
        let saved = defaults.string(forKey: Key.screenshotDir)
        self.screenshotDirectory = saved.map { URL(fileURLWithPath: $0) } ?? pictures.appendingPathComponent("Gale")

        if playlist.settings.clearOnExit != self.clearOnExit {
            playlist.setClearOnExit(self.clearOnExit)
        }
        if playlist.settings.clearRecentsOnExit != self.clearRecentsOnExit {
            playlist.setClearRecentsOnExit(self.clearRecentsOnExit)
        }
        if playlist.settings.clearOnOpen != self.clearOnOpen {
            playlist.setClearOnOpen(self.clearOnOpen)
        }

        refresh()
        // 启动异步探测缺失文件，不阻塞主线程启动
        refreshMissingFilesAsync()
    }

    /// 播放顺序的媒体项缓存与 O(1) 索引。
    private(set) var orderedMediaCache: [PlaylistNode] = []
    private(set) var mediaCountCache = 0
    private var nodeByID: [UUID: PlaylistNode] = [:]
    private var nodeByPath: [String: PlaylistNode] = [:]

    /// 判定为「文件不在本机」的媒体路径集合（已规范化）。
    @Published private(set) var missingMediaPaths: Set<String> = []

    private var missingScanTask: Task<Void, Never>?
    private var missingScanGeneration: UInt64 = 0

    /// 异步全表刷新缺失标记：在后台线程执行 `fileExists`，回到主线程仅在集合变化时发布更新。
    func refreshMissingFilesAsync() {
        missingScanTask?.cancel()
        missingScanGeneration &+= 1
        let generation = missingScanGeneration
        let paths = MissingFiles.mediaPaths(from: playlistItems)

        missingScanTask = Task.detached(priority: .utility) { [weak self] in
            let found = MissingFiles.missing(in: paths) { path in
                FileManager.default.fileExists(atPath: path)
            }
            guard !Task.isCancelled else { return }
            await MainActor.run { [weak self] in
                guard let self, self.missingScanGeneration == generation else { return }
                if self.missingMediaPaths != found {
                    self.missingMediaPaths = found
                }
            }
        }
    }

    /// 同步全表刷新缺失标记（供 `MissingFileTest` 自检使用）。
    func refreshMissingFiles() {
        missingScanTask?.cancel()
        missingScanGeneration &+= 1
        let paths = MissingFiles.mediaPaths(from: playlistItems)
        let found = MissingFiles.missing(in: paths) { path in
            FileManager.default.fileExists(atPath: path)
        }
        if missingMediaPaths != found {
            missingMediaPaths = found
        }
    }

    /// 局部标记单个路径（播放跳过时用，代价一次 stat）。
    func markMissing(_ path: String) {
        guard FileManager.default.fileExists(atPath: path) == false else { return }
        missingMediaPaths.insert(path)
    }

    func refresh() {
        let items = playlist.items
        playlistItems = items
        recents = playlist.recents
        sortOrder = playlist.sortOrder
        orderedMediaCache = playlist.orderedMedia
        mediaCountCache = orderedMediaCache.count
        rebuildIndexes(from: items)
        playlistRevision &+= 1
    }

    private func rebuildIndexes(from items: [PlaylistNode]) {
        var idMap = [UUID: PlaylistNode]()
        var pathMap = [String: PlaylistNode]()
        func walk(_ nodes: [PlaylistNode]) {
            for node in nodes {
                idMap[node.id] = node
                if !node.resolvedIsFolder {
                    pathMap[node.url.standardizedFileURL.path] = node
                }
                if let children = node.children {
                    walk(children)
                }
            }
        }
        walk(items)
        nodeByID = idMap
        nodeByPath = pathMap
    }

    func node(for id: UUID) -> PlaylistNode? {
        nodeByID[id]
    }

    func node(forPath path: String) -> PlaylistNode? {
        nodeByPath[path]
    }

    func isFavorite(forPath path: String?) -> Bool {
        guard let path else { return false }
        return nodeByPath[path]?.isFavorite ?? false
    }

    /// 收集指定 ID（含其下所有子节点）的规范化媒体路径与节点 ID。
    func descendantsInfo(for ids: Set<UUID>) -> (ids: Set<UUID>, mediaPaths: Set<String>) {
        var allIDs = ids
        var mediaPaths = Set<String>()
        for id in ids {
            guard let node = nodeByID[id] else { continue }
            if node.resolvedIsFolder {
                for child in node.flattenedMedia {
                    allIDs.insert(child.id)
                    mediaPaths.insert(child.url.standardizedFileURL.path)
                }
            } else {
                mediaPaths.insert(node.url.standardizedFileURL.path)
            }
        }
        return (allIDs, mediaPaths)
    }

    var orderedMedia: [PlaylistNode] { orderedMediaCache }
    var mediaCount: Int { mediaCountCache }

    func addFiles(_ urls: [URL]) {
        playlist.add(files: urls, clearExisting: clearOnOpen)
        refresh()
        refreshMissingFilesAsync()
    }

    func addFolder(_ url: URL) {
        playlist.add(folder: url, clearExisting: clearOnOpen)
        refresh()
        refreshMissingFilesAsync()
    }

    func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let removed = descendantsInfo(for: ids)
        playlist.remove(ids: ids)
        refresh()
        // 增量扣减缺失集合，绝不在主线程重扫 1000+ 文件
        if !removed.mediaPaths.isEmpty {
            let updated = missingMediaPaths.subtracting(removed.mediaPaths)
            if updated != missingMediaPaths {
                missingMediaPaths = updated
            }
        }
    }

    func clearPlaylist() {
        playlist.clear()
        refresh()
        if !missingMediaPaths.isEmpty {
            missingMediaPaths = []
        }
    }

    func clearRecents() {
        playlist.clearRecents()
        recents = playlist.recents
    }

    func move(fromOffsets: IndexSet, toOffset: Int) {
        playlist.move(fromOffsets: fromOffsets, toOffset: toOffset)
        refresh()
    }

    func setSortOrder(_ order: PlaylistSortOrder) {
        playlist.setSortOrder(order, resortExisting: true)
        refresh()
    }

    func recordRecent(_ url: URL) {
        playlist.recordRecent(url)
        recents = playlist.recents
    }

    func setClearOnExit(_ value: Bool) {
        clearOnExit = value
        defaults.set(value, forKey: Key.clearOnExit)
        playlist.setClearOnExit(value)
    }

    func setClearRecentsOnExit(_ value: Bool) {
        clearRecentsOnExit = value
        defaults.set(value, forKey: Key.clearRecentsOnExit)
        playlist.setClearRecentsOnExit(value)
    }

    func setClearOnOpen(_ value: Bool) {
        clearOnOpen = value
        defaults.set(value, forKey: Key.clearOnOpen)
        playlist.setClearOnOpen(value)
    }

    func setRestartOnEnd(_ value: Bool) {
        restartOnEnd = value
        defaults.set(value, forKey: Key.restartOnEnd)
    }

    /// 设置快进/快退秒数，自动夹到 1–60。
    func setSeekStepSeconds(_ value: Int) {
        let clamped = Self.clampSeekStep(value)
        seekStepSeconds = clamped
        defaults.set(clamped, forKey: Key.seekStep)
    }

    nonisolated static func clampSeekStep(_ value: Int) -> Int {
        min(max(value, seekStepRange.lowerBound), seekStepRange.upperBound)
    }

    /// 导入用：追加节点树并刷新 UI。
    func addNodes(_ nodes: [PlaylistNode]) {
        playlist.addNodes(nodes)
        refresh()
        refreshMissingFilesAsync()
    }

    /// 星标：写入播放列表并刷新 UI（排序不变）。
    func toggleFavorite(_ ids: Set<UUID>) {
        playlist.toggleFavorite(ids)
        refresh()
    }

    func setFavorite(_ ids: Set<UUID>, to value: Bool) {
        playlist.setFavorite(ids, to: value)
        refresh()
    }

    /// 一键清理失效影片（并自动移除变空的文件夹节点）。
    func cleanMissingFiles() async -> Playlist.CleanupResult {
        guard !isCleaningMissing else {
            return Playlist.CleanupResult(removedMediaCount: 0, removedFolderCount: 0, removedIDs: [])
        }
        isCleaningMissing = true
        defer { isCleaningMissing = false }

        if playlist.reloadIfChangedOnDisk() {
            refresh()
        }

        let paths = MissingFiles.mediaPaths(from: playlistItems)
        let missing = await Task.detached(priority: .utility) {
            MissingFiles.missing(in: paths) { path in
                FileManager.default.fileExists(atPath: path)
            }
        }.value

        guard !missing.isEmpty else {
            if !missingMediaPaths.isEmpty { missingMediaPaths = [] }
            return Playlist.CleanupResult(removedMediaCount: 0, removedFolderCount: 0, removedIDs: [])
        }

        let result = playlist.removeMissing(paths: missing, pruneEmptyFolders: true)
        missingMediaPaths = missingMediaPaths.subtracting(missing)
        refresh()
        return result
    }

    /// 磁盘若有其他窗口写入，增量刷新本地视图。
    func reloadIfChangedOnDisk() {
        if playlist.reloadIfChangedOnDisk() {
            refresh()
            refreshMissingFilesAsync()
        }
    }

    func setScreenshotDirectory(_ url: URL) {
        screenshotDirectory = url
        defaults.set(url.path, forKey: Key.screenshotDir)
    }

    func prepareForExit() {
        playlist.prepareForExit()
    }
}
