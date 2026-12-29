import AppKit
import SwiftUI

// MARK: - Notification Extensions

extension Notification.Name {
    static let beginTranscriptionSession = Notification.Name("beginTranscriptionSession")
    static let queryEditorComposition = Notification.Name("queryEditorComposition")
    static let insertTranscriptionText = Notification.Name("insertTranscriptionText")
    static let updateTranscriptionHypothesisText = Notification.Name("updateTranscriptionHypothesisText")
    static let commitTranscriptionHypothesisText = Notification.Name("commitTranscriptionHypothesisText")
    static let resetTranscriptionHypothesisText = Notification.Name("resetTranscriptionHypothesisText")
}

// MARK: - Transcription Text Notification

/// 主线程同步回执，只有实际写入的可编辑 NSTextView 才填写范围。
final class TranscriptionTextNotification {
    let text: String
    let editorRange: SessionEditorRange?
    var writtenRange: NSRange?
    var previousDocument: String?
    var previousRange: NSRange?

    init(text: String, editorRange: SessionEditorRange? = nil) {
        self.text = text
        self.editorRange = editorRange
    }
}

/// 主线程同步回执：可编辑的编辑器里正在组字时，填入未上屏的文字
final class EditorCompositionQuery {
    var markedText: String?
}

struct TextHighlightSegment: Equatable {
    let range: NSRange
    let color: NSColor

    static func == (lhs: TextHighlightSegment, rhs: TextHighlightSegment) -> Bool {
        lhs.range == rhs.range && lhs.color.isEqual(rhs.color)
    }
}

// MARK: - Auto Scrolling Text Editor

struct AutoScrollingTextEditor: NSViewRepresentable {
    @Binding var text: String
    @Binding var selectedRange: NSRange
    var font: NSFont
    var isEditable: Bool = true
    var undoManager: UndoManager? = nil
    var highlightRanges: [NSRange] = []
    var highlightSegments: [TextHighlightSegment] = []
    var highlightEnabled: Bool = false
    var showBorder: Bool = false

    private final class UndoProvidingTextView: NSTextView {
        var providedUndoManager: UndoManager?

        override var undoManager: UndoManager? {
            providedUndoManager ?? super.undoManager
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(self)
    }

    /// 一段尚未定稿的临时文字
    private final class Hypothesis {
        weak var session: SessionEditorRange?

        init(session: SessionEditorRange?) {
            self.session = session
        }
    }

    /// 撤销时把 range 换回 original
    private final class ReplacementUndo {
        var range: NSRange
        let original: String
        /// 写入的是哪段临时文字；文件转写为 nil
        let hypothesis: Hypothesis?

        init(range: NSRange, original: String, hypothesis: Hypothesis? = nil) {
            self.range = range
            self.original = original
            self.hypothesis = hypothesis
        }
    }

    @MainActor
    class Coordinator: NSObject {
        var parent: AutoScrollingTextEditor
        weak var textView: NSTextView?
        weak var scrollView: NSScrollView?
        nonisolated(unsafe) var textChangeObserver: NSObjectProtocol?
        nonisolated(unsafe) var selectionChangeObserver: NSObjectProtocol?
        /// 标志位：当通过 insertText 插入文本时，防止 updateNSView 覆盖
        var isInsertingText: Bool = false
        /// 标志位：用户正在编辑（包括输入法/系统听写）
        var isUserEditing: Bool = false
        let trackedRanges = NSHashTable<SessionEditorRange>.weakObjects()
        private var changingHypothesis = false
        /// 正在写入的「即用」会话：自己写入的文字由 include 登记，不当作用户编辑
        private var insertingSession: SessionEditorRange?
        var activeHypothesisRange: NSRange?
        /// 与 activeHypothesisRange 同时有效；定稿后置 nil
        private var hypothesis: Hypothesis?
        /// 当前临时文字的撤销记录。其间没有别的编辑时随临时文字更新，整段只占一个撤销步骤；有别的编辑就另记一条
        private var hypothesisUndo: ReplacementUndo?
        var lastHighlightRanges: [NSRange] = []
        var lastHighlightSegments: [TextHighlightSegment] = []
        var isHighlightEnabled: Bool = false

