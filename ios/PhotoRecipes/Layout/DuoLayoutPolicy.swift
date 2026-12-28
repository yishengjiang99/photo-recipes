import CoreGraphics
import SwiftUI

/// Size-class layout for iPhone Duo. Regular iPhones stay on the stacked
/// compact-width camera. The inner display is regular width, so Camera,
/// Library, and Edit open a second pane. The outer display stays compact
/// width and uses the existing stacked chrome, with a little extra room
/// because that panel is wider and shorter than a regular iPhone.
///
/// Detection uses size class and the scene size, never a device name or
/// `userInterfaceIdiom`, matching Apple's iPhone Duo layout guidance.
enum DuoLayoutPolicy {
    /// Inner display (and any other regular-width iPhone scene) shows two panes.
    static func usesInnerSplit(horizontalSizeClass: UserInterfaceSizeClass?) -> Bool {
        horizontalSizeClass == .regular
    }

    /// Outer display is compact width, wider than a regular iPhone, and shorter.
    /// Regular iPhones are taller relative to their width, so they stay unchanged.
    static func usesOuterComfortLayout(horizontalSizeClass: UserInterfaceSizeClass?, size: CGSize) -> Bool {
        guard horizontalSizeClass != .regular else { return false }
        guard size.width >= 440, size.height > 0 else { return false }
        return size.height / size.width < 1.60
    }

    /// Preview column on the inner display. Leaves a usable inspector without
    /// crowding the shutter row. The fold, when present, sits near the split.
    static func previewColumnWidth(totalWidth: CGFloat) -> CGFloat {
        let inspector = inspectorColumnWidth(totalWidth: totalWidth)
        return max(320, totalWidth - inspector)
    }

    static func inspectorColumnWidth(totalWidth: CGFloat) -> CGFloat {
        min(360, max(280, totalWidth * 0.38))
    }

    /// Library list column on the inner display.
    static func libraryColumnWidth(totalWidth: CGFloat) -> CGFloat {
        min(380, max(300, totalWidth * 0.42))
    }

    /// Keep Photo/Video on the leading side of the shutter in every Duo pose.
    static let mediaModeSitsLeftOfShutter = FinderChromeLayout.mediaModeSitsLeftOfShutter
}
