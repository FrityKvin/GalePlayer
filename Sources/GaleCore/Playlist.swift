import Foundation

/// 播放列表节点。
///
/// 播放列表树（folder / mediaItem 两种节点）：
/// 树形，文件夹节点可展开，媒体项有序；支持图文两种呈现模式。
public struct PlaylistNode: Codable, Identifiable, Equatable, Sendable {
    public var id: UUID
    public var name: String
    public var url: URL
    public var isFolder: Bool
    public var children: [PlaylistNode]?
    /// 星标（收藏）：用户手动标记，跨会话保留；排序不因星标改变。
    public var isFavorite: Bool

    public init(
        id: UUID = UUID(),
        name: String,
        url: URL,
        isFolder: Bool,
        children: [PlaylistNode]? = nil,
        isFavorite: Bool = false
    ) {
        self.id = id
        self.name = name
        self.url = url
        self.isFolder = isFolder
        self.children = children
        self.isFavorite = isFavorite
    }

    /// 自定义 Codable：老版本落盘的 `playlist.json` 没有 `isFavorite` 字段，
    /// 用合成解码会直接 keyNotFound 抛错，导致用户的列表整个读不出来。
    private enum CodingKeys: String, CodingKey {
        case id, name, url, isFolder, children, isFavorite
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decode(UUID.self, forKey: .id)
        name = try container.decode(String.self, forKey: .name)
        url = try container.decode(URL.self, forKey: .url)
        isFolder = try container.decode(Bool.self, forKey: .isFolder)
        children = try container.decodeIfPresent([PlaylistNode].self, forKey: .children)
        isFavorite = try container.decodeIfPresent(Bool.self, forKey: .isFavorite) ?? false
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(url, forKey: .url)
        try container.encode(isFolder, forKey: .isFolder)
        try container.encodeIfPresent(children, forKey: .children)
        try container.encode(isFavorite, forKey: .isFavorite)
    }

    /// 文件夹节点若所有子项都是文件夹，仍按文件夹展示。
    public var resolvedIsFolder: Bool { isFolder || children != nil }

    /// 深度优先展开出所有媒体文件（播放顺序）。
    public var flattenedMedia: [PlaylistNode] {
        guard let children, !children.isEmpty else {
            return isFolder ? [] : [self]
        }
        return children.flatMap(\.flattenedMedia)
    }
}

/// 播放列表管理。
///
/// 列表行为细节：
/// 文件夹批量导入 + 可配置排序（名称自然序 / 创建日期 / 修改日期 / 拖入序）、
/// 退出保存、打开时清空、最近播放列表、图文/文字双视图偏好、跨进程 FileLock 合并写。
public final class Playlist: @unchecked Sendable {
    private static let ioQueue = DispatchQueue(label: "com.kevin.galeplayer.playlist.io", qos: .utility)

    private let lock = NSLock()
    private var storage = Storage()
    private let fileURL: URL
    private let lockURL: URL
    private var lastKnownSignature: FileSignature?

    private struct FileSignature: Equatable {
        let size: Int
        let modified: TimeInterval
        let inode: UInt64
    }

    public struct CleanupResult: Sendable, Equatable {
        public let removedMediaCount: Int
        public let removedFolderCount: Int
        public let removedIDs: Set<UUID>

        public init(removedMediaCount: Int, removedFolderCount: Int, removedIDs: Set<UUID>) {
            self.removedMediaCount = removedMediaCount
            self.removedFolderCount = removedFolderCount
            self.removedIDs = removedIDs
        }
    }

    public struct Storage: Codable, Sendable {
        public var items: [PlaylistNode] = []
        public var recents: [URL] = []
        /// 退出时清空列表
        public var clearOnExit: Bool = false
        /// 退出时清空最近播放（nil 时回退跟随 clearOnExit 以兼容旧配置）
        public var clearRecentsOnExit: Bool? = nil
        /// 打开文件时清空列表
        public var clearOnOpen: Bool = false
        /// 播放列表自动隐藏秒数（0 = 不自动隐藏）
        public var autoHideSeconds: Double = 3
        public var imageMode: Bool = false
        /// 播放列表排序方式（向后兼容旧版 playlist.json）
        public var sortOrder: PlaylistSortOrder = .nameAscending

