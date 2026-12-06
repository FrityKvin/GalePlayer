import AppKit
import SwiftUI
import UniformTypeIdentifiers
import GaleCore

/// 统一拖放 URL 收集器：严格按 Finder 传入 `providers` 索引保序，并在全部解析完成后单次回调。
enum DropURLCollector {
    private final class SlotBox: @unchecked Sendable {
        private let lock = NSLock()
        private var slots: [URL?]

        init(count: Int) {
            slots = [URL?](repeating: nil, count: count)
        }

        func set(_ url: URL, at index: Int) {
            lock.lock()
            slots[index] = url
            lock.unlock()
        }

        func orderedURLs() -> [URL] {
            lock.lock(); defer { lock.unlock() }
            return slots.compactMap { $0 }
        }
    }

    static func collect(from providers: [NSItemProvider], completion: @escaping @MainActor ([URL]) -> Void) -> Bool {
        let fileProviders = providers.filter { $0.hasItemConformingToTypeIdentifier("public.file-url") }
        guard !fileProviders.isEmpty else { return false }

        let group = DispatchGroup()
        let box = SlotBox(count: fileProviders.count)

        for (index, provider) in fileProviders.enumerated() {
            group.enter()
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                defer { group.leave() }
                guard let url else { return }
                box.set(url, at: index)
            }
        }

        group.notify(queue: .main) {
            let ordered = box.orderedURLs()
            guard !ordered.isEmpty else { return }
            MainActor.assumeIsolated {
                completion(ordered)
            }
        }
        return true
    }
}

/// 右侧面板：播放列表 / 关键帧两个标签页。
struct SidebarPanel: View {
    let core: PlayerCore
    @Binding var tab: SidebarTab
    @Binding var visible: Bool

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                ForEach(SidebarTab.allCases) { item in
                    Text(item.rawValue).tag(item)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(10)

            Divider()

            switch tab {
            case .playlist:
                PlaylistPanel(core: core)
            case .chapters:
                ChapterPanel()
            }
        }
        .frame(minWidth: 240, maxWidth: .infinity)
        .background(.background)
    }
}

// MARK: - 播放列表

struct PlaylistPanel: View {
    /// 只用于派发动作（非 @EnvironmentObject），避免音量/loading/章节变化触发千行列表重算。
    let core: PlayerCore
    @EnvironmentObject private var settings: AppSettings
    @EnvironmentObject private var selectionState: PlaybackSelectionState

    @State private var selection: PlaylistNode.ID?
    @State private var expandedFolders: Set<PlaylistNode.ID> = []
    @State private var cachedVisibleRows: [VisibleRow] = []
    @State private var showingSortPopover = false

