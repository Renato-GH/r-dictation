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
        case .optionAny: return String(localized: "Option (Either Side)")
        case .leftOption: return String(localized: "Left Option")
        case .rightOption: return String(localized: "Right Option")
        case .controlAny: return String(localized: "Control (Either Side)")
        case .leftControl: return String(localized: "Left Control")
        case .rightControl: return String(localized: "Right Control")
        case .commandAny: return String(localized: "Command (Either Side)")
        case .leftCommand: return String(localized: "Left Command")
        case .rightCommand: return String(localized: "Right Command")
        case .shiftAny: return String(localized: "Shift (Either Side)")
        case .leftShift: return String(localized: "Left Shift")
        case .rightShift: return String(localized: "Right Shift")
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