        public init() {}

        private enum CodingKeys: String, CodingKey {
            case items, recents, clearOnExit, clearRecentsOnExit, clearOnOpen, autoHideSeconds, imageMode, sortOrder
        }

        public init(from decoder: Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            items = try container.decodeIfPresent([PlaylistNode].self, forKey: .items) ?? []
            recents = try container.decodeIfPresent([URL].self, forKey: .recents) ?? []
            clearOnExit = try container.decodeIfPresent(Bool.self, forKey: .clearOnExit) ?? false
            clearRecentsOnExit = try container.decodeIfPresent(Bool.self, forKey: .clearRecentsOnExit)
            clearOnOpen = try container.decodeIfPresent(Bool.self, forKey: .clearOnOpen) ?? false
            autoHideSeconds = try container.decodeIfPresent(Double.self, forKey: .autoHideSeconds) ?? 3
            imageMode = try container.decodeIfPresent(Bool.self, forKey: .imageMode) ?? false
            sortOrder = try container.decodeIfPresent(PlaylistSortOrder.self, forKey: .sortOrder) ?? .nameAscending
        }
    }

    public init(directory: URL) {
        self.fileURL = directory.appendingPathComponent("playlist.json")
        self.lockURL = directory.appendingPathComponent("playlist.json.lock")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        load()
    }

    // MARK: - 读取

    public var items: [PlaylistNode] {
        lock.lock(); defer { lock.unlock() }
        return storage.items
    }

    public var recents: [URL] {
        lock.lock(); defer { lock.unlock() }
        return storage.recents
    }

    public var settings: Storage {
        lock.lock(); defer { lock.unlock() }
        return storage
    }

    public var imageMode: Bool {
        get { settings.imageMode }
        set { mutate { $0.imageMode = newValue } }
    }

    public var sortOrder: PlaylistSortOrder {
        settings.sortOrder
    }

    // MARK: - 设置写入

    public func setClearOnExit(_ value: Bool) {
        mutate { $0.clearOnExit = value }
    }

    public func setClearRecentsOnExit(_ value: Bool) {
        mutate { $0.clearRecentsOnExit = value }
    }

    public func setClearOnOpen(_ value: Bool) {
        mutate { $0.clearOnOpen = value }
    }

    /// 播放列表自动隐藏秒数；0 = 不自动隐藏。
    public func setAutoHideSeconds(_ seconds: Double) {
        mutate { $0.autoHideSeconds = max(0, seconds) }
    }

    /// 切换排序方式；非 `.manual` 时只重排各个文件夹内部的子项顺序，
    /// 顶层文件夹 Toggle 的手动顺序保持不变。
    public func setSortOrder(_ order: PlaylistSortOrder, resortExisting: Bool = true) {
        mutate { storage in
            storage.sortOrder = order
            if resortExisting && order != .manual {
                storage.items = Self.resorting(storage.items, by: order)
            }
        }
    }

    private static func resorting(_ items: [PlaylistNode], by order: PlaylistSortOrder) -> [PlaylistNode] {
        items.map { node -> PlaylistNode in
            guard node.resolvedIsFolder, let children = node.children else { return node }
            var copy = node
            copy.children = PlaylistSortOrder.sort(children, by: order)
            return copy
        }
    }

    /// 按播放顺序展开的媒体项。
    public var orderedMedia: [PlaylistNode] {
        items.flatMap(\.flattenedMedia)
    }

    /// 媒体项**数量**（不构造数组）。
    public var mediaCount: Int {
        let snapshot = items
        return Self.countMedia(snapshot)
    }

