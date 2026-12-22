import AppKit
import MarkDownGoCore

/// Owns the window layout via a split view: outline sidebar, editor, preview. Modes are just split
/// items collapsing; the heavy lifting lives in the views themselves.
final class EditorViewController: NSSplitViewController, NSMenuItemValidation {
    enum Mode: Int { case source = 0, split = 1, wysiwyg = 2 }

    var modeDidChange: ((Mode) -> Void)?

    private(set) var mode: Mode = .split
    private let document: Document
    private let editorView = EditorTextView()
    /// The text view, for callers that need to hand it keyboard focus.
    var sourceView: NSTextView { editorView }
    private(set) var preview: PreviewView!
    private let outline = OutlineViewController()
    private let scrollView = NSScrollView()
    private var applyingSection = false
    private var previewItem: NSSplitViewItem?
    private var positioned = false
    private var lastSection: PreviewView.Section?
    private var viewport = NSSize.zero
    private var previewSize = NSSize.zero
    private var resizeTimer: Timer?
    private var editorShare = Layout.editorShare
    #if DEBUG
    private var probeScheduled = false
    #endif

    init(document: Document) {
        self.document = document
        super.init(nibName: nil, bundle: nil)
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override func viewDidLoad() {
        super.viewDidLoad()
        preview = PreviewPool.shared.take()
        preview.applyTheme()

        editorView.onChange = { [weak self] text in
            self?.document.editorDidChange(text)
            self?.scheduleRefresh()
        }
        editorView.documentURLProvider = { [weak self] in self?.document.fileURL }
        outline.onSelect = { [weak self] lineStart in
            self?.editorView.jump(toLineStart: lineStart)
        }

        scrollView.hasHorizontalScroller = !Preferences.softWrap
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.documentView = editorView
        let ruler = LineNumberRulerView(textView: editorView, scrollView: scrollView)
        scrollView.verticalRulerView = ruler
        scrollView.hasVerticalRuler = true
        scrollView.rulersVisible = Preferences.lineNumbers
        editorView.ruler = ruler
        replaceText(document.text)

        // Scroll binding: editor drives the preview, the preview drives the editor back.
        scrollView.contentView.postsBoundsChangedNotifications = true
        NotificationCenter.default.addObserver(
            self, selector: #selector(editorDidScroll(_:)),
            name: NSView.boundsDidChangeNotification, object: scrollView.contentView
        )
        preview.onScroll = { [weak self] section in
            guard let self, self.mode == .split, self.resizeTimer == nil, self.debounce == nil else { return }
            self.applyingSection = true
            defer { self.applyingSection = false }
            self.lastSection = section
            self.editorView.scrollToSection(section, headings: self.headings)
        }

        // Panes sit side by side: vertical divider, set before items are added.
        splitView.isVertical = true
        splitView.dividerStyle = .thin

        let sidebar = NSSplitViewItem(sidebarWithViewController: outline)
        sidebar.canCollapse = true
        sidebar.minimumThickness = 170
        sidebar.maximumThickness = 300
        sidebar.holdingPriority = NSLayoutConstraint.Priority(265)
        addSplitViewItem(sidebar)

        let editorItem = NSSplitViewItem(viewController: StaticViewController(view: scrollView))
        editorItem.minimumThickness = 300
        editorItem.holdingPriority = NSLayoutConstraint.Priority(250)
        addSplitViewItem(editorItem)

        let previewPane = NSSplitViewItem(viewController: StaticViewController(view: preview))
        previewPane.minimumThickness = Layout.previewMinThickness
        previewPane.holdingPriority = NSLayoutConstraint.Priority(249)
        addSplitViewItem(previewPane)
        previewItem = previewPane

        NotificationCenter.default.addObserver(
            self, selector: #selector(panesResized),
            name: NSSplitView.didResizeSubviewsNotification, object: splitView
        )

        NotificationCenter.default.addObserver(
            self, selector: #selector(preferencesChanged(_:)),
            name: Preferences.didChange, object: nil
        )
    }

    deinit { NotificationCenter.default.removeObserver(self) }

    override func viewDidLayout() {
        super.viewDidLayout()
        #if DEBUG
        if ProcessInfo.processInfo.environment["MDG_SMOKE"] == "layout", !probeScheduled, view.bounds.width > 100 {
            probeScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
                guard let self else { return }
                var out = "LAYOUT isVertical=\(self.splitView.isVertical) dividerCount=\(self.splitView.subviews.count)\n"
                for (index, subview) in self.splitView.subviews.enumerated() {
                    out += "  pane[\(index)] frame=\(subview.frame) type=\(type(of: subview))\n"
                }
                FileHandle.standardError.write(Data(out.utf8))
            }
        }
        #endif
        if !positioned, view.bounds.width > 700 {
            positioned = true
            let width = view.bounds.width
            // Divider 0 ends the outline; divider 1 ends the editor (56% of the remainder).
            splitView.setPosition(Layout.outlineWidth, ofDividerAt: 0)
            splitView.setPosition(Layout.outlineWidth + (width - Layout.outlineWidth) * Layout.editorShare, ofDividerAt: 1)
        }
        if positioned { panesResized() }
    }

