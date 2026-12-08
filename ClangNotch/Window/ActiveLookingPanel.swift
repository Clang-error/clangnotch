import AppKit

/// Liquid Glass only draws its clear look in a window that appears key and active; elsewhere
/// every variant is the same flat frost. This answers the appearance checks (two of them private
/// AppKit selectors) without ever becoming key. If AppKit renames them the glass turns frosted.
class ActiveLookingPanel: NSPanel {
    @objc(_hasActiveAppearance) private func hasActiveAppearancePrivate() -> Bool { true }
    @objc(_hasKeyAppearance) private func hasKeyAppearancePrivate() -> Bool { true }
    @objc(hasKeyAppearance) private func appearsKey() -> Bool { true }
}