    var body: some View {
        RenderCounters.playlistPanel += 1   // 资源自检用
        return VStack(spacing: 0) {
            header
            Divider()
            content
            Divider()
            footer
        }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            dropFiles(providers)
        }
    }

    private var header: some View {
        HStack(spacing: 6) {
            Text("播放列表")
                .font(.headline)
            Text("\(settings.mediaCount)")
                .font(.caption)
                .foregroundStyle(.secondary)
            Spacer()

            Button {
                showingSortPopover.toggle()
            } label: {
                HStack(spacing: 3) {
                    Image(systemName: "arrow.up.arrow.down")
                        .font(.system(size: 10))
                    Text(settings.sortOrder.shortLabel)
                        .font(.system(size: 11))
                    Image(systemName: "chevron.down")
                        .font(.system(size: 8, weight: .semibold))
                }
                .foregroundStyle(.secondary)
                .padding(.horizontal, 5)
                .padding(.vertical, 2)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .fixedSize()
            .help("文件夹内影片排序方式（不影响文件夹顺序）")
            .popover(isPresented: $showingSortPopover, arrowEdge: .bottom) {
                SortOrderPopoverContent(currentOrder: settings.sortOrder) { order in
                    settings.setSortOrder(order)
                    showingSortPopover = false
                }
            }

            // 图文 / 文字两种模式
            Picker("", selection: $settings.imageMode) {
                Image(systemName: "text.alignleft").tag(false)
                Image(systemName: "square.grid.2x2").tag(true)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 68)
        }
        .padding(10)
    }

    @ViewBuilder
    private var content: some View {
        if settings.playlistItems.isEmpty {
            VStack(spacing: 8) {
                Spacer()
                Image(systemName: "rectangle.stack.badge.plus")
                    .font(.system(size: 30, weight: .thin))
                    .foregroundStyle(.tertiary)
                Text("列表是空的")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                Text("拖文件/文件夹进来，或用下方按钮添加")
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                Spacer()
            }
            .frame(maxWidth: .infinity)
        } else {
            List(selection: $selection) {
                let playingPath = selectionState.playingPath
                let missingPaths = settings.missingMediaPaths
                ForEach(cachedVisibleRows) { row in
                    let nodeID = row.node.id
                    PlaylistRow(
                        node: row.node,
                        depth: row.depth,
                        imageMode: settings.imageMode,
                        isCurrent: PlaylistRow.isCurrent(row.node, playingPath: playingPath),
                        isMissing: PlaylistRow.isMissing(row.node, missingPaths: missingPaths),
                        isExpanded: row.node.resolvedIsFolder && expandedFolders.contains(nodeID),
                        onToggleExpand: { toggleExpansion(nodeID) },
                        onToggleFavorite: row.node.resolvedIsFolder ? nil : { settings.toggleFavorite([$0]) }
                    )
                    .equatable()
                    .moveDisabled(row.depth > 0)
                }
                .onMove { indices, newOffset in
                    let mapped = Playlist.mapVisibleMove(
                        visibleDepths: cachedVisibleRows.map(\.depth),
                        from: indices,
                        to: newOffset
                    )
                    guard !mapped.from.isEmpty else { return }
                    settings.move(fromOffsets: mapped.from, toOffset: mapped.to)
                }
            }
            .listStyle(.sidebar)
            .onAppear {
                syncExpansionWithPlayback()
                rebuildVisibleRows()
            }
            .onChange(of: settings.playlistRevision) { _, _ in
                rebuildVisibleRows()
            }
            .onChange(of: expandedFolders) { _, _ in
                rebuildVisibleRows()
            }
            .onChange(of: selectionState.playingPath) { _, _ in
                syncExpansionWithPlayback()
            }
            .contextMenu(forSelectionType: PlaylistNode.ID.self) { ids in
                let targetNode = ids.first.flatMap { settings.node(for: $0) }
                let starred = targetNode?.isFavorite ?? false
                let firstMissing = targetNode.map {
                    PlaylistRow.isMissing($0, missingPaths: settings.missingMediaPaths)
                } ?? false
                if let node = targetNode, !node.resolvedIsFolder {
                    Button(starred ? "取消星标" : "加星标") { settings.setFavorite(ids, to: !starred) }
                    Button("在新窗口打开") {
                        if !MultiInstance.openInNewInstance(node.url) {
                            NSSound.beep()
                        }
                    }
                    .disabled(firstMissing)
                }
                Divider()
                Button("移除") {
                    if let currentSelection = selection, ids.contains(currentSelection) {
                        selection = nil
                    }
                    // 避开 NSMenu 关闭动画与 NSTableView 批量删除在同一帧冲突导致卡死
                    DispatchQueue.main.async {
                        core.removeFromPlaylist(ids: ids)
                    }
                }
                Button("在访达中显示") {
                    if let node = targetNode {
                        NSWorkspace.shared.activateFileViewerSelecting([node.url])
                    }
                }
                .disabled(firstMissing)
            } primaryAction: { ids in
                if let first = ids.first,
                   let node = settings.node(for: first),
                   !node.resolvedIsFolder {
                    core.play(node: node, in: settings.orderedMedia)
                }
            }
        }
    }

    private func toggleExpansion(_ id: PlaylistNode.ID) {
        if expandedFolders.contains(id) {
            expandedFolders.remove(id)
        } else {
            expandedFolders.insert(id)
        }
    }

    private func rebuildVisibleRows() {
        var rows: [VisibleRow] = []
        rows.reserveCapacity(settings.playlistItems.count * 2)
        for node in settings.playlistItems {
            rows.append(VisibleRow(node: node, depth: 0))
            guard node.resolvedIsFolder,
                  expandedFolders.contains(node.id),
                  let children = node.children
            else { continue }
            for child in children {
                rows.append(VisibleRow(node: child, depth: 1))
            }
        }
        cachedVisibleRows = rows
    }

    /// 正在播放的媒体属于哪个文件夹 → 自动展开它。
    private func syncExpansionWithPlayback() {
        guard let target = selectionState.playingPath else { return }

        func owner(_ nodes: [PlaylistNode]) -> PlaylistNode.ID? {
            for node in nodes where node.resolvedIsFolder {
                if node.flattenedMedia.contains(where: { $0.url.path == target }) {
                    return node.id
                }
            }
            return nil
        }
        guard let folderID = owner(settings.playlistItems) else { return }
        if expandedFolders.contains(folderID) { return }
        withAnimation(.easeInOut(duration: 0.15)) {
            _ = expandedFolders.insert(folderID)
        }
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                openFiles()
            } label: {
                Label("文件", systemImage: "doc.badge.plus")
            }
            Button {
                openFolder()
            } label: {
                Label("文件夹", systemImage: "folder.badge.plus")
            }
            Spacer()
            Button {
                core.exportPlaylist()
            } label: {
                Image(systemName: "square.and.arrow.up")
            }
            .disabled(settings.playlistItems.isEmpty)
            .help("导出播放列表（含文件夹层级、星标与关键帧）")
            Button {
                core.importPlaylist()
            } label: {
                Image(systemName: "square.and.arrow.down")
            }
            .help("导入 Gale 播放列表（追加，不清空当前列表）")
            Button(role: .destructive) {
                settings.clearPlaylist()
            } label: {
                Image(systemName: "trash")
            }
            .disabled(settings.playlistItems.isEmpty)
            .help("清空播放列表")
        }
        .controlSize(.small)
        .padding(8)
    }

    // MARK: - 动作

    private func openFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = true
        panel.allowedContentTypes = MediaTypes.all.sorted().compactMap { UTType(filenameExtension: $0) }
        guard panel.runModal() == .OK else { return }
        let urls = panel.urls
        settings.addFiles(urls.filter { !isDirectory($0) })
        for dir in urls where isDirectory(dir) { settings.addFolder(dir) }
        if core.currentURL == nil, let first = settings.orderedMedia.first {
            core.play(node: first, in: settings.orderedMedia)
        }
    }

    private func openFolder() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = false
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        settings.addFolder(url)
    }

    private func dropFiles(_ providers: [NSItemProvider]) -> Bool {
        DropURLCollector.collect(from: providers) { urls in
            _ = core.importDropped(urls)
        }
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }

    /// 一行可见项：节点 + 缩进层级。
    struct VisibleRow: Identifiable {
        let node: PlaylistNode
        let depth: Int
        var id: PlaylistNode.ID { node.id }
    }
}

