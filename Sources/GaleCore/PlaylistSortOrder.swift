import Foundation

/// 播放列表排序方式。
///
/// 适用范围：
/// - 文件夹扫描、文件拖入、再拖入文件夹就地同步、切换排序时重排；
/// - 排序键预取一次（如文件创建/修改日期），comparator 内零系统调用。
public enum PlaylistSortOrder: String, Codable, CaseIterable, Sendable, Equatable {
    case nameAscending
    case nameDescending
    case createdDescending
    case createdAscending
    case modifiedDescending
    case modifiedAscending
    case manual

    public var displayName: String {
        switch self {
        case .nameAscending: "名称（A→Z）"
        case .nameDescending: "名称（Z→A）"
        case .createdDescending: "创建日期（新→旧）"
        case .createdAscending: "创建日期（旧→新）"
        case .modifiedDescending: "修改日期（新→旧）"
        case .modifiedAscending: "修改日期（旧→新）"
        case .manual: "保持拖入顺序"
        }
    }

    public var shortLabel: String {
        switch self {
        case .nameAscending: "名称 ↑"
        case .nameDescending: "名称 ↓"
        case .createdDescending: "创建 ↓"
        case .createdAscending: "创建 ↑"
        case .modifiedDescending: "修改 ↓"
        case .modifiedAscending: "修改 ↑"
        case .manual: "拖入序"
        }
    }

    /// 按指定规则对节点数组排序。
    ///
    /// - Parameters:
    ///   - nodes: 待排序节点
    ///   - order: 排序方式
    ///   - dateProvider: 可注入的日期读取钩子（便于单测确定性验证日期排序）
    public static func sort(
        _ nodes: [PlaylistNode],
        by order: PlaylistSortOrder,
        dateProvider: ((URL, URLResourceKey) -> Date?)? = nil
    ) -> [PlaylistNode] {
        guard nodes.count > 1, order != .manual else { return nodes }

        switch order {
        case .manual:
            return nodes
        case .nameAscending:
            return nodes.sorted { lhs, rhs in
                if lhs.name != rhs.name {
                    return Playlist.naturalCompare(lhs.name, rhs.name)
                }
                return lhs.url.path < rhs.url.path
            }
        case .nameDescending:
            return nodes.sorted { lhs, rhs in
                if lhs.name != rhs.name {
                    return Playlist.naturalCompare(rhs.name, lhs.name)
                }
                return lhs.url.path > rhs.url.path
            }
        case .createdDescending, .createdAscending, .modifiedDescending, .modifiedAscending:
            let key: URLResourceKey = switch order {
            case .createdDescending, .createdAscending: .creationDateKey
            case .modifiedDescending, .modifiedAscending: .contentModificationDateKey
            default: .creationDateKey
            }
            let ascending = (order == .createdAscending || order == .modifiedAscending)
            let provider = dateProvider ?? defaultDateProvider
            // 一次性批量预取每个节点的日期，避免 comparator 内重复系统调用
            var dates: [UUID: Date] = Dictionary(minimumCapacity: nodes.count)
            for node in nodes {
                dates[node.id] = provider(node.url, key) ?? .distantPast
            }
            return nodes.sorted { lhs, rhs in
                let d1 = dates[lhs.id] ?? .distantPast
                let d2 = dates[rhs.id] ?? .distantPast
                if d1 != d2 {
                    return ascending ? (d1 < d2) : (d1 > d2)
                }
                if lhs.name != rhs.name {
                    return Playlist.naturalCompare(lhs.name, rhs.name)
                }
                return lhs.url.path < rhs.url.path
            }
        }
    }

    private static func defaultDateProvider(_ url: URL, _ key: URLResourceKey) -> Date? {
        let values = try? url.resourceValues(forKeys: [key])
        switch key {
        case .creationDateKey:
            return values?.creationDate
        case .contentModificationDateKey:
            return values?.contentModificationDate
        default:
            return nil
        }
    }
}
