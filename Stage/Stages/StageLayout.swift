import UIKit

/// Stage geometry, ported from Dynamic Stage (DSStageLayout.m and DSConstants.h).
enum StageLayout {
    static let stageInset: CGFloat = 10              // kDSStageInset
    static let keyboardPresentHeight: CGFloat = 60   // kDSKeyboardPresentHeight
    static let offscreenCardGap: CGFloat = 12        // kDSOffscreenCardGap
    static let keyboardGap: CGFloat = 10
    static let dividerHeight: CGFloat = 16
    static let displayCornerRadius: CGFloat = 55     // kDSFallbackDisplayCornerRadius
    static var cardRadius: CGFloat { displayCornerRadius - stageInset } // concentric with the display
    static let chipSize: CGFloat = 54
    static let minimumTypingHeight: CGFloat = 180
    static let triggerWidth: CGFloat = 112           // kDSTriggerWidth
    static let triggerHeight: CGFloat = 28           // kDSTriggerHeight
    static let peekWidth: CGFloat = 160              // kDSPeekWidth
    static let peekHeight: CGFloat = 135             // kDSPeekHeight
    static let peekCornerRadius: CGFloat = 26        // kDSPeekCornerRadius
    static let springDamping: CGFloat = 0.82         // kDSSpringDamping

    static func statusBarClearance(_ screen: CGRect) -> CGFloat {
        let height = screen.height, width = screen.width
        if height >= 920 && width >= 420 { return 59 }
        if height >= 850 && width >= 392 { return 59 }
        if height >= 800 { return 47 }
        return 20
    }

    static func homeIndicatorClearance(_ screen: CGRect) -> CGFloat {
        screen.height >= 800 ? 34 : 0
    }

    /// DSStageRestingFrame: one card on its own floats in its half (split line at kDSSplitRatio 0.5).
    static func restingFrame(_ screen: CGRect, slot: StageSlot, topInset: CGFloat) -> CGRect {
        let split = floor(screen.height * 0.5)
        let width = screen.width - stageInset * 2
        if slot == .bottom {
            let y = split + stageInset
            return CGRect(x: stageInset, y: y, width: width, height: screen.height - y - stageInset)
        }
        return CGRect(x: stageInset, y: topInset, width: width, height: split - stageInset - topInset)
    }

    /// Split screen: top card, resize bar, bottom card. ratio is the top card's share.
    static func splitFrames(_ screen: CGRect, ratio: CGFloat, topInset: CGFloat) -> (top: CGRect, divider: CGRect, bottom: CGRect) {
        let width = screen.width - stageInset * 2
        let usable = screen.height - topInset - stageInset - dividerHeight
        let topHeight = floor(usable * ratio)
        let top = CGRect(x: stageInset, y: topInset, width: width, height: topHeight)
        let divider = CGRect(x: stageInset, y: top.maxY, width: width, height: dividerHeight)
        let bottom = CGRect(x: stageInset, y: divider.maxY, width: width, height: usable - topHeight)
        return (top, divider, bottom)
    }

    /// DSStageTypingFrame: the card being typed in sits just above the keyboard.
    /// A card that's already clear of the keyboard stays put.
    static func typingFrame(card: CGRect, screen: CGRect, keyboardHeight: CGFloat, headroom: CGFloat) -> CGRect {
        guard keyboardHeight >= keyboardPresentHeight else { return card }
        let keyboardTop = screen.height - keyboardHeight
        if card.maxY <= keyboardTop - keyboardGap { return card }
        var frame = card
        frame.origin.y = keyboardTop - keyboardGap - frame.height
        if frame.minY < headroom {
            frame.origin.y = headroom
            frame.size.height = max(keyboardTop - keyboardGap - headroom, minimumTypingHeight)
        }
        return frame
    }

    /// Every card that isn't being typed in slides off the side.
    static func offscreenFrame(resting: CGRect, screen: CGRect, toLeading: Bool) -> CGRect {
        var frame = resting
        frame.origin.x = toLeading ? -(resting.width + offscreenCardGap) : screen.width + offscreenCardGap
        return frame
    }
}
