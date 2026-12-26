import Foundation

enum TextMetrics {
    /// 统计口径：
    /// 中文按字（每个 CJK 汉字计 1）、英文按词（连续字母/数字串计 1）、
    /// 标点/符号/空白不计入。
    /// 替代旧口径「所有非空白字符各计 1」——旧口径中文标点虚增字数、
    /// 英文按字母计数严重高估（"hello world" 计 10）
    static func wordCount(from text: String) -> Int {
        var count = 0
        var inWord = false
        for character in text {
            if let scalar = character.unicodeScalars.first, isCJKIdeograph(scalar) {
                count += 1
                inWord = false
            } else if character.isLetter || character.isNumber {
                // 西文（拉丁/假名/谚文等）连续字母数字串计 1 词
                if !inWord {
                    count += 1
                    inWord = true
                }
            } else {
                inWord = false
            }
        }
        return count
    }

    /// CJK 表意文字（汉字：基本区、扩展 A–F、兼容区；扩展 B 起在
    /// 辅助平面）与「〇」（U+3007，如「二〇二五」）；中文标点不在
    /// 这些区段，会落到「非字母数字」分支不计入
    private static func isCJKIdeograph(_ scalar: UnicodeScalar) -> Bool {
        switch scalar.value {
        case 0x3400...0x4DBF,   // CJK 扩展 A
             0x4E00...0x9FFF,   // CJK 统一表意文字
             0xF900...0xFAFF,   // CJK 兼容表意文字
             0x20000...0x2EBEF, // CJK 扩展 B–F（辅助平面）
             0x30000...0x3134F, // CJK 扩展 G+
             0x3007:            // 〇（ IDEOGRAPHIC NUMBER ZERO ）
            return true
        default:
            return false
        }
    }
}
