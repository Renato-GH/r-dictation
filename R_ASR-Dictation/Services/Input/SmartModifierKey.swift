import AppKit

enum SmartModifierKey: String, CaseIterable, Identifiable {
    case optionAny
    case leftOption
    case rightOption
    case controlAny
    case leftControl
    case rightControl
    case commandAny
    case leftCommand
    case rightCommand
    case shiftAny
    case leftShift
    case rightShift

    var id: String { rawValue }

    var title: String {
        switch self {
        case .optionAny: return "Option（左右）"
        case .leftOption: return "左 Option"
        case .rightOption: return "右 Option"
        case .controlAny: return "Control（左右）"
        case .leftControl: return "左 Control"
        case .rightControl: return "右 Control"
        case .commandAny: return "Command（左右）"
        case .leftCommand: return "左 Command"
        case .rightCommand: return "右 Command"
        case .shiftAny: return "Shift（左右）"
        case .leftShift: return "左 Shift"
        case .rightShift: return "右 Shift"
        }
    }

    var modifierFlag: NSEvent.ModifierFlags {
        switch self {
        case .optionAny, .leftOption, .rightOption:
            return .option
        case .controlAny, .leftControl, .rightControl:
            return .control
        case .commandAny, .leftCommand, .rightCommand:
            return .command
        case .shiftAny, .leftShift, .rightShift:
            return .shift
        }
    }

    var keyCodes: Set<UInt16> {
        switch self {
        case .optionAny:
            return [58, 61]
        case .leftOption:
            return [58]
        case .rightOption:
            return [61]
        case .controlAny:
            return [59, 62]
        case .leftControl:
            return [59]
        case .rightControl:
            return [62]
        case .commandAny:
            return [55, 54]
        case .leftCommand:
            return [55]
        case .rightCommand:
            return [54]
        case .shiftAny:
            return [56, 60]
        case .leftShift:
            return [56]
        case .rightShift:
            return [60]
        }
    }
}

