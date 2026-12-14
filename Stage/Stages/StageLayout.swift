import UIKit

/// Stage geometry, ported from Dynamic Stage (DSStageLayout.m and DSConstants.h).
/// Pure numbers: no UIKit state lives here.
enum StageLayout {
    static let stageInset: CGFloat = 10             // kDSStageInset
    static let stackSlotGap: CGFloat = 6            // kDSStackSlotGap
    static let keyboardPresentHeight: CGFloat = 60  // kDSKeyboardPresentHeight
    static let offscreenCardGap: CGFloat = 12       // kDSOffscreenCardGap
    static let keyboardGap: CGFloat = 6
    static let shellBarHeight: CGFloat = 34
    static let cardRadius: CGFloat = 22
    static let chipSize: CGFloat = 58
    static let minimumTypingHeight: CGFloat = 180

    /// DSStageStatusBarClearance
    static func statusBarClearance(_ screen: CGRect) -> CGFloat {
        let height = screen.height, width = screen.width
        if height >= 920 && width >= 420 { return 59 }
        if height >= 850 && width >= 392 { return 59 }
        if height >= 800 { return 47 }
        return 20
    }

    /// DSStageHomeIndicatorClearance
    static func homeIndicatorClearance(_ screen: CGRect) -> CGFloat {
        screen.height >= 800 ? 34 : 0
    }

    /// DSStageStackHalfScreenFrame: two stages as equal halves. Slot 1 = top, slot 0 = bottom.
    static func stackHalfScreenFrame(_ screen: CGRect, slot: Int, gap: CGFloat, inset: CGFloat, topInset: CGFloat, bottomInset: CGFloat) -> CGRect {
        let innerWidth = screen.width - inset * 2
        let usable = screen.height - topInset - bottomInset - gap
        let slotHeight = floor(usable * 0.5)
        if slot == 1 { return CGRect(x: inset, y: topInset, width: innerWidth, height: slotHeight) }
        return CGRect(x: inset, y: topInset + slotHeight + gap, width: innerWidth, height: slotHeight)
    }

    /// One stage on screen: everything between the status bar and the home indicator.
    static func singleFrame(_ screen: CGRect, topInset: CGFloat, bottomInset: CGFloat) -> CGRect {
        CGRect(x: stageInset, y: topInset, width: screen.width - stageInset * 2, height: screen.height - topInset - bottomInset)
    }

    /// DSStageTypingFrame, reworked for stacked stages: the stage being typed in
    /// sits directly above the keyboard and never rises past the status bar.
    static func typingFrame(resting: CGRect, screen: CGRect, keyboardHeight: CGFloat, headroom: CGFloat) -> CGRect {
        guard keyboardHeight >= keyboardPresentHeight else { return resting }
        let keyboardTop = screen.height - keyboardHeight
        var frame = resting
        frame.size.height = max(resting.height, minimumTypingHeight + shellBarHeight)
        frame.origin.y = keyboardTop - keyboardGap - frame.height
        if frame.minY < headroom {
            frame.origin.y = headroom
            frame.size.height = max(keyboardTop - keyboardGap - headroom, minimumTypingHeight)
        }
        return frame
    }

    /// Every stage that isn't being typed in slides off the side of the screen.
    static func offscreenFrame(resting: CGRect, screen: CGRect, toLeading: Bool) -> CGRect {
        var frame = resting
        frame.origin.x = toLeading ? -(resting.width + offscreenCardGap) : screen.width + offscreenCardGap
        return frame
    }
}