    /// Document-driven replacement (revert / undo snapshots): swap the text, restyle everything.
    func replaceText(_ text: String) {
        debounce?.invalidate()
        debounce = nil
        lastSection = nil
        editorView.setMarkdown(text)
        refresh()
    }

    // MARK: - Modes

    @objc func setModeSource(_ sender: Any?) { setMode(.source) }
    @objc func setModeSplit(_ sender: Any?) { setMode(.split) }
    @objc func setModeWysiwyg(_ sender: Any?) { setMode(.wysiwyg) }

    @objc func modeControlChanged(_ sender: NSSegmentedControl) {
        setMode(Mode(rawValue: sender.selectedSegment) ?? .split)
    }

    func setMode(_ newMode: Mode) {
        guard mode != newMode else { return }
        if mode == .split {
            let available = splitView.bounds.width - splitView.arrangedSubviews[1].frame.minX
            if available > 0 { editorShare = scrollView.frame.width / available }
        }
        mode = newMode
        lastSection = nil
        resizeTimer?.invalidate()
        resizeTimer = nil
        editorView.wysiwyg = (newMode == .wysiwyg)
        // `isCollapsed` and a synchronous `setPosition` both re-lay out every pane (~0.5 s on long
        // documents). Hide the preview and move the divider on the next turn instead, so the switch
        // paints immediately and the reflow happens after it.
        let showPreview = (newMode == .split)
        preview.isHidden = !showPreview
        // NSSplitViewItem's default maximum; `.greatestFiniteMagnitude` exceeds the constraint
        // constant limit and AppKit logs a substitution warning.
        previewItem?.maximumThickness = showPreview ? NSSplitViewItem.unspecifiedDimension : 0
        previewItem?.minimumThickness = showPreview ? Layout.previewMinThickness : 0
        if showPreview && previewDirty { refresh() }
        DispatchQueue.main.async { [weak self] in
            guard let self, self.mode == newMode, self.positioned else { return }
            let start = self.splitView.arrangedSubviews[1].frame.minX, width = self.splitView.bounds.width
            let target = showPreview ? start + (width - start) * self.editorShare : width
            self.splitView.setPosition(target, ofDividerAt: 1)
            self.panesResized()
        }
        modeDidChange?(newMode)
    }

    // MARK: - Live refresh

    private var debounce: Timer?
    private var previewDirty = false
    private var headings: [Heading] = []

    private func scheduleRefresh() {
        lastSection = nil
        debounce?.invalidate()
        debounce = Timer.scheduledTimer(withTimeInterval: Layout.previewDebounce, repeats: false) { [weak self] _ in
            self?.refresh()
        }
    }

    private func refresh() {
        debounce?.invalidate()
        debounce = nil
        let text = editorView.string
        let updated = Outline.headings(in: text, styled: editorView.styled)
        if headings != updated {
            headings = updated
            editorView.invalidateHeadingTops()
            outline.reload(headings)
        }
        previewDirty = mode != .split
        if !previewDirty {
            preview.update(markdown: text) { [weak document] in document?.fileURL }
        }
    }

    @objc private func preferencesChanged(_ note: Notification) {
        switch note.object as? String {
        case PreferenceKey.theme: preview.applyTheme()
        case PreferenceKey.lineNumbers: scrollView.rulersVisible = Preferences.lineNumbers
        case PreferenceKey.fontSize, PreferenceKey.softWrap: editorView.applyPreferences()
        case PreferenceKey.language: editorView.needsDisplay = true
        default: return
        }
    }