    static func countMedia(_ nodes: [PlaylistNode]) -> Int {
        var total = 0
        for node in nodes {
            if let children = node.children, !children.isEmpty {
                total += countMedia(children)
            } else if !node.isFolder {
                total += 1
            }
        }
        return total
    }

    // MARK: - 写入

    /// 添加媒体文件。
    public func add(files urls: [URL], clearExisting: Bool? = nil, sortOrder: PlaylistSortOrder? = nil) {
        let effectiveOrder = sortOrder ?? self.sortOrder
        let nodes = Self.mediaNodes(from: urls, sortOrder: effectiveOrder)
        guard !nodes.isEmpty else { return }
        mutate { storage in
            if clearExisting ?? storage.clearOnOpen { storage.items.removeAll() }
            storage.items.append(contentsOf: Self.droppingDuplicates(nodes, in: storage.items))
        }
    }

    /// 去掉「已经在列表里的」那些项。
    static func droppingDuplicates(_ newNodes: [PlaylistNode], in existing: [PlaylistNode]) -> [PlaylistNode] {
        var seen = Set<String>()
        for node in existing {
            for item in node.flattenedMedia {
                seen.insert(Self.normalizedKey(item.url))
            }
        }
        var seenFolders = Set<String>()
        for node in existing where node.resolvedIsFolder {
            seenFolders.insert(Self.normalizedKey(node.url))
        }

        var result: [PlaylistNode] = []
        for node in newNodes {
            if node.resolvedIsFolder {
                if !seenFolders.insert(Self.normalizedKey(node.url)).inserted { continue }
                let children = node.flattenedMedia
                let hasNew = children.contains { seen.insert(Self.normalizedKey($0.url)).inserted }
                if hasNew { result.append(node) }
            } else {
                if seen.insert(Self.normalizedKey(node.url)).inserted {
                    result.append(node)
                }
            }
        }
        return result
    }

    /// 把一个 URL 规范化为「可跨会话比较」的形态（解析符号链接 + 标准化）。
    public static func canonical(_ url: URL) -> URL {
        url.resolvingSymlinksInPath().standardizedFileURL
    }

    /// 比对用的路径键（纯字符串标准化，零系统调用）。
    static func normalizedKey(_ url: URL) -> String {
        url.standardizedFileURL.path
    }

    /// 打开或拖入文件夹：单个 toggle；同路径再次拖入 = 就地同步。
    public func add(folder url: URL, clearExisting: Bool? = nil, sortOrder: PlaylistSortOrder? = nil) {
        let effectiveOrder = sortOrder ?? self.sortOrder
        let node = Self.folderNode(for: url, sortOrder: effectiveOrder)
        let targetKey = Self.normalizedKey(node.url)
        mutate { storage in
            let activeOrder = sortOrder ?? storage.sortOrder
            if clearExisting ?? storage.clearOnOpen { storage.items.removeAll() }
            if let index = storage.items.firstIndex(where: {
                $0.resolvedIsFolder && Self.normalizedKey($0.url) == targetKey
            }) {
                storage.items[index] = Self.mergingFolder(storage.items[index], with: node, sortOrder: activeOrder)
            } else {
                let fresh = Self.droppingDuplicates([node], in: storage.items)
                storage.items.append(contentsOf: fresh)
            }
        }
    }