struct PlaylistRow: View, Equatable {   // internal：--perf-test 要量它的高亮判定成本
    nonisolated static func == (lhs: PlaylistRow, rhs: PlaylistRow) -> Bool {
        lhs.node == rhs.node
            && lhs.depth == rhs.depth
            && lhs.imageMode == rhs.imageMode
            && lhs.isCurrent == rhs.isCurrent
            && lhs.isMissing == rhs.isMissing
            && lhs.isExpanded == rhs.isExpanded
    }

    static func isCurrent(_ node: PlaylistNode, playingPath: String?) -> Bool {
        guard let playingPath, !node.resolvedIsFolder else { return false }
        return node.url.path == playingPath
    }

    static func isMissing(_ node: PlaylistNode, missingPaths: Set<String>) -> Bool {
        guard !node.resolvedIsFolder else { return false }
        return missingPaths.contains(node.url.path)
    }

    let node: PlaylistNode
    let depth: Int
    let imageMode: Bool
    var isCurrent: Bool = false
    var isMissing: Bool = false
    var isExpanded: Bool = false
    var onToggleExpand: () -> Void = {}
    var onToggleFavorite: ((PlaylistNode.ID) -> Void)?

    private var textColor: Color {
        if isCurrent && !node.resolvedIsFolder { return .accentColor }
        if isMissing { return .secondary }
        return .primary
    }

    var body: some View {
        HStack(spacing: 6) {
            if depth > 0 {
                Spacer().frame(width: CGFloat(depth) * 14)
            }
            if node.resolvedIsFolder {
                Button(action: onToggleExpand) {
                    Image(systemName: isExpanded ? "chevron.down" : "chevron.right")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 14)
                }
                .buttonStyle(.plain)
                .help(isExpanded ? "收起" : "展开")
            } else if depth > 0 {
                Spacer().frame(width: 14)
            }
            rowLabel
        }
        .listRowBackground(
            isCurrent && !node.resolvedIsFolder
                ? Color.accentColor.opacity(0.14)
                : Color.clear
        )
        .tag(node.id)
    }

    private var rowLabel: some View {
        HStack(spacing: 8) {
            if imageMode {
                ThumbnailView(url: node.url, isMissing: isMissing || node.resolvedIsFolder)
                    .frame(width: 64, height: 36)
                    .clipShape(RoundedRectangle(cornerRadius: 4))
            } else {
                Image(systemName: node.isFolder ? "folder" : "film")
                    .foregroundStyle(node.isFolder ? Color.accentColor : .secondary)
                    .frame(width: 16)
            }
            if isCurrent && !node.resolvedIsFolder {
                Image(systemName: "play.fill")
                    .font(.system(size: 8))
                    .foregroundStyle(Color.accentColor)
                    .frame(width: 10)
            }

            Text(node.name)
                .lineLimit(1)
                .truncationMode(.middle)
                .fontWeight(isCurrent && !node.resolvedIsFolder ? .semibold : .regular)
                .foregroundStyle(textColor)
                .strikethrough(isMissing, color: .secondary)

            Spacer(minLength: 4)

            if isMissing {
                Image(systemName: "exclamationmark.circle.fill")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Color(red: 1.0, green: 0.27, blue: 0.23))
                    .help("文件不在本机（可能已被移动或删除）")
            }

            if let onToggleFavorite {
                Button {
                    onToggleFavorite(node.id)
                } label: {
                    Image(systemName: node.isFavorite ? "star.fill" : "star")
                        .foregroundStyle(node.isFavorite ? Color.orange : Color.secondary)
                }
                .buttonStyle(.plain)
                .help(node.isFavorite ? "取消星标" : "加星标")
            }
        }
        .padding(.vertical, imageMode ? 3 : 0)
    }
}

