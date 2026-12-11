import Foundation

enum TextSafety {
    static func clean(_ text: String) -> String {
        String(text.unicodeScalars.filter { scalar in
            switch scalar.value {
            case 0x09, 0x0A: true
            case 0x00...0x1F, 0x7F...0x9F, 0x00AD, 0x061C, 0x180E, 0x200B, 0x200E...0x200F,
                 0x202A...0x202E, 0x2060...0x206F, 0xFEFF, 0xFFF9...0xFFFB:
                false
            default: true
            }
        })
    }
}

extension TDObject {
    var plainText: String {
        let text = string("text")
        let entities = objects("entities")
        let customEmoji = entities.filter { $0.object("type").type == "textEntityTypeCustomEmoji" }
        guard !customEmoji.isEmpty else { return TextSafety.clean(text) }
        let source = text as NSString
        let result = NSMutableString(string: text)
        var previousOffset = source.length
        for entity in customEmoji.sorted(by: { $0.int("offset") > $1.int("offset") }) {
            guard let offset = Int(exactly: entity.int("offset")), let length = Int(exactly: entity.int("length")),
                  offset >= 0, length > 0, offset <= previousOffset, length <= previousOffset - offset else { continue }
            let range = NSRange(location: offset, length: length)
            guard Range(range, in: text) != nil else { continue }
            result.replaceCharacters(in: range, with: "")
            previousOffset = offset
        }
        return TextSafety.clean(result as String)
    }
}