    /// 把新扫描的文件夹节点合并进已有的同路径 toggle。
    ///
    /// - 存活子项：保留旧节点（id / isFavorite 原样），保证星标与选中态不丢；
    /// - 磁盘新增子项：用新扫描节点；
    /// - 磁盘消失子项：移出；
    /// - 排序：`.manual` 时保留原存活顺序并把新增项按名称自然序追加到末尾；
    ///   其余排序模式下对合并后的全部子项重新按 `sortOrder` 排序，绝不掉到最下面。
    static func mergingFolder(
        _ existing: PlaylistNode,
        with fresh: PlaylistNode,
        sortOrder: PlaylistSortOrder = .nameAscending
    ) -> PlaylistNode {
        let oldChildren = existing.flattenedMedia
        var byPath = [String: PlaylistNode](minimumCapacity: oldChildren.count)
        for child in oldChildren {
            byPath[Self.normalizedKey(child.url)] = child
        }

        let freshChildren = fresh.flattenedMedia
        let merged: [PlaylistNode]
        if sortOrder == .manual {
            let freshKeys = Set(freshChildren.map { Self.normalizedKey($0.url) })
            let survived = oldChildren.filter { freshKeys.contains(Self.normalizedKey($0.url)) }
            let added = PlaylistSortOrder.sort(
                freshChildren.filter { byPath[Self.normalizedKey($0.url)] == nil },
                by: .nameAscending
            )
            merged = survived + added
        } else {
            let mapped = freshChildren.map { child in
                byPath[Self.normalizedKey(child.url)] ?? child
            }
            merged = PlaylistSortOrder.sort(mapped, by: sortOrder)
        }

        var copy = existing
        copy.children = merged
        return copy
    }

    /// 追加已构造好的节点树（导入用；不做文件系统扫描）。
    ///
    /// - 对已存在路径且导入节点带星标的条目做 OR 合并（绝不丢失已有或导入的星标）；
    /// - 对已存在路径的文件夹 toggle 合并新子项而不重复建 toggle；
    /// - 对所有导入节点做路径规范化。
    public func addNodes(_ nodes: [PlaylistNode]) {
        guard !nodes.isEmpty else { return }
        let normalizedNodes = nodes.map(Self.normalized)
        mutate { storage in
            Self.mergingIncoming(normalizedNodes, into: &storage.items, sortOrder: storage.sortOrder)
        }
    }

    private static func mergingIncoming(
        _ incoming: [PlaylistNode],
        into existing: inout [PlaylistNode],
        sortOrder: PlaylistSortOrder
    ) {
        var favoriteIncomingPaths = Set<String>()
        func collectFavorites(_ nodes: [PlaylistNode]) {
            for n in nodes {
                if n.resolvedIsFolder {
                    if let c = n.children { collectFavorites(c) }
                } else if n.isFavorite {
                    favoriteIncomingPaths.insert(Self.normalizedKey(n.url))
                }
            }
        }
        collectFavorites(incoming)

        if !favoriteIncomingPaths.isEmpty {
            existing = markingByPath(existing, mediaPaths: favoriteIncomingPaths, favorite: true)
        }

        var seenMedia = Set<String>()
        var folderIndexByKey = [String: Int]()
        for (idx, node) in existing.enumerated() {
            for item in node.flattenedMedia {
                seenMedia.insert(Self.normalizedKey(item.url))
            }
            if node.resolvedIsFolder {
                folderIndexByKey[Self.normalizedKey(node.url)] = idx
            }
        }

        for node in incoming {
            if node.resolvedIsFolder {
                let folderKey = Self.normalizedKey(node.url)
                let newChildren = node.flattenedMedia.filter { seenMedia.insert(Self.normalizedKey($0.url)).inserted }
                if let existingIdx = folderIndexByKey[folderKey] {
                    if !newChildren.isEmpty {
                        var folder = existing[existingIdx]
                        let combined = (folder.children ?? []) + newChildren
                        folder.children = sortOrder == .manual ? combined : PlaylistSortOrder.sort(combined, by: sortOrder)
                        existing[existingIdx] = folder
                    }
                } else if !newChildren.isEmpty {
                    var folderCopy = node
                    folderCopy.children = newChildren
                    folderIndexByKey[folderKey] = existing.count
                    existing.append(folderCopy)
                }
            } else {
                if seenMedia.insert(Self.normalizedKey(node.url)).inserted {
                    existing.append(node)
                }
            }
        }
    }

    /// 直接添加已构造好的节点树（导入 / 测试用；不做文件系统扫描）。
    public func add(nodes: [PlaylistNode], clearExisting: Bool? = nil) {
        let normalizedNodes = nodes.map(Self.normalized)
        mutate { storage in
            if clearExisting ?? storage.clearOnOpen { storage.items.removeAll() }
            storage.items.append(contentsOf: normalizedNodes)
        }
    }

