import SwiftUI

enum NotchMode: String, CaseIterable, Identifiable {
    case ai, clipboard, volume, sidecar, keyboardLock, battery, speed, tray

    var id: String { rawValue }

    var expandedSize: CGSize { [.ai, .clipboard, .tray].contains(self) ? sessionDetailNotchSize : openNotchSize }

    var label: String {
        switch self {
        case .ai:           return "Agents"
        case .clipboard:    return "Clipboard"
        case .volume:       return "Volume"
        case .sidecar:      return "Sidecar"
        case .keyboardLock: return "Keyboard"
        case .battery:      return "Battery"
        case .speed:        return "Network"
        case .tray:         return "Tray"
        }
    }

    static func order(from stored: String) -> [NotchMode] {
        let saved = stored.split(separator: ",").compactMap { NotchMode(rawValue: String($0)) }
        return saved + allCases.filter { !saved.contains($0) }
    }
}
