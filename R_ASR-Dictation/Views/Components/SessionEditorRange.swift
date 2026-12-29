import AppKit

/// 一次「即用」听写在编辑器里的位置。开始听写时按光标定位，之后各段都接在本次文字末尾，
/// 不随光标移动；跟随 NSTextStorage 的实际字符编辑平移。本次文字被改动后仍继续跟踪位置，但不再允许替换。
@MainActor
final class SessionEditorRange {
    enum Failure: String, Error {
        case edited, composing, editorClosed, mismatch
    }

    private weak var editor: AutoScrollingTextEditor.Coordinator?
    private var range: NSRange?
    private var isEdited = false
    /// 首次失效时的编辑位置，只含数字，供日志判断是用户改动还是程序改动
    private(set) var editDetail = ""

    func begin(at location: Int, in coordinator: AutoScrollingTextEditor.Coordinator) {
        editor = coordinator
        range = NSRange(location: location, length: 0)
        coordinator.trackedRanges.add(self)
    }

    /// 下一段文字的插入位置；尚未定位或已换编辑器（窗口关闭后重开）时为 nil
    func insertionLocation(in coordinator: AutoScrollingTextEditor.Coordinator) -> Int? {
        guard editor === coordinator, let range else { return nil }
        return NSMaxRange(range)
    }

    func include(_ addition: NSRange, in coordinator: AutoScrollingTextEditor.Coordinator) {
        guard addition.length > 0 else { return }
        if editor !== coordinator {
            // 已有文字留在旧编辑器：保持旧绑定，收尾时按窗口关闭处理
            guard (range?.length ?? 0) == 0 else { return }
            begin(at: addition.location, in: coordinator)
        }
        guard let range else { return }
        if NSMaxRange(range) != addition.location {
            markEdited("段落不连续：本次 \(range)，新段 \(addition)")
        }
        self.range = NSUnionRange(range, addition)
    }

    func didEdit(previous: NSRange, delta: Int) {
        guard let range else { return }
        if range.length > 0, NSMaxRange(previous) > range.location, previous.location < NSMaxRange(range) {
            markEdited("本次 \(range)，编辑 \(previous)，增减 \(delta)")
        }
        self.range = range.tracking(edited: previous, delta: delta)
    }

    func replace(_ expected: String, with replacement: String) throws(Failure) {
        guard let range, range.length > 0 || isEdited, let editor, let view = editor.textView else { throw .editorClosed }
        guard !isEdited else { throw .edited }
        guard !view.hasMarkedText() else { throw .composing }
        guard view.isEditable, NSMaxRange(range) <= view.string.utf16.count,
              (view.string as NSString).substring(with: range) == expected else { throw .mismatch }
        let updated = NSRange(location: range.location, length: replacement.utf16.count)
        let selection = view.selectedRange().adjusted(replacing: range, newLength: updated.length)
        var accepted = false
        view.breakUndoCoalescing()
        view.undoManager.groupingSeparately {
            guard view.shouldChangeText(in: range, replacementString: replacement) else { return }
            view.replaceCharacters(in: range, with: replacement)
            view.didChangeText()
            accepted = true
        }
        guard accepted else { throw .mismatch }
        // 上面的替换也会经 didEdit 标记为已改动，这里按替换结果复位
        self.range = updated
        isEdited = false
        editDetail = ""
        view.setSelectedRange(selection)
        editor.syncTextFromView()
        editor.syncSelectionFromView()
        view.breakUndoCoalescing()
    }

    private func markEdited(_ detail: String) {
        guard !isEdited else { return }
        isEdited = true
        editDetail = detail
    }
}

extension UndoManager? {
    /// 单独成一个撤销步骤。系统按键鼠事件收口撤销分组，而听写时常常没有事件，
    /// 相隔数秒的几次写入会并成一次 Cmd+Z。不要改成手动关闭系统已开的分组：之后的普通登记会抛异常
    func groupingSeparately(_ body: () -> Void) {
        guard let self else { return body() }
        let groupsByEvent = self.groupsByEvent
        self.groupsByEvent = false
        self.beginUndoGrouping()
        body()
        self.endUndoGrouping()
        self.groupsByEvent = groupsByEvent
    }
}

extension NSRange {
    /// 文字被编辑后（previous 为编辑前被替换的范围，delta 为增减长度），本区间应处的位置。
    /// 紧贴两端的编辑算在区间外；跨过边界的编辑，新文字不计入区间
    func tracking(edited previous: NSRange, delta: Int) -> NSRange {
        let editEnd = NSMaxRange(previous)
        let rangeEnd = NSMaxRange(self)
        if editEnd <= location { return NSRange(location: location + delta, length: length) }
        if previous.location >= rangeEnd { return self }
        let start = previous.location < location ? editEnd + delta : location
        let end = editEnd <= rangeEnd ? rangeEnd + delta : previous.location
        return NSRange(location: start, length: Swift.max(0, end - start))
    }

    /// 程序替换 replaced 后，用户选区应处的位置。光标正好在被替换内容末尾时跟到新末尾，在别处时留在原来的文字上。
    func adjusted(replacing replaced: NSRange, newLength: Int) -> NSRange {
        let oldEnd = NSMaxRange(replaced)
        let newEnd = replaced.location + newLength
        func shifted(_ position: Int) -> Int { position + newEnd - oldEnd }

        let start = location >= oldEnd ? shifted(location)
            : location <= replaced.location ? location : Swift.min(location, newEnd)
        guard length > 0 else { return NSRange(location: start, length: 0) }

        let selectionEnd = NSMaxRange(self)
        let end = selectionEnd <= replaced.location ? selectionEnd
            : selectionEnd >= oldEnd ? shifted(selectionEnd) : Swift.min(selectionEnd, newEnd)
        return NSRange(location: start, length: Swift.max(0, end - start))
    }
}