    public func remove(ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let targetPaths = collectPaths(for: ids)
        mutate { storage in
            storage.items = Self.prune(storage.items, removing: ids, removingMediaPaths: targetPaths.media, removingFolderPaths: targetPaths.folders)
        }
    }

    /// 清理指定路径集合对应的失效媒体；若清理后文件夹为空且 `pruneEmptyFolders` 为 true，则一并移除空文件夹节点。
    @discardableResult
    public func removeMissing(paths: Set<String>, pruneEmptyFolders: Bool = true) -> CleanupResult {
        guard !paths.isEmpty else {
            return CleanupResult(removedMediaCount: 0, removedFolderCount: 0, removedIDs: [])
        }
        let preview = Self.pruneMissing(items, paths: paths, pruneEmptyFolders: pruneEmptyFolders)
        guard !preview.removedIDs.isEmpty else {
            return CleanupResult(removedMediaCount: 0, removedFolderCount: 0, removedIDs: [])
        }
        mutate { storage in
            let pruned = Self.pruneMissing(storage.items, paths: paths, pruneEmptyFolders: pruneEmptyFolders)
            storage.items = pruned.items
        }
        return CleanupResult(
            removedMediaCount: preview.removedMediaCount,
            removedFolderCount: preview.removedFolderCount,
            removedIDs: preview.removedIDs
        )
    }

    /// 设置/取消星标。星标只影响显示与筛选，**不改变列表顺序**。
    public func setFavorite(_ ids: Set<UUID>, to value: Bool) {
        guard !ids.isEmpty else { return }
        let targetPaths = collectPaths(for: ids)
        mutate { storage in
            storage.items = Self.marking(
                storage.items,
                ids: ids,
                mediaPaths: targetPaths.media,
                folderPaths: targetPaths.folders,
                favorite: value
            )
        }
    }

    /// 翻转星标（用于列表里的星号点击与右键菜单）。
    public func toggleFavorite(_ ids: Set<UUID>) {
        guard !ids.isEmpty else { return }
        let selected = flattened(items).filter { ids.contains($0.id) }
        guard !selected.isEmpty else { return }
        let allStarred = selected.allSatisfy(\.isFavorite)
        setFavorite(ids, to: !allStarred)
    }

    private func collectPaths(for ids: Set<UUID>) -> (media: Set<String>, folders: Set<String>) {
        var media: Set<String> = []
        var folders: Set<String> = []
        func walk(_ nodes: [PlaylistNode]) {
            for node in nodes {
                if ids.contains(node.id) {
                    if node.resolvedIsFolder {
                        folders.insert(Self.normalizedKey(node.url))
                    } else {
                        media.insert(Self.normalizedKey(node.url))
                    }
                }
                if let children = node.children {
                    walk(children)
                }
            }
        }
        walk(items)
        return (media, folders)
    }

    private static func marking(
        _ items: [PlaylistNode],
        ids: Set<UUID>,
        mediaPaths: Set<String>,
        folderPaths: Set<String>,
        favorite: Bool
    ) -> [PlaylistNode] {
        items.map { node in
            var copy = node
            let key = Self.normalizedKey(node.url)
            let matchedByPath = node.resolvedIsFolder ? folderPaths.contains(key) : mediaPaths.contains(key)
            if ids.contains(node.id) || matchedByPath {
                copy.isFavorite = favorite
            }
            if let children = node.children {
                copy.children = marking(
                    children,
                    ids: ids,
                    mediaPaths: mediaPaths,
                    folderPaths: folderPaths,
                    favorite: favorite
                )
            }
            return copy
        }
    }

    private static func markingByPath(
        _ items: [PlaylistNode],
        mediaPaths: Set<String>,
        favorite: Bool
    ) -> [PlaylistNode] {
        items.map { node in
            var copy = node
            if !node.resolvedIsFolder && mediaPaths.contains(Self.normalizedKey(node.url)) {
                copy.isFavorite = favorite
            }
            if let children = node.children {
                copy.children = markingByPath(children, mediaPaths: mediaPaths, favorite: favorite)
            }
            return copy
        }
    }

