import XCTest
@testable import GaleCore

/// 一键清理失效影片（含空文件夹自动清除）单测。
final class MissingFilesCleanupTests: XCTestCase {

    private func makeTempDirectory() throws -> URL {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("gale-cleanup-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    func testRemoveMissingRemovesDeadFilesAndEmptyFoldersWhileKeepingFavorites() throws {
        let dir = try makeTempDirectory()
        defer { try? FileManager.default.removeItem(at: dir) }

        let okFile = dir.appendingPathComponent("ok.mp4")
        let deadInFolderA = dir.appendingPathComponent("deadA.mp4")
        let deadLoose = dir.appendingPathComponent("deadLoose.mp4")
        let deadOnlyFolderFile = dir.appendingPathComponent("deadOnly.mp4")

        try Data("x".utf8).write(to: okFile)
        // 只构造节点，不把 dead* 写入磁盘
        let okNode = PlaylistNode(name: "ok.mp4", url: Playlist.canonical(okFile), isFolder: false, isFavorite: true)
        let deadANode = PlaylistNode(name: "deadA.mp4", url: Playlist.canonical(deadInFolderA), isFolder: false)
        let deadLooseNode = PlaylistNode(name: "deadLoose.mp4", url: Playlist.canonical(deadLoose), isFolder: false)
        let deadOnlyNode = PlaylistNode(name: "deadOnly.mp4", url: Playlist.canonical(deadOnlyFolderFile), isFolder: false)

        let folderMixed = PlaylistNode(
            name: "Mixed",
            url: Playlist.canonical(dir.appendingPathComponent("Mixed")),
            isFolder: true,
            children: [okNode, deadANode]
        )
        let folderAllDead = PlaylistNode(
            name: "AllDead",
            url: Playlist.canonical(dir.appendingPathComponent("AllDead")),
            isFolder: true,
            children: [deadOnlyNode]
        )

        let playlist = Playlist(directory: dir.appendingPathComponent("store"))
        playlist.add(nodes: [folderMixed, folderAllDead, deadLooseNode], clearExisting: true)

        let missingSet: Set<String> = [
            deadANode.url.path,
            deadLooseNode.url.path,
            deadOnlyNode.url.path,
        ]

        let result = playlist.removeMissing(paths: missingSet, pruneEmptyFolders: true)
        XCTAssertEqual(result.removedMediaCount, 3)
        XCTAssertEqual(result.removedFolderCount, 1)
        XCTAssertTrue(result.removedIDs.contains(folderAllDead.id))
        XCTAssertTrue(result.removedIDs.contains(deadANode.id))
        XCTAssertTrue(result.removedIDs.contains(deadLooseNode.id))

        XCTAssertEqual(playlist.items.count, 1, "只剩 Mixed 文件夹")
        XCTAssertEqual(playlist.items[0].id, folderMixed.id)
        XCTAssertEqual(playlist.orderedMedia.map(\.name), ["ok.mp4"])
        XCTAssertEqual(playlist.orderedMedia.first?.isFavorite, true, "有效影片的星标必须保留")
    }
}
