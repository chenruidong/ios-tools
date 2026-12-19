import Foundation

enum JiaobeiOutcome: String, Equatable {
    case sheng = "聖筊"
    case xiao = "笑筊"
    case nu = "怒筊"

    static func outcome(leftUp: Bool, rightUp: Bool) -> JiaobeiOutcome {
        if leftUp != rightUp {
            return .sheng
        }
        return leftUp ? .xiao : .nu
    }

    var note: String {
        switch self {
        case .sheng:
            return "兩個筊杯朝向不同"
        case .xiao, .nu:
            return "兩個筊杯朝向相同"
        }
    }
}

struct TossPair: Equatable {
    let leftUp: Bool
    let rightUp: Bool

    var outcome: JiaobeiOutcome {
        JiaobeiOutcome.outcome(leftUp: leftUp, rightUp: rightUp)
    }

    var leftAssetName: String {
        leftUp ? "lu" : "ld"
    }

    var rightAssetName: String {
        rightUp ? "ru" : "rd"
    }

    var leftAccessibilityLabel: String {
        "左筊杯：\(leftUp ? "朝上" : "朝下")"
    }

    var rightAccessibilityLabel: String {
        "右筊杯：\(rightUp ? "朝上" : "朝下")"
    }
}

enum TossPhase: Equatable {
    case idle
    case shaking
    case airborne
    case landing
}