    // MARK: - Scroll binding

    /// Keep the same section across a reflow. During a drag the clip view also reports bounds
    /// changes as if they were user scrolls; wait for both panes to settle before mapping it.
    @objc private func panesResized() {
        guard positioned, mode == .split,
              viewport != scrollView.frame.size || previewSize != preview.frame.size else { return }
        viewport = scrollView.frame.size
        previewSize = preview.frame.size
        resizeTimer?.invalidate()
        resizeTimer = Timer.scheduledTimer(withTimeInterval: Layout.resizeDebounce, repeats: false) { [weak self] _ in
            guard let self else { return }
            self.resizeTimer = nil
            guard self.mode == .split, self.debounce == nil else { return }
            self.editorView.invalidateHeadingTops()
            let position = self.lastSection ?? self.editorView.currentSection(headings: self.headings)
            self.applyingSection = true
            defer { self.applyingSection = false }
            if self.lastSection != nil { self.editorView.scrollToSection(position, headings: self.headings) }
            if position.index >= 0 || position.fraction > 0 { self.lastSection = position }
            self.preview.scrollToSection(position)
        }
    }

    @objc private func editorDidScroll(_ note: Notification) {
        guard mode == .split else { return }
        if viewport != scrollView.frame.size { panesResized() }
        guard !applyingSection, resizeTimer == nil, debounce == nil else { return }
        let section = editorView.currentSection(headings: headings)
        lastSection = section
        preview.scrollToSection(section)
    }

    #if DEBUG
    /// MDG_SMOKE=scroll: prove the binding numerically (no screenshots needed).
    func debugScrollSmoke() {
        editorView.scrollToRatio(0.5)
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            self.preview.currentScrollRatio { ratio in
                FileHandle.standardError.write(Data("SMOKE scroll editor→preview expected≈0.50 got=\(String(format: "%.2f", ratio))\n".utf8))
                self.preview.debugSimulateUserScroll(to: 0.8)
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.9) {
                    let back = self.editorView.scrollRatio
                    FileHandle.standardError.write(Data("SMOKE scroll preview→editor expected≈0.80 got=\(String(format: "%.2f", back))\n".utf8))
                }
            }
        }
    }

    /// Exercise real divider reflow, not just a mode switch's synchronous setup cost.
    func debugAlignSmoke() {
        func report(_ line: String) { FileHandle.standardError.write(Data((line + "\n").utf8)) }
        guard let targetIndex = headings.firstIndex(where: { $0.title == "对齐目标" }) else {
            report("SMOKE align missing target"); return
        }
        let location = headings[targetIndex].lineStart
        func measure(_ tag: String, next: (() -> Void)? = nil) {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
                self.preview.debugHeadingOffset(targetIndex + 1) { right in
                    let left = self.editorView.offsetY(forCharacter: location) - self.scrollView.contentView.bounds.minY
                    let drift = abs(left - right)
                    let status = drift < 2 && abs(left) < 2 ? "ok" : "failed"
                    report("SMOKE align \(tag) \(status) left=\(left) right=\(right) drift=\(drift)pt")
                    next?()
                }
            }
        }
        editorView.scrollToOffset(editorView.offsetY(forCharacter: location))
        measure("initial") {
            self.splitView.setPosition(self.splitView.arrangedSubviews[1].frame.minX + 340, ofDividerAt: 1)
            measure("narrow") {
                self.splitView.setPosition(self.view.bounds.width - 300, ofDividerAt: 1)
                measure("wide")
            }
        }
    }
    #endif

    // MARK: - Menu validation

    func validateMenuItem(_ menuItem: NSMenuItem) -> Bool {
        if menuItem.action == #selector(toggleOutline(_:)) {
            menuItem.state = splitViewItems.first { $0.canCollapse }?.isCollapsed == false ? .on : .off
        }
        return true
    }

    @objc func toggleOutline(_ sender: Any?) {
        if let sidebar = splitViewItems.first(where: { $0.canCollapse }) {
            sidebar.animator().isCollapsed = !sidebar.isCollapsed
        }
    }
}

/// A bare view host for split items — the layout logic lives in the views, the controller only
/// arranges them.
final class StaticViewController: NSViewController {
    init(view: NSView) {
        super.init(nibName: nil, bundle: nil)
        self.view = view
    }
    required init?(coder: NSCoder) { fatalError("not used") }
}
