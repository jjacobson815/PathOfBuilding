.pragma library

// Compute viewport-clamped local coordinates (relative to `anchor`) and size
// for a dropdown QtQuick.Controls.Popup so it never overflows any edge of `win`.
//
// Always invoke imperatively when opening the popup (and on dynamic list/window
// size updates while open) instead of binding through `mapToItem()`, because
// `Item.mapToItem()` is not reactive to ancestor layout, scroll, or visibility
// changes in QML.
//
// Parameters:
//   anchor  : Item (the dropdown control; visual parent of the Popup)
//   win     : Window (anchor.Window.window)
//   wantW   : desired popup width
//   wantH   : desired popup height
//   opts    : optional {
//               rowHeight: number (> 0 snaps clamped height to whole rows),
//               chromeHeight: number (header + vertical padding outside rows),
//               gap: number (vertical gap between control and popup, default 0),
//               edge: number (minimum margin to window edges, default 2),
//               keepSide: bool (when true, keep preferFlipUp if still feasible),
//               preferFlipUp: bool (current flip state when keepSide is true)
//             }
//
// Returns { x, y, width, height, flipUp }.
function placeDropdown(anchor, win, wantW, wantH, opts) {
    var o = opts || {}
    var gap = o.gap !== undefined ? o.gap : 0
    var edge = o.edge !== undefined ? o.edge : 2
    var rowH = o.rowHeight || 0
    var chromeH = o.chromeHeight || 0
    var keepSide = !!o.keepSide
    var prevFlip = !!o.preferFlipUp

    var w = Math.max(0, wantW)
    var h = Math.max(0, wantH)

    if (!anchor || !win || win.width <= 0 || win.height <= 0 || !win.contentItem) {
        return {
            x: 0,
            y: (anchor ? anchor.height : 0) + gap,
            width: Math.round(w),
            height: Math.round(h),
            flipUp: false
        }
    }

    var origin = anchor.mapToItem(win.contentItem, 0, 0)
    var winW = win.width
    var winH = win.height
    var maxWinW = Math.max(0, winW - 2 * edge)
    var maxWinH = Math.max(0, winH - 2 * edge)

    // --- Horizontal placement ---
    var finalW = Math.min(w, maxWinW)
    var winX = origin.x
    if (winX + finalW > winW - edge) {
        // Right-align to the control when it fits, otherwise clamp to right edge.
        winX = Math.min(origin.x + anchor.width - finalW, winW - edge - finalW)
    }
    if (winX < edge) {
        winX = edge
    }

    // --- Vertical placement ---
    var spaceBelow = Math.max(0, winH - edge - (origin.y + anchor.height + gap))
    var spaceAbove = Math.max(0, origin.y - gap - edge)

    var flipUp = false
    if (keepSide) {
        var curAvail = prevFlip ? spaceAbove : spaceBelow
        var otherAvail = prevFlip ? spaceBelow : spaceAbove
        var minKeep = rowH > 0 ? (rowH + chromeH) : 24
        if (h <= curAvail || curAvail >= minKeep || curAvail >= otherAvail) {
            flipUp = prevFlip
        } else {
            flipUp = !prevFlip
        }
    } else if (h <= spaceBelow) {
        flipUp = false
    } else if (h <= spaceAbove) {
        flipUp = true
    } else {
        flipUp = spaceAbove > spaceBelow
    }

    var avail = flipUp ? spaceAbove : spaceBelow
    var finalH = Math.min(h, maxWinH)
    if (finalH > avail) {
        if (rowH > 0) {
            var maxRows = Math.floor((avail - chromeH) / rowH)
            if (maxRows >= 1) {
                finalH = Math.min(finalH, maxRows * rowH + chromeH)
            } else {
                finalH = Math.min(finalH, Math.max(0, avail))
            }
        } else {
            finalH = Math.min(finalH, Math.max(0, avail))
        }
    }

    // If the control itself is flush with or beyond the viewport edge, fall back
    // to clamping inside the viewport rather than collapsing to 0 height.
    if (finalH <= 0 && h > 0 && maxWinH > 0) {
        finalH = Math.min(h, maxWinH)
    }

    var winY = flipUp ? (origin.y - gap - finalH) : (origin.y + anchor.height + gap)
    if (winY + finalH > winH - edge) {
        winY = winH - edge - finalH
    }
    if (winY < edge) {
        winY = edge
    }

    return {
        x: Math.round(winX - origin.x),
        y: Math.round(winY - origin.y),
        width: Math.round(finalW),
        height: Math.round(finalH),
        flipUp: flipUp
    }
}
