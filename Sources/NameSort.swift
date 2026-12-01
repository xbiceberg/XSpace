import Foundation

/// 文件名排序规则：特殊字符 → 数字 → 英文字母 → 中文（及其他文字）。
///
/// 例：`!.jpg` < `8.exe` < `a.txt` < `d.txt` < `暗和。apk` < `林啊.pdf`
/// 同一类字符内部：数字按数值比较（2 < 10），字母忽略大小写，中文按拼音。
enum NameSort {

    /// 分类权重
    private enum Rank: Int, Comparable {
        case symbol = 0
        case digit = 1
        case latin = 2
        case other = 3

        static func < (lhs: Rank, rhs: Rank) -> Bool { lhs.rawValue < rhs.rawValue }
    }

    private struct Chunk {
        let rank: Rank
        let text: String
    }

    private static let chineseLocale = Locale(identifier: "zh_Hans_CN")

    private static func rank(of ch: Character) -> Rank {
        guard let scalar = ch.unicodeScalars.first else { return .symbol }
        if CharacterSet.decimalDigits.contains(scalar) { return .digit }
        if scalar.properties.isAlphabetic {
            // 基本拉丁、拉丁扩展（含重音字母）都算英文字母
            return scalar.value < 0x0250 ? .latin : .other
        }
        return .symbol
    }

    private static func chunks(_ name: String) -> [Chunk] {
        var result: [Chunk] = []
        var current = ""
        var currentRank: Rank?
        for ch in name {
            let r = rank(of: ch)
            if let cr = currentRank, cr == r {
                current.append(ch)
            } else {
                if let cr = currentRank, !current.isEmpty {
                    result.append(Chunk(rank: cr, text: current))
                }
                current = String(ch)
                currentRank = r
            }
        }
        if let cr = currentRank, !current.isEmpty {
            result.append(Chunk(rank: cr, text: current))
        }
        return result
    }

    /// 纯数字段按数值大小比较，避免 "10" 排在 "2" 前面
    private static func compareDigits(_ a: String, _ b: String) -> ComparisonResult {
        let trimmedA = a.drop(while: { $0 == "0" })
        let trimmedB = b.drop(while: { $0 == "0" })
        if trimmedA.count != trimmedB.count {
            return trimmedA.count < trimmedB.count ? .orderedAscending : .orderedDescending
        }
        if trimmedA == trimmedB { return .orderedSame }
        return trimmedA < trimmedB ? .orderedAscending : .orderedDescending
    }

    private static func compareChunk(_ a: Chunk, _ b: Chunk) -> ComparisonResult {
        switch a.rank {
        case .digit:
            return compareDigits(a.text, b.text)
        case .other:
            // 中文按拼音排序，混合文字交给 ICU 排序
            return a.text.compare(b.text, options: [.caseInsensitive], range: nil, locale: chineseLocale)
        default:
            return a.text.compare(b.text, options: [.caseInsensitive], range: nil, locale: nil)
        }
    }

    /// 升序判断。返回值严格弱序，可用于 sort 与降序反转。
    static func less(_ a: String, _ b: String) -> Bool {
        let left = chunks(a)
        let right = chunks(b)
        var index = 0
        while index < left.count && index < right.count {
            let l = left[index]
            let r = right[index]
            if l.rank != r.rank { return l.rank < r.rank }
            let order = compareChunk(l, r)
            if order != .orderedSame { return order == .orderedAscending }
            index += 1
        }
        if left.count != right.count { return left.count < right.count }
        // 仅在大小写、前导零等细节上不同，用二进制比较兜底，保证顺序稳定
        return a < b
    }
}