    private func flattened(_ items: [PlaylistNode]) -> [PlaylistNode] {
        items.flatMap { $0.flattenedMedia }
    }

    public func clear() {
        mutate { $0.items.removeAll() }
    }

    /// 移动/排序顶层播放列表项。
    public func move(fromOffsets: IndexSet, toOffset: Int) {
        mutate { storage in
            storage.items = Self.reordered(storage.items, from: fromOffsets, to: toOffset)
        }
    }

    /// 把展开后的可见行拖拽下标映射为顶层 `items` 下标，避免文件夹展开时拖拽越界。
    public static func mapVisibleMove(
        visibleDepths: [Int],
        from source: IndexSet,
        to destination: Int
    ) -> (from: IndexSet, to: Int) {
        var topIndexByVisible: [Int: Int] = [:]
        var topCount = 0
        for (visibleIndex, depth) in visibleDepths.enumerated() where depth == 0 {
            topIndexByVisible[visibleIndex] = topCount
            topCount += 1
        }
        var mappedFrom = IndexSet()
        for idx in source {
            if let topIdx = topIndexByVisible[idx] {
                mappedFrom.insert(topIdx)
            }
        }
        let clampedDest = min(max(0, destination), visibleDepths.count)
        let mappedTo = visibleDepths.prefix(clampedDest).filter { $0 == 0 }.count
        return (mappedFrom, mappedTo)
    }

    static func reordered<T>(_ items: [T], from source: IndexSet, to destination: Int) -> [T] {
        let moving = source.sorted().map { items[$0] }
        var remaining = items
        for index in source.sorted(by: >) {
            remaining.remove(at: index)
        }
        let removedBefore = source.filter { $0 < destination }.count
        let insertion = min(max(0, destination - removedBefore), remaining.count)
        remaining.insert(contentsOf: moving, at: insertion)
        return remaining
    }

    public func recordRecent(_ url: URL, limit: Int = 20) {
        let normalized = Self.canonical(url)
        mutate { storage in
            storage.recents.removeAll { $0 == normalized }
            storage.recents.insert(normalized, at: 0)
            if storage.recents.count > limit {
                storage.recents = Array(storage.recents.prefix(limit))
            }
        }
    }

    public func clearRecents() {
        mutate { $0.recents.removeAll() }
    }

    // MARK: - 扫描与排序

    public static func mediaNodes(
        from urls: [URL],
        sortOrder: PlaylistSortOrder = .nameAscending
    ) -> [PlaylistNode] {
        let nodes = urls
            .map(Self.canonical)
            .filter { MediaTypes.isSupported($0) }
            .map { PlaylistNode(name: $0.lastPathComponent, url: $0, isFolder: false) }
        return PlaylistSortOrder.sort(nodes, by: sortOrder)
    }

    /// 文件夹节点：单个 toggle，children 为递归扫出的**扁平**媒体文件列表。
    public static func folderNode(
        for url: URL,
        sortOrder: PlaylistSortOrder = .nameAscending
    ) -> PlaylistNode {
        let root = Self.canonical(url)
        return PlaylistNode(
            name: url.lastPathComponent,
            url: root,
            isFolder: true,
            children: scanAllMedia(root: root, sortOrder: sortOrder)
        )
    }

