import Cocoa
import ApplicationServices

/// Text around the caret in the frontmost app, read through Accessibility (same approach as DScribe).
/// Sent to the phone on `ctxreq` so phone dictation can continue the text and edit a selection.
enum FocusContext {
    static let maxBefore = 600, maxAfter = 300, maxSelected = 4000

    private static func attr(_ el: AXUIElement, _ name: String) -> CFTypeRef? {
        var v: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &v) == .success else { return nil }
        return v
    }

    /// The `ctx` reply fields. Empty strings when unknown; nothing is read from password fields.
    static func capture() -> [String: Any] {
        var out: [String: Any] = ["app": NSWorkspace.shared.frontmostApplication?.localizedName ?? "",
                                  "before": "", "sel": "", "after": ""]
        let sys = AXUIElementCreateSystemWide()
        AXUIElementSetMessagingTimeout(sys, 0.25)   // a hung app must not stall the server (main queue)
        guard let f = attr(sys, kAXFocusedUIElementAttribute as String),
              CFGetTypeID(f) == AXUIElementGetTypeID() else { return out }
        let el = f as! AXUIElement
        AXUIElementSetMessagingTimeout(el, 0.25)
        if let sub = attr(el, kAXSubroleAttribute as String) as? String, sub == (kAXSecureTextFieldSubrole as String) { out["secure"] = true; return out }
        if let role = attr(el, kAXRoleAttribute as String) as? String, role == "AXSecureTextField" { out["secure"] = true; return out }

        var before = "", selected = "", after = ""
        let text = attr(el, kAXValueAttribute as String) as? String
        var range = CFRange(location: kCFNotFound, length: 0)
        var hasRange = false
        if let rv = attr(el, kAXSelectedTextRangeAttribute as String), CFGetTypeID(rv) == AXValueGetTypeID(),
           AXValueGetValue(rv as! AXValue, .cfRange, &range), range.location != kCFNotFound, range.location >= 0 { hasRange = true }
        if let text, hasRange {   // ranges are UTF-16 offsets
            let ns = text as NSString
            let loc = min(max(range.location, 0), ns.length)
            let len = min(max(range.length, 0), ns.length - loc)
            before = ns.substring(to: loc)
            selected = ns.substring(with: NSRange(location: loc, length: len))
            after = ns.substring(from: loc + len)
        } else {
            selected = attr(el, kAXSelectedTextAttribute as String) as? String ?? ""
        }
        // Keep the parts nearest the cursor.
        if before.count > maxBefore { before = String(before.suffix(maxBefore)) }
        if after.count > maxAfter { after = String(after.prefix(maxAfter)) }
        if selected.count > maxSelected { selected = String(selected.prefix(maxSelected)) }
        out["before"] = before; out["sel"] = selected; out["after"] = after
        return out
    }
}
