import Foundation

/// 单个视频的关键帧集合。
///
/// 关键帧集合模型。
public struct ChapterBook: Codable, Equatable, Sendable {
    /// 视频的稳定标识（本地文件 → 路径+大小+修改时间的摘要）
    public var mediaKey: String
    /// 标题（用于导出/导入时辨认）
    public var title: String
    /// 关键帧时间点，单位秒，整数，始终升序
    public private(set) var times: [Int]

    public init(mediaKey: String, title: String = "", times: [Int] = []) {
        self.mediaKey = mediaKey
        self.title = title
        self.times = times.sorted()
    }

    public var isEmpty: Bool { times.isEmpty }
    public var count: Int { times.count }

    // MARK: - 核心算法

    /// 添加关键帧。
    /// `t = floor(当前时间)`；已存在相同时间点则忽略；否则插入并升序排序。
    /// - Returns: 实际写入的时间点；重复时返回 nil。
    @discardableResult
    public mutating func add(at seconds: Double) -> Int? {
        guard seconds.isFinite, seconds >= 0 else { return nil }
        let t = Int(floor(seconds))
        guard !times.contains(t) else { return nil }
        times.append(t)
        times.sort()
        return t
    }

    /// 删除关键帧。
    /// 删除「当前时间之前最近的一个」（即最后一个严格小于当前时间的），
    /// 并返回它的时间点（供上层跳转定位）。
    @discardableResult
    public mutating func removeNearest(before seconds: Double) -> Int? {
        guard seconds.isFinite else { return nil }
        let t = Int(floor(seconds))
        var index = -1
        for (i, time) in times.enumerated() {
            if time >= t { break }
            index = i
        }
        guard index >= 0 else { return nil }
        let removed = times[index]
        times.remove(at: index)
        return removed
    }

    /// 下一个关键帧：第一个严格大于当前时间的。
    public func next(after seconds: Double) -> Int? {
        times.first { Double($0) > seconds }
    }

    /// 上一个关键帧：逆序找第一个满足 `time + 1 < 当前时间` 的
    /// （1 秒保护窗口，避免刚跳到某关键帧后按上一个又回到当前点）。
    public func previous(before seconds: Double) -> Int? {
        for time in times.reversed() where Double(time) + 1 < seconds {
            return time
        }
        return nil
    }

    /// A-B 循环区间：返回当前所处的 `[起点, 终点)` 区间。
    /// 播放跨过终点时回到起点。
    public func loopRange(at seconds: Double) -> ClosedRange<Double>? {
        guard times.count >= 2 else { return nil }
        var start: Int?
        for time in times where Double(time) <= seconds {
            start = time
        }
        guard let start, let idx = times.firstIndex(of: start), idx + 1 < times.count else {
            return nil
        }
        return Double(start)...Double(times[idx + 1])
    }

    public mutating func removeAll() {
        times.removeAll()
    }

    // MARK: - 导入 / 导出

    /// 导出为可交换的 JSON 文件内容。
    public func exportData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return try encoder.encode(self)
    }

    /// 从导出文件恢复。校验：文件损坏抛出 `.invalid`；内容为空抛出 `.empty`。
    public static func importBook(from data: Data, mediaKey: String) throws -> ChapterBook {
        guard let decoded = try? JSONDecoder().decode(ChapterBook.self, from: data) else {
            throw ChapterImportError.invalid
        }
        guard !decoded.times.isEmpty else {
            throw ChapterImportError.empty
        }
        var book = decoded
        book.mediaKey = mediaKey
        book.times = decoded.times.sorted()
        return book
    }
}

public enum ChapterImportError: Error, LocalizedError {
    case invalid
    case empty

    public var errorDescription: String? {
        switch self {
        case .invalid: "关键帧文件已损坏，无法读取"
        case .empty: "关键帧文件是空的"
        }
    }
}
