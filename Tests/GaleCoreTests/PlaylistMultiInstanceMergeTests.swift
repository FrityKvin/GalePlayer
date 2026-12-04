import XCTest
@testable import GaleCore

/// 多开实例 & 导入导出合并写测试（保护星标与关键帧不丢失）。
final class PlaylistMultiInstanceMergeTests: XCTestCase {

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gale-merge-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testOtherInstanceRecordRecentDoesNotOverwriteStars() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let media1 = dir.appendingPathComponent("a.mp4")
        let media2 = dir.appendingPathComponent("b.mp4")
        try Data("x".utf8).write(to: media1)
        try Data("x".utf8).write(to: media2)

        let storeDir = dir.appendingPathComponent("store")
        let a = Playlist(directory: storeDir)
        a.add(files: [media1, media2])
        a.flushSync()

        let b = Playlist(directory: storeDir)

        // 实例 A 给 media1 打星标
        let aTargetID = a.orderedMedia.first { $0.name == "a.mp4" }!.id
        a.setFavorite([aTargetID], to: true)
        a.flushSync()

        // 实例 B 内存里还没有这个星标，调用 recordRecent 写盘
        b.recordRecent(media2)
        b.flushSync()

        let reopened = Playlist(directory: storeDir)
        let restoredA = reopened.orderedMedia.first { $0.name == "a.mp4" }
        XCTAssertEqual(restoredA?.isFavorite, true, "B 写 recents 不得覆盖 A 刚打的星标")
        XCTAssertEqual(reopened.recents.first?.lastPathComponent, "b.mp4")
    }

    func testTwoInstancesStarringDifferentVideosBothSurvive() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let m1 = dir.appendingPathComponent("1.mp4")
        let m2 = dir.appendingPathComponent("2.mp4")
        try Data("x".utf8).write(to: m1)
        try Data("x".utf8).write(to: m2)

        let storeDir = dir.appendingPathComponent("store")
        let a = Playlist(directory: storeDir)
        a.add(files: [m1, m2])
        a.flushSync()

        let b = Playlist(directory: storeDir)

        let id1 = a.orderedMedia.first { $0.name == "1.mp4" }!.id
        let id2 = b.orderedMedia.first { $0.name == "2.mp4" }!.id

        a.setFavorite([id1], to: true)
        a.flushSync()

        b.setFavorite([id2], to: true)
        b.flushSync()

        let reopened = Playlist(directory: storeDir)
        XCTAssertEqual(reopened.orderedMedia.first { $0.name == "1.mp4" }?.isFavorite, true)
        XCTAssertEqual(reopened.orderedMedia.first { $0.name == "2.mp4" }?.isFavorite, true)
    }

    func testAddNodesMergesFavoritesInsteadOfDroppingOnDuplicates() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let file = dir.appendingPathComponent("clip.mp4")
        try Data("x".utf8).write(to: file)

        let playlist = Playlist(directory: dir.appendingPathComponent("store"))
        playlist.add(files: [file])
        XCTAssertEqual(playlist.orderedMedia.first?.isFavorite, false)

        // 导入同路径但带星标的节点 -> OR 合并保留星标
        let imported = PlaylistNode(name: "clip.mp4", url: file, isFolder: false, isFavorite: true)
        playlist.addNodes([imported])

        XCTAssertEqual(playlist.orderedMedia.count, 1)
        XCTAssertEqual(playlist.orderedMedia.first?.isFavorite, true, "导入带星标的同路径影片必须保留星标")
    }

    func testChapterStoreReloadsDiskChangesAndMergeBatchUnionsTimes() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let storeA = ChapterStore(directory: dir)
        let storeB = ChapterStore(directory: dir)

        storeA.update(ChapterBook(mediaKey: "k1", title: "v1", times: [10, 50]))

        // B 之前内存里没有 k1，读 book(for:) / allBooks() 应自动感知磁盘变化
        XCTAssertEqual(storeB.book(for: "k1")?.times, [10, 50])
        XCTAssertEqual(storeB.allBooks().count, 1)

        // B 导入关键帧 [20, 50, 90] 并集合并 -> 原有 10 不丢失
        storeB.mergeBatch([ChapterBook(mediaKey: "k1", title: "v1", times: [20, 50, 90])])

        let reopened = ChapterStore(directory: dir)
        XCTAssertEqual(reopened.book(for: "k1")?.times, [10, 20, 50, 90])
    }
}