    /// 递归收集 `root` 下所有支持的媒体文件（不产生中间文件夹节点），
    /// 并按指定的 `sortOrder` 排序（`.manual` 时以名称自然序作为初始顺序）。
    private static func scanAllMedia(
        root: URL,
        sortOrder: PlaylistSortOrder = .nameAscending
    ) -> [PlaylistNode] {
        var collected: [PlaylistNode] = []

        func walk(_ directory: URL) {
            guard let entries = try? FileManager.default.contentsOfDirectory(
                at: directory,
                includingPropertiesForKeys: [.isDirectoryKey],
                options: [.skipsHiddenFiles]
            ) else { return }

            for entry in entries {
                let isDirectory = (try? entry.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
                if isDirectory {
                    walk(entry)
                } else if MediaTypes.isSupported(entry) {
                    collected.append(
                        PlaylistNode(name: entry.lastPathComponent, url: entry, isFolder: false)
                    )
                }
            }
        }

        walk(root)
        let effectiveOrder: PlaylistSortOrder = (sortOrder == .manual) ? .nameAscending : sortOrder
        return PlaylistSortOrder.sort(collected, by: effectiveOrder)
    }

    private static func prune(
        _ nodes: [PlaylistNode],
        removing ids: Set<UUID>,
        removingMediaPaths: Set<String>,
        removingFolderPaths: Set<String>
    ) -> [PlaylistNode] {
        nodes.compactMap { node in
            let key = Self.normalizedKey(node.url)
            let matchedByPath = node.resolvedIsFolder ? removingFolderPaths.contains(key) : removingMediaPaths.contains(key)
            if ids.contains(node.id) || matchedByPath { return nil }
            var copy = node
            if let children = node.children {
                copy.children = prune(
                    children,
                    removing: ids,
                    removingMediaPaths: removingMediaPaths,
                    removingFolderPaths: removingFolderPaths
                )
            }
            return copy
        }
    }

    private static func pruneMissing(
        _ nodes: [PlaylistNode],
        paths: Set<String>,
        pruneEmptyFolders: Bool
    ) -> (items: [PlaylistNode], removedMediaCount: Int, removedFolderCount: Int, removedIDs: Set<UUID>) {
        var removedMedia = 0
        var removedFolder = 0
        var removedIDs = Set<UUID>()

        func walk(_ list: [PlaylistNode]) -> [PlaylistNode] {
            var kept: [PlaylistNode] = []
            kept.reserveCapacity(list.count)
            for node in list {
                if node.resolvedIsFolder {
                    let sub = walk(node.children ?? [])
                    if pruneEmptyFolders && sub.isEmpty {
                        removedFolder += 1
                        removedIDs.insert(node.id)
                    } else {
                        var copy = node
                        copy.children = sub
                        kept.append(copy)
                    }
                } else {
                    if paths.contains(Self.normalizedKey(node.url)) {
                        removedMedia += 1
                        removedIDs.insert(node.id)
                    } else {
                        kept.append(node)
                    }
                }
            }
            return kept
        }

        let result = walk(nodes)
        return (result, removedMedia, removedFolder, removedIDs)
    }

    /// 自然序比较：`第2集` 排在 `第10集` 之前。
    public static func naturalCompare(_ lhs: String, _ rhs: String) -> Bool {
        lhs.localizedStandardCompare(rhs) == .orderedAscending
    }

    // MARK: - 磁盘（跨进程 FileLock 增量合并 + 后台串行写）

    private func mutate(_ operation: @escaping @Sendable (inout Storage) -> Void) {
        lock.lock()
        operation(&storage)
        let snapshot = storage
        lock.unlock()

        Self.ioQueue.async {
            self.persistMerging(snapshot: snapshot, applyToDisk: operation)
        }
    }

    /// 等待所有排队的磁盘写入完成。
    public func flushSync() {
        Self.ioQueue.sync {}
    }

    /// 检查磁盘是否被其他实例修改；若有变更则加锁重读并返回 `true`。
    @discardableResult
    public func reloadIfChangedOnDisk() -> Bool {
        flushSync()
        let diskSig = Self.signature(of: fileURL)
        lock.lock()
        let unchanged = (diskSig == lastKnownSignature)
        lock.unlock()
        if unchanged { return false }

        let reloaded = FileLock.withLock(lockURL.path) { () -> Bool in
            let currentSig = Self.signature(of: fileURL)
            lock.lock()
            let stillSame = (currentSig == lastKnownSignature)
            lock.unlock()
            if stillSame { return false }

            guard let decoded = Self.readFromDisk(fileURL) else { return false }
            var diskStorage = decoded
            diskStorage.items = diskStorage.items.map(Self.normalized)
            lock.lock()
            storage = diskStorage
            lastKnownSignature = currentSig
            lock.unlock()
            return true
        }
        return reloaded ?? false
    }

    private func persistMerging(snapshot: Storage, applyToDisk: (inout Storage) -> Void) {
        _ = FileLock.withLock(lockURL.path) {
            let diskSig = Self.signature(of: fileURL)
            let canSkipRead: Bool = {
                lock.lock(); defer { lock.unlock() }
                return diskSig != nil && diskSig == lastKnownSignature
            }()

            if canSkipRead {
                if Self.writeToDisk(snapshot, url: fileURL) {
                    let newSig = Self.signature(of: fileURL)
                    lock.lock()
                    lastKnownSignature = newSig
                    lock.unlock()
                }
            } else if var diskStorage = Self.readFromDisk(fileURL) {
                diskStorage.items = diskStorage.items.map(Self.normalized)
                applyToDisk(&diskStorage)
                let wrote = Self.writeToDisk(diskStorage, url: fileURL)
                let newSig = wrote ? Self.signature(of: fileURL) : nil
                lock.lock()
                storage = diskStorage
                if let newSig {
                    lastKnownSignature = newSig
                }
                lock.unlock()
            } else {
                if Self.writeToDisk(snapshot, url: fileURL) {
                    let newSig = Self.signature(of: fileURL)
                    lock.lock()
                    lastKnownSignature = newSig
                    lock.unlock()
                }
            }
        }
    }

    private func load() {
        // 排干同进程尚未落盘的写操作，确保紧接着重开读取时立即可见
        Self.ioQueue.sync {}
        guard let decoded = Self.readFromDisk(fileURL) else { return }
        lock.lock()
        storage = decoded
        lastKnownSignature = Self.signature(of: fileURL)
        lock.unlock()

        // 旧版本会把子文件夹也存成文件夹节点；这里统一压平成「单层 toggle」并规范化路径。
        let normalized = decoded.items.map(Self.normalized)
        if normalized != decoded.items {
            mutate { $0.items = normalized }
        }
    }

    /// 把文件夹节点压平：children 只保留媒体文件（递归展开，见 `flattenedMedia`）。
    static func normalized(_ item: PlaylistNode) -> PlaylistNode {
        guard item.resolvedIsFolder else {
            var single = item
            single.url = Self.canonical(item.url)
            return single
        }
        var copy = item
        copy.url = Self.canonical(item.url)
        copy.children = item.flattenedMedia.map { child in
            var c = child
            c.url = Self.canonical(child.url)
            return c
        }
        return copy
    }

    private static func signature(of url: URL) -> FileSignature? {
        guard let attrs = try? FileManager.default.attributesOfItem(atPath: url.path),
              let size = attrs[.size] as? Int,
              let modified = attrs[.modificationDate] as? Date
        else { return nil }
        let inode = (attrs[.systemFileNumber] as? NSNumber)?.uint64Value ?? 0
        return FileSignature(size: size, modified: modified.timeIntervalSince1970, inode: inode)
    }

    private static func readFromDisk(_ url: URL) -> Storage? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return try? JSONDecoder().decode(Storage.self, from: data)
    }

    @discardableResult
    private static func writeToDisk(_ snapshot: Storage, url: URL) -> Bool {
        guard let data = try? JSONEncoder.compact.encode(snapshot) else { return false }
        do {
            try data.write(to: url, options: .atomic)
            return true
        } catch {
            return false
        }
    }

    /// 退出时按设置清空，并等待排队的写操作全部落盘。
    public func prepareForExit() {
        let s = settings
        if s.clearOnExit {
            clear()
        }
        if s.clearRecentsOnExit ?? s.clearOnExit {
            clearRecents()
        }
        flushSync()
    }
}
