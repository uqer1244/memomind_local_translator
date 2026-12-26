import Foundation

enum HangulJamoUtils {
    static func compose(cho: UInt32, jung: UInt32, jong: UInt32 = 0) -> Character {
        let code = 0xAC00 + (cho * 21 + jung) * 28 + jong
        return Character(UnicodeScalar(code)!)
    }

    @discardableResult
    static func attachBatchim(_ s: inout String, jong: UInt32) -> Bool {
        guard let last = s.unicodeScalars.last else { return false }
        let code = last.value
        guard code >= 0xAC00 && code <= 0xD7A3 else { return false }
        guard (code - 0xAC00) % 28 == 0 else { return false }
        guard let combined = UnicodeScalar(code + jong) else { return false }
        s.removeLast()
        s.unicodeScalars.append(combined)
        return true
    }
}