        init(_ parent: AutoScrollingTextEditor) {
            self.parent = parent
            super.init()

            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleBeginSession(_:)),
                name: .beginTranscriptionSession,
                object: nil
            )

            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleQueryComposition(_:)),
                name: .queryEditorComposition,
                object: nil
            )

            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleInsertText(_:)),
                name: .insertTranscriptionText,
                object: nil
            )

            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleUpdateHypothesisText(_:)),
                name: .updateTranscriptionHypothesisText,
                object: nil
            )

            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleCommitHypothesisText(_:)),
                name: .commitTranscriptionHypothesisText,
                object: nil
            )

            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleResetHypothesisText(_:)),
                name: .resetTranscriptionHypothesisText,
                object: nil
            )

            for name in [Notification.Name.NSUndoManagerDidUndoChange, .NSUndoManagerDidRedoChange] {
                NotificationCenter.default.addObserver(self, selector: #selector(handleUndoOrRedo(_:)), name: name, object: nil)
            }
        }

        /// 撤销、重做不会及时发出 didChange：不立即同步回绑定的话，光标变化引起的刷新会用旧文本把结果写回去
        @objc private func handleUndoOrRedo(_ notification: Notification) {
            guard let textView, textView.isEditable,
                  let undoManager = notification.object as? UndoManager, undoManager === textView.undoManager else { return }
            syncTextFromView()
            syncSelectionFromView()
        }

        @objc func storageDidEdit(_ notification: Notification) {
            guard let storage = notification.object as? NSTextStorage,
                  storage.editedMask.contains(.editedCharacters) else { return }
            let delta = storage.changeInLength
            guard storage.editedRange.location != NSNotFound, storage.editedRange.length >= delta else { return }
            let previous = NSRange(location: storage.editedRange.location, length: storage.editedRange.length - delta)
            for anchor in trackedRanges.allObjects where anchor !== insertingSession {
                anchor.didEdit(previous: previous, delta: delta)
            }
            if !changingHypothesis {
                hypothesisUndo = nil
                // 用户改了临时文字也继续跟踪：以识别结果为准，下一次更新整段替换，而不是另插一份造成重复
                activeHypothesisRange = activeHypothesisRange?.tracking(edited: previous, delta: delta)
            }
        }

        /// 「即用」会话开始时记下光标位置，之后移动光标不影响文字写入的位置
        @objc private func handleBeginSession(_ notification: Notification) {
            guard let textView, textView.isEditable, let session = notification.object as? SessionEditorRange else { return }
            session.begin(at: textView.selectedRange.location, in: self)
        }

        @objc private func handleQueryComposition(_ notification: Notification) {
            guard let textView, textView.isEditable, textView.hasMarkedText(),
                  let query = notification.object as? EditorCompositionQuery else { return }
            query.markedText = (textView.string as NSString).substring(with: textView.markedRange())
        }

        @objc private func handleInsertText(_ notification: Notification) {
            guard let userInfo = notification.userInfo,
                  let notificationData = userInfo["notification"] as? TranscriptionTextNotification else {
                return
            }
            notificationData.writtenRange = insertText(notificationData.text, editorRange: notificationData.editorRange)
        }

        @objc private func handleUpdateHypothesisText(_ notification: Notification) {
            guard let userInfo = notification.userInfo,
                  let notificationData = userInfo["notification"] as? TranscriptionTextNotification else {
                return
            }
            guard let textView, textView.isEditable else { return }
            // 窗口可能在相邻两次 ASR 更新之间重开。快照的 UTF-16 必须逐项相同才能复用 NSRange。
            if activeHypothesisRange == nil, let previous = notificationData.previousDocument,
               previous.utf16.elementsEqual(textView.string.utf16) {
                activeHypothesisRange = notificationData.previousRange
            }
            updateHypothesisText(notificationData.text, editorRange: notificationData.editorRange)
            notificationData.writtenRange = activeHypothesisRange
        }

        @objc private func handleCommitHypothesisText(_ notification: Notification) {
            guard let textView, textView.isEditable else { return }
            if let range = activeHypothesisRange {
                (notification.object as? SessionEditorRange)?.include(range, in: self)
            }
            commitHypothesisText()
        }

        @objc private func handleResetHypothesisText(_ notification: Notification) {
            resetHypothesisText()
        }

        /// 返回实际写入的范围；没有可写的编辑器时返回 nil
        @discardableResult
        func insertText(_ newText: String, editorRange: SessionEditorRange? = nil) -> NSRange? {
            // 只读编辑器（校对/改写窗口）不接收听写插入，避免被广播通知写入
            // 未确认文本、等下次 re-render 才被 .constant 绑定还原
            guard let textView, textView.isEditable else { return nil }

            // 设置标志位，防止 updateNSView 覆盖插入的文本
            isInsertingText = true
            commitHypothesisText()

            // NSRange 按 UTF-16 计长，须用 NSString length 而非 String.count
            // （Character 数对 emoji 等代理对字符偏短，撤销会删不干净）
            let inserted = NSRange(location: insertionLocation(for: editorRange, in: textView), length: (newText as NSString).length)
            registerUndo(ReplacementUndo(range: inserted, original: ""), in: textView)
            write(newText, replacing: NSRange(location: inserted.location, length: 0), for: editorRange, in: textView)
            editorRange?.include(inserted, in: self)

            // 延迟重置标志位，确保 SwiftUI 的视图更新周期完成
            DispatchQueue.main.async { [weak self] in
                self?.isInsertingText = false
            }
            return inserted
        }

        /// 「即用」会话固定接在本次文字末尾；「原话」跟随当前光标
        private func insertionLocation(for session: SessionEditorRange?, in textView: NSTextView) -> Int {
            guard let location = session?.insertionLocation(in: self) else { return textView.selectedRange.location }
            return min(location, (textView.string as NSString).length)
        }

        /// 登记撤销，单独成一个步骤。每次听写写入都要登记：漏掉的话 Cmd+Z 会跳过听写去撤更早的编辑，
        /// 而那些记录里的位置已被听写文字推移，会删错字甚至越界抛异常
        private func registerUndo(_ record: ReplacementUndo, in textView: NSTextView) {
            textView.breakUndoCoalescing()
            textView.undoManager.groupingSeparately {
                registerReplacement(record, in: textView)
            }
        }

        /// 按记录的位置执行，不能用已移动的光标反推。执行时登记反向操作，使撤销与重做对称。
        /// 不用 shouldChangeText 代为登记：它与打字的撤销记录混用时，重做会越界抛 NSRangeException
        private func registerReplacement(_ record: ReplacementUndo, in textView: NSTextView) {
            textView.undoManager?.registerUndo(withTarget: self) { [weak textView] coordinator in
                guard let textView else { return }
                let current = textView.string as NSString
                let range = record.range
                guard range.location >= 0, NSMaxRange(range) <= current.length else { return }
                let restored = NSRange(location: range.location, length: (record.original as NSString).length)
                let inverse = ReplacementUndo(range: restored, original: current.substring(with: range), hypothesis: record.hypothesis)
                coordinator.registerReplacement(inverse, in: textView)

                // 撤销或重做的是还没定稿的临时文字：按程序写入处理，下一次识别更新才会接着替换它，而不是再插一份
                let active = record.hypothesis.flatMap { $0 === coordinator.hypothesis ? $0 : nil }
                coordinator.changingHypothesis = active != nil
                coordinator.insertingSession = active?.session
                textView.replaceCharacters(in: range, with: record.original)
                coordinator.changingHypothesis = false
                coordinator.insertingSession = nil
                if active != nil {
                    coordinator.activeHypothesisRange = restored
                    coordinator.hypothesisUndo = nil
                }
                textView.setSelectedRange(NSRange(location: NSMaxRange(restored), length: 0))
            }
        }

        /// 写入听写文字并处理光标：「原话」光标跟到新文字末尾；「即用」只有光标本来就在写入处时才跟随，否则不动
        private func write(_ newText: String, replacing range: NSRange, for session: SessionEditorRange?, in textView: NSTextView) {
            let newLength = (newText as NSString).length
            let end = NSRange(location: range.location + newLength, length: 0)
            let selection = session == nil ? end : textView.selectedRange().adjusted(replacing: range, newLength: newLength)

            insertingSession = session
            textView.replaceCharacters(in: range, with: newText)
            insertingSession = nil

            textView.setSelectedRange(selection)
            parent.text = textView.string
            if selection == end, let scrollView {
                scrollIfNeeded(scrollView)
            }
        }

        func updateHypothesisText(_ newText: String, editorRange: SessionEditorRange? = nil) {
            guard let textView, textView.isEditable else { return }

            isInsertingText = true

            let replaceRange = activeHypothesisRange
                ?? NSRange(location: insertionLocation(for: editorRange, in: textView), length: 0)
            // NSRange 按 UTF-16 计长（emoji 等代理对字符须按 NSString length）
            let updatedRange = NSRange(location: replaceRange.location, length: (newText as NSString).length)
            let hypothesis = self.hypothesis ?? Hypothesis(session: editorRange)
            self.hypothesis = hypothesis
            if let hypothesisUndo {
                hypothesisUndo.range = updatedRange
            } else if replaceRange.length > 0 || updatedRange.length > 0 {
                let original = (textView.string as NSString).substring(with: replaceRange)
                let record = ReplacementUndo(range: updatedRange, original: original, hypothesis: hypothesis)
                registerUndo(record, in: textView)
                hypothesisUndo = record
            }

            changingHypothesis = true
            write(newText, replacing: replaceRange, for: editorRange, in: textView)
            changingHypothesis = false
            activeHypothesisRange = updatedRange

            DispatchQueue.main.async { [weak self] in
                self?.isInsertingText = false
            }
        }

        func commitHypothesisText() {
            activeHypothesisRange = nil
            hypothesis = nil
            hypothesisUndo = nil
        }

        func resetHypothesisText() {
            // 走同一条写入路径，撤销记录才会跟着更新
            if activeHypothesisRange != nil { updateHypothesisText("") }
            commitHypothesisText()
        }

        private func scrollIfNeeded(_ scrollView: NSScrollView) {
            guard let textView,
                  let textContainer = textView.textContainer,
                  let layoutManager = textContainer.layoutManager else { return }

            layoutManager.ensureLayout(for: textContainer)
            textView.scrollRangeToVisible(textView.selectedRange)
        }

        func syncTextFromView() {
            guard let textView else { return }
            let latest = textView.string
            if parent.text != latest {
                parent.text = latest
            }
        }

        func syncSelectionFromView() {
            guard let textView else { return }
            let latest = textView.selectedRange()
            if parent.selectedRange.location != latest.location || parent.selectedRange.length != latest.length {
                parent.selectedRange = latest
            }
        }

        func updateHighlights(ranges: [NSRange], segments: [TextHighlightSegment], isEnabled: Bool) {
            let hasSegments = !segments.isEmpty
            let hasRanges = !ranges.isEmpty
            let shouldEnable = isEnabled && (hasSegments || hasRanges)

            if ranges != lastHighlightRanges || segments != lastHighlightSegments || shouldEnable != isHighlightEnabled {
                lastHighlightRanges = ranges
                lastHighlightSegments = segments
                isHighlightEnabled = shouldEnable
                applyHighlightAttributes()
            }
        }

        func applyHighlightAttributes() {
            guard let textView else { return }
            let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
            textView.textStorage?.removeAttribute(.underlineStyle, range: fullRange)
            textView.textStorage?.removeAttribute(.underlineColor, range: fullRange)
            textView.textStorage?.removeAttribute(.backgroundColor, range: fullRange)

            guard isHighlightEnabled else { return }
            let alpha = LayoutConstants.enhancementHighlightOpacity

            for segment in lastHighlightSegments where NSMaxRange(segment.range) <= fullRange.length {
                let backgroundColor = segment.color.withAlphaComponent(alpha)
                textView.textStorage?.addAttributes([
                    .backgroundColor: backgroundColor
                ], range: segment.range)
            }

            let underlineColor = NSColor.controlAccentColor.withAlphaComponent(alpha)
            for range in lastHighlightRanges where NSMaxRange(range) <= fullRange.length {
                textView.textStorage?.addAttributes([
                    .underlineStyle: NSUnderlineStyle.single.rawValue,
                    .underlineColor: underlineColor
                ], range: range)
            }
        }

        deinit {
            NotificationCenter.default.removeObserver(self)
            if let observer = textChangeObserver {
                NotificationCenter.default.removeObserver(observer)
            }
            if let observer = selectionChangeObserver {
                NotificationCenter.default.removeObserver(observer)
            }
        }
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        let textView = UndoProvidingTextView()
        textView.providedUndoManager = undoManager

        textView.isRichText = false
        textView.importsGraphics = false
        textView.allowsImageEditing = false
        textView.usesRuler = false
        textView.usesFontPanel = false
        textView.isAutomaticQuoteSubstitutionEnabled = false
        textView.isAutomaticDashSubstitutionEnabled = false
        textView.isAutomaticTextReplacementEnabled = false
        textView.isAutomaticSpellingCorrectionEnabled = false
        textView.allowsUndo = true

        textView.isEditable = isEditable
        textView.isSelectable = true
        textView.font = font
        textView.defaultParagraphStyle = .init()
        textView.textContainer?.lineFragmentPadding = 0
        textView.textContainerInset = .init(width: 5, height: 5)
        textView.enabledTextCheckingTypes = 0
        textView.string = text
        textView.typingAttributes = [
            .font: font,
            .foregroundColor: NSColor.textColor
        ]

        NotificationCenter.default.addObserver(context.coordinator, selector: #selector(Coordinator.storageDidEdit(_:)),
                                               name: NSTextStorage.willProcessEditingNotification, object: textView.textStorage)
        context.coordinator.textView = textView
        context.coordinator.scrollView = scrollView

        context.coordinator.textChangeObserver = NotificationCenter.default.addObserver(
            forName: NSText.didChangeNotification,
            object: textView,
            queue: .main
        ) { [weak coordinator = context.coordinator] _ in
            Task { @MainActor in
                coordinator?.isUserEditing = true
                coordinator?.syncTextFromView()
                // 延迟重置用户编辑标志，给 SwiftUI 更新周期时间
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) { [weak coordinator] in
                    coordinator?.isUserEditing = false
                }
            }
        }

        context.coordinator.selectionChangeObserver = NotificationCenter.default.addObserver(
            forName: NSTextView.didChangeSelectionNotification,
            object: textView,
            queue: .main
        ) { [weak coordinator = context.coordinator] _ in
            Task { @MainActor in
                coordinator?.syncSelectionFromView()
            }
        }

        scrollView.documentView = textView
        scrollView.hasVerticalScroller = true
        scrollView.hasHorizontalScroller = false
        scrollView.borderType = showBorder ? .bezelBorder : .noBorder

        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? NSTextView else { return }
        (textView as? UndoProvidingTextView)?.providedUndoManager = undoManager

        // 如果正在通过 insertText 插入文本，跳过更新以避免覆盖
        if context.coordinator.isInsertingText {
            return
        }

        // 如果用户正在编辑（包括输入法/系统听写），跳过更新以避免干扰
        if context.coordinator.isUserEditing {
            return
        }

        // 检查是否有 marked text（输入法预编辑文本/系统听写候选），避免破坏 IME 状态
        if textView.hasMarkedText() {
            return
        }

        // 只有在文本确实不同且不是由用户编辑引起的变化时才更新
        if textView.string != text {
            // 保存当前选区，但仅在安全的情况下恢复
            let currentRange = textView.selectedRange()

            let fullRange = NSRange(location: 0, length: (textView.string as NSString).length)
            if textView.isEditable, textView.shouldChangeText(in: fullRange, replacementString: text) {
                // 可编辑编辑器（如采纳校对结果）走登记 undo 的路径：
                // 既有 undo 闭包记录的是绝对位置，绕过 undo 整体替换会让后续 Cmd+Z 删错位置
                textView.replaceCharacters(in: fullRange, with: text)
                textView.didChangeText()
            } else {
                textView.textStorage?.replaceCharacters(in: fullRange, with: text)
            }
            // 整体替换后新文本继承首字符属性，高亮范围即使没变也要重新应用
            if context.coordinator.isHighlightEnabled {
                context.coordinator.applyHighlightAttributes()
            }

            // 只在选区位置未改变时恢复，否则保持用户选区
            let newRange = textView.selectedRange()
            if newRange.location == 0 && newRange.length == 0 && currentRange.location <= (text as NSString).length {
                textView.setSelectedRange(NSRange(location: currentRange.location, length: 0))
            }
        }

        if textView.font != font {
            textView.font = font
        }

        if textView.typingAttributes[.font] as? NSFont != font {
            textView.typingAttributes[.font] = font
        }

        // 同步文字颜色，确保深色模式下自动跟随系统主题
        if textView.textColor != NSColor.textColor {
            textView.textColor = NSColor.textColor
        }
        if textView.typingAttributes[.foregroundColor] as? NSColor != NSColor.textColor {
            textView.typingAttributes[.foregroundColor] = NSColor.textColor
        }

        // 确保背景色跟随系统主题
        if textView.backgroundColor != NSColor.textBackgroundColor {
            textView.backgroundColor = NSColor.textBackgroundColor
        }

        if textView.isEditable != isEditable {
            textView.isEditable = isEditable
        }

        // 只在不干扰 marked text 时才更新选区
        if !textView.hasMarkedText() {
            let maxLen = (textView.string as NSString).length
            let clampedLocation = max(0, min(selectedRange.location, maxLen))
            let clampedLength = max(0, min(selectedRange.length, maxLen - clampedLocation))
            let desiredRange = NSRange(location: clampedLocation, length: clampedLength)

            let currentRange = textView.selectedRange()
            if currentRange.location != desiredRange.location || currentRange.length != desiredRange.length {
                textView.setSelectedRange(desiredRange)
            }
        }

        context.coordinator.updateHighlights(ranges: highlightRanges, segments: highlightSegments, isEnabled: highlightEnabled)
    }
}
