import AppKit

/// 跟随 NSTextStorage 的实际字符编辑移动。范围内部被编辑、跨编辑器或不连续时永久失效。
@MainActor
final class SessionEditorRange {
    private weak var editor: AutoScrollingTextEditor.Coordinator?
    private var range: NSRange?
    private var invalid = false

    func include(_ addition: NSRange, in coordinator: AutoScrollingTextEditor.Coordinator) {
        guard !invalid, addition.length > 0 else { return }
        if let range {
            guard editor === coordinator, NSMaxRange(range) == addition.location else {
                invalid = true
                return
            }
            self.range = NSUnionRange(range, addition)
        } else {
            editor = coordinator
            range = addition
            coordinator.trackedRanges.add(self)
        }
    }

    func didEdit(previous: NSRange, delta: Int) {
        guard !invalid, var range else { return }
        if NSMaxRange(previous) <= range.location {
            range.location += delta
            self.range = range
        } else if previous.location < NSMaxRange(range) {
            invalid = true
        }
    }

    func replace(_ expected: String, with replacement: String) -> Bool {
        guard !invalid, let range, let editor, let view = editor.textView,
              view.isEditable, !view.hasMarkedText(), NSMaxRange(range) <= view.string.utf16.count,
              (view.string as NSString).substring(with: range) == expected,
              view.shouldChangeText(in: range, replacementString: replacement) else { return false }
        view.breakUndoCoalescing()
        view.replaceCharacters(in: range, with: replacement)
        view.didChangeText()
        let updated = NSRange(location: range.location, length: replacement.utf16.count)
        self.range = updated
        invalid = false
        view.setSelectedRange(NSRange(location: NSMaxRange(updated), length: 0))
        editor.syncTextFromView()
        editor.syncSelectionFromView()
        view.breakUndoCoalescing()
        return true
    }
}