/// 缩略图（异步生成 + 内存缓存），用于图文播放列表模式。
struct ThumbnailView: View {
    let url: URL
    var isMissing: Bool = false
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            Rectangle().fill(.quaternary)
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fill)
            } else {
                Image(systemName: "film")
                    .foregroundStyle(.tertiary)
            }
        }
        .task(id: isMissing ? nil : url) {
            guard !isMissing else { return }
            image = await ThumbnailCache.shared.thumbnail(for: url)
        }
    }
}

// MARK: - 关键帧面板

struct ChapterPanel: View {
    @EnvironmentObject private var core: PlayerCore

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            if core.chapterTimes.isEmpty {
                empty
            } else {
                list
            }
            Divider()
            footer
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("关键帧")
                    .font(.headline)
                Text("\(core.chapterTimes.count)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Spacer()
                Toggle(isOn: $core.loopChapters) {
                    Label("区间循环", systemImage: "repeat")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                }
                .toggleStyle(.switch)
                .controlSize(.mini)
            }
            Text("播放到想标记的位置按 +（⌘A），之后可用 ⌘N / ⌘P 快速跳转")
                .font(.caption2)
                .foregroundStyle(.tertiary)
        }
        .padding(10)
    }

    private var empty: some View {
        VStack(spacing: 8) {
            Spacer()
            Image(systemName: "bookmark")
                .font(.system(size: 28, weight: .thin))
                .foregroundStyle(.tertiary)
            Text("还没有关键帧")
                .font(.callout)
                .foregroundStyle(.secondary)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }

    private var list: some View {
        List {
            ForEach(Array(core.chapterTimes.enumerated()), id: \.offset) { index, time in
                HStack {
                    Text("#\(index + 1)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .frame(width: 28, alignment: .leading)
                    Button {
                        core.seek(toChapter: time)
                    } label: {
                        Text(core.format(Double(time)))
                            .font(.system(.body, design: .monospaced))
                    }
                    .buttonStyle(.link)
                    Spacer()
                    Button {
                        core.seek(toChapter: time)
                    } label: {
                        Image(systemName: "play.circle")
                    }
                    .buttonStyle(.borderless)
                }
                .contentShape(Rectangle())
            }
        }
        .listStyle(.inset)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            Button {
                core.addChapter()
            } label: {
                Label("添加", systemImage: "plus")
            }
            Button {
                core.deleteChapter()
            } label: {
                Label("删除", systemImage: "minus")
            }
            Spacer()
            Menu {
                Button("导出关键帧…") { core.exportChapters() }
                Button("导入关键帧…") { core.importChapters() }
                Divider()
                Button("清空全部", role: .destructive) { core.removeAllChapters() }
            } label: {
                Image(systemName: "ellipsis.circle")
            }
            .menuStyle(.borderlessButton)
            .frame(width: 30)
        }
        .controlSize(.small)
        .padding(8)
    }
}

/// 排序弹出面板：使用 SwiftUI Popover（mouse-up 触发 + 独立 NSPopover 窗口），避免 NSMenu 在列表刷新下闪开闪关。
private struct SortOrderPopoverContent: View {
    let currentOrder: PlaylistSortOrder
    let onSelect: (PlaylistSortOrder) -> Void

    @State private var hoveredOrder: PlaylistSortOrder?

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("文件夹内排序方式")
                .font(.caption)
                .foregroundStyle(.secondary)
                .padding(.horizontal, 8)
                .padding(.top, 4)
                .padding(.bottom, 2)

            ForEach(PlaylistSortOrder.allCases, id: \.self) { order in
                Button {
                    onSelect(order)
                } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "checkmark")
                            .font(.system(size: 10, weight: .semibold))
                            .frame(width: 12)
                            .opacity(order == currentOrder ? 1 : 0)
                        Text(order.displayName)
                            .font(.system(size: 12))
                        Spacer()
                    }
                    .padding(.horizontal, 8)
                    .padding(.vertical, 5)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(
                        RoundedRectangle(cornerRadius: 5, style: .continuous)
                            .fill(hoveredOrder == order ? Color.accentColor.opacity(0.15) : Color.clear)
                    )
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .onHover { hovering in
                    hoveredOrder = hovering ? order : (hoveredOrder == order ? nil : hoveredOrder)
                }
            }
        }
        .padding(6)
        .frame(width: 196)
    }
}
