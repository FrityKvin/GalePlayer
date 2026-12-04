import XCTest
@testable import GaleCore

/// 排序方式与文件夹同步排序回归测试。
final class PlaylistSortOrderTests: XCTestCase {

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gale-sort-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeMedia(_ dir: URL, _ relativePath: String) throws -> URL {
        let url = dir.appendingPathComponent(relativePath)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("x".utf8).write(to: url)
        return url
    }

    func testNameAscendingSortsFlatSubfolderFilesByDisplayName() throws {
        let root = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: root) }

        try makeMedia(root, "002.mp4")
        try makeMedia(root, "Sub/001.mp4")
        try makeMedia(root, "010.mp4")

        let node = Playlist.folderNode(for: root, sortOrder: .nameAscending)
        let names = node.flattenedMedia.map(\.name)
        XCTAssertEqual(names, ["001.mp4", "002.mp4", "010.mp4"],
                       "子目录里的 001.mp4 必须按显示名排在 002.mp4 之前，不能掉到最下面")
    }

    func testDateSortOrdersByCreationAndModificationDate() throws {
        let a = PlaylistNode(name: "a.mp4", url: URL(fileURLWithPath: "/tmp/a.mp4"), isFolder: false)
        let b = PlaylistNode(name: "b.mp4", url: URL(fileURLWithPath: "/tmp/b.mp4"), isFolder: false)
        let c = PlaylistNode(name: "c.mp4", url: URL(fileURLWithPath: "/tmp/c.mp4"), isFolder: false)

        let t1 = Date(timeIntervalSince1970: 1000)
        let t2 = Date(timeIntervalSince1970: 2000)
        let t3 = Date(timeIntervalSince1970: 3000)

        let createdDates: [String: Date] = [
            "/tmp/a.mp4": t2,
            "/tmp/b.mp4": t3,
            "/tmp/c.mp4": t1,
        ]
        let modDates: [String: Date] = [
            "/tmp/a.mp4": t3,
            "/tmp/b.mp4": t1,
            "/tmp/c.mp4": t2,
        ]

        let provider: (URL, URLResourceKey) -> Date? = { url, key in
            if key == .creationDateKey { return createdDates[url.path] }
            if key == .contentModificationDateKey { return modDates[url.path] }
            return nil
        }

        XCTAssertEqual(
            PlaylistSortOrder.sort([a, b, c], by: .createdDescending, dateProvider: provider).map(\.name),
            ["b.mp4", "a.mp4", "c.mp4"]
        )
        XCTAssertEqual(
            PlaylistSortOrder.sort([a, b, c], by: .createdAscending, dateProvider: provider).map(\.name),
            ["c.mp4", "a.mp4", "b.mp4"]
        )
        XCTAssertEqual(
            PlaylistSortOrder.sort([a, b, c], by: .modifiedDescending, dateProvider: provider).map(\.name),
            ["a.mp4", "c.mp4", "b.mp4"]
        )
        XCTAssertEqual(
            PlaylistSortOrder.sort([a, b, c], by: .modifiedAscending, dateProvider: provider).map(\.name),
            ["b.mp4", "c.mp4", "a.mp4"]
        )
    }

    func testManualOrderPreservesDropSequence() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let u3 = try makeMedia(dir, "03.mp4")
        let u1 = try makeMedia(dir, "01.mp4")
        let u2 = try makeMedia(dir, "02.mp4")

        let playlist = Playlist(directory: dir.appendingPathComponent("store"))
        playlist.setSortOrder(.manual, resortExisting: false)
        playlist.add(files: [u3, u1, u2])

        XCTAssertEqual(playlist.items.map(\.name), ["03.mp4", "01.mp4", "02.mp4"])
    }

    func testReAddFolderSortsNewSubfolderFileInRightSpotAndKeepsStars() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        try makeMedia(dir, "002.mp4")
        try makeMedia(dir, "010.mp4")

        let playlist = Playlist(directory: dir.appendingPathComponent("store"))
        playlist.add(folder: dir)

        let firstID = playlist.orderedMedia.first { $0.name == "002.mp4" }!.id
        playlist.setFavorite([firstID], to: true)

        // 在子目录里新增 001.mp4 并再次拖入同一文件夹
        try makeMedia(dir, "NewSub/001.mp4")
        playlist.add(folder: dir)

        let media = playlist.orderedMedia
        XCTAssertEqual(media.map(\.name), ["001.mp4", "002.mp4", "010.mp4"])
        XCTAssertEqual(media.first { $0.name == "002.mp4" }?.id, firstID)
        XCTAssertEqual(media.first { $0.name == "002.mp4" }?.isFavorite, true)
    }

    func testReAddFolderCreatedDateDescendingRespectsDiskCreationOrder() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let fOld = try makeMedia(dir, "old.mp4")
        let fNew = try makeMedia(dir, "new.mp4")
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSince1970: 1_700_000_000)],
            ofItemAtPath: fOld.path
        )
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSince1970: 1_700_001_000)],
            ofItemAtPath: fNew.path
        )

        let playlist = Playlist(directory: dir.appendingPathComponent("store"))
        playlist.setSortOrder(.createdDescending)
        playlist.add(folder: dir)

        XCTAssertEqual(playlist.orderedMedia.map(\.name), ["new.mp4", "old.mp4"])

        // 再添加一个更新的文件并再次拖入同步
        let fNewest = try makeMedia(dir, "a_newest.mp4")
        try FileManager.default.setAttributes(
            [.creationDate: Date(timeIntervalSince1970: 1_700_002_000)],
            ofItemAtPath: fNewest.path
        )
        playlist.add(folder: dir)

        XCTAssertEqual(playlist.orderedMedia.map(\.name), ["a_newest.mp4", "new.mp4", "old.mp4"])
    }

    func testImportedFolderReAddMergesWithoutDuplicateToggle() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let f1 = try makeMedia(dir, "01.mp4")
        let importedFolder = PlaylistNode(
            name: dir.lastPathComponent,
            url: dir, // 未规范化的 /var/folders vs /private/var/folders 路径
            isFolder: true,
            children: [
                PlaylistNode(name: "01.mp4", url: f1, isFolder: false, isFavorite: true),
            ]
        )

        let playlist = Playlist(directory: dir.appendingPathComponent("store"))
        playlist.addNodes([importedFolder])

        try makeMedia(dir, "02.mp4")
        playlist.add(folder: dir)

        XCTAssertEqual(playlist.items.count, 1, "导入后再拖入同一目录不得产生第二个 toggle")
        XCTAssertEqual(playlist.orderedMedia.map(\.name), ["01.mp4", "02.mp4"])
        XCTAssertEqual(playlist.orderedMedia.first?.isFavorite, true)
    }

    func testSetSortOrderOnlySortsFolderChildrenAndPreservesFolderToggleOrder() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let dirZ = dir.appendingPathComponent("Z文件夹")
        let dirA = dir.appendingPathComponent("A文件夹")
        try makeMedia(dirZ, "02.mp4")
        try makeMedia(dirZ, "01.mp4")
        try makeMedia(dirA, "b.mp4")
        try makeMedia(dirA, "a.mp4")

        let playlist = Playlist(directory: dir.appendingPathComponent("store"))
        playlist.add(folder: dirZ)
        playlist.add(folder: dirA)
        // 手动排好顶层顺序为 [Z文件夹, A文件夹]
        XCTAssertEqual(playlist.items.map(\.name), ["Z文件夹", "A文件夹"])

        // 切换降序/升序：只重排文件夹内部影片，绝不改变顶层文件夹 Toggle 顺序
        playlist.setSortOrder(.nameDescending)
        XCTAssertEqual(playlist.items.map(\.name), ["Z文件夹", "A文件夹"], "切换排序不得打乱文件夹 Toggle 顺序")
        XCTAssertEqual(playlist.items[0].flattenedMedia.map(\.name), ["02.mp4", "01.mp4"])
        XCTAssertEqual(playlist.items[1].flattenedMedia.map(\.name), ["b.mp4", "a.mp4"])

        playlist.setSortOrder(.nameAscending)
        XCTAssertEqual(playlist.items.map(\.name), ["Z文件夹", "A文件夹"], "切回升序仍保持手动文件夹顺序")
        XCTAssertEqual(playlist.items[0].flattenedMedia.map(\.name), ["01.mp4", "02.mp4"])
        XCTAssertEqual(playlist.items[1].flattenedMedia.map(\.name), ["a.mp4", "b.mp4"])
    }

    func testMapVisibleMoveWithExpandedFolders() {
        // 可见行：F0(展开3项), F1(展开1项), F2(折叠) -> 索引 0, 4, 6 为顶层 Toggle
        let depths = [0, 1, 1, 1, 0, 1, 0]
        var tops = ["F0", "F1", "F2"]

        // 把 F1(visible=4) 拖到最前面(visible=0)
        let m1 = Playlist.mapVisibleMove(visibleDepths: depths, from: IndexSet(integer: 4), to: 0)
        XCTAssertEqual(m1.from, IndexSet(integer: 1))
        XCTAssertEqual(m1.to, 0)
        tops = Playlist.reordered(tops, from: m1.from, to: m1.to)
        XCTAssertEqual(tops, ["F1", "F0", "F2"])

        // 把 F0(visible=0) 拖到末尾(visible=7)
        let m2 = Playlist.mapVisibleMove(visibleDepths: depths, from: IndexSet(integer: 0), to: 7)
        XCTAssertEqual(m2.from, IndexSet(integer: 0))
        XCTAssertEqual(m2.to, 3)

        // 把 F2(visible=6) 拖到 F0 子项之间(visible=2) -> 插入到 F0 后、F1 前(top=1)
        let m3 = Playlist.mapVisibleMove(visibleDepths: depths, from: IndexSet(integer: 6), to: 2)
        XCTAssertEqual(m3.from, IndexSet(integer: 2))
        XCTAssertEqual(m3.to, 1)
    }
}
