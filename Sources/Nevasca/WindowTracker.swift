import AppKit
import CoreGraphics

/// Lê a posição das janelas visíveis via CGWindowList (bounds não exigem permissão de gravação de tela).
final class WindowTracker {
    private let ownPID = getpid()
    private let ignoredOwners: Set<String> = [
        "Window Server", "Dock", "Control Center", "Notification Center",
        "SystemUIServer", "WindowManager", "Spotlight", "screencaptureui",
    ]

    private let desktopIconLevel = Int(CGWindowLevelForKey(.desktopIconWindow))

    /// Janelas normais (layer 0) e widgets do desktop, da mais à frente para a mais atrás.
    func snapshot() -> [TrackedWindow] {
        // Sem .excludeDesktopElements: ele esconderia os widgets do desktop.
        guard let info = CGWindowListCopyWindowInfo(.optionOnScreenOnly,
                                                    kCGNullWindowID) as? [[String: Any]] else { return [] }
        var out: [TrackedWindow] = []
        out.reserveCapacity(info.count)
        for d in info {
            let layer = (d[kCGWindowLayer as String] as? NSNumber)?.intValue ?? -1
            let owner = d[kCGWindowOwnerName as String] as? String ?? ""
            // Widgets: janelas do Notification Center logo acima do nível dos ícones do desktop.
            let isWidget = owner == "Notification Center" && layer > desktopIconLevel && layer < 0
            guard layer == 0 || isWidget else { continue }
            if (d[kCGWindowOwnerPID as String] as? NSNumber)?.int32Value == ownPID { continue }
            if !isWidget && ignoredOwners.contains(owner) { continue }
            if let alpha = (d[kCGWindowAlpha as String] as? NSNumber)?.doubleValue, alpha < 0.05 { continue }
            guard let boundsDict = d[kCGWindowBounds as String] as? NSDictionary,
                  let rect = CGRect(dictionaryRepresentation: boundsDict as CFDictionary),
                  rect.width >= 80, rect.height >= 40,
                  let number = (d[kCGWindowNumber as String] as? NSNumber)?.intValue else { continue }
            // shortcut: a janela do widget tem ~8pt de margem transparente em volta do cartão; medido no macOS 27, reajustar se mudar.
            let frame = isWidget ? rect.insetBy(dx: 8, dy: 8) : rect
            out.append(TrackedWindow(id: number, frame: frame, isWidget: isWidget))
        }
        return out
    }

    /// A janela ainda existe (mesmo que minimizada ou em outro Space)?
    func exists(_ id: Int) -> Bool {
        guard let info = CGWindowListCopyWindowInfo(.optionIncludingWindow, CGWindowID(id)) as? [[String: Any]] else {
            return false
        }
        return !info.isEmpty
    }
}
