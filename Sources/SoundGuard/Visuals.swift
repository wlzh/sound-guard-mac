import AppKit
import GuardCore

enum StatusVolume: String, CaseIterable {
    case audible = "BrandMark"
    case silent = "BrandMarkSilent"
    case unknown = "BrandMarkUnknown"

    init(device: OutputDevice?, state: GuardState) {
        switch state {
        case .fault, .retrying, .sleeping:
            self = .unknown
        default:
            guard let device else { self = .unknown; return }
            if device.muted { self = .silent }
            else if !device.controllable || !device.volume.isFinite || !(0...1).contains(device.volume) {
                self = .unknown
            } else {
                self = device.volume == 0 ? .silent : .audible
            }
        }
    }

    var accessibilityLabel: String {
        switch self {
        case .audible: return "声音守卫：音量非零"
        case .silent: return "声音守卫：音量为 0 或已静音"
        case .unknown: return "声音守卫：音量未知"
        }
    }

    private static let images: [Self: NSImage] = Dictionary(uniqueKeysWithValues: allCases.compactMap { state in
        BrandAssets.template(state.rawValue, size: 20).map { (state, $0) }
    })
    var image: NSImage? { Self.images[self] }
}

enum BrandAssets {
    static let accent = NSColor(srgbRed: 0.035, green: 0.52, blue: 0.44, alpha: 1)
    static func resource(_ name: String, ext: String) -> URL {
        if let url = Bundle.main.url(forResource: name, withExtension: ext) { return url }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
            .appendingPathComponent("Resources/\(name).\(ext)")
    }
    static func mark(size: CGFloat = 20) -> NSImage? {
        template("BrandMark", size: size)
    }
    static func template(_ name: String, size: CGFloat) -> NSImage? {
        guard let image = NSImage(contentsOf: resource(name, ext: "svg")) else { return nil }
        image.size = NSSize(width: size, height: size); image.isTemplate = true; return image
    }
    static func icon(size: CGFloat = 80) -> NSImage? {
        guard let image = NSImage(contentsOf: resource("AppIcon", ext: "svg")) else { return nil }
        image.size = NSSize(width: size, height: size); return image
    }
}

final class NativeSurface: NSView {
    var color: NSColor = .windowBackgroundColor
    override var isOpaque: Bool { true }
    /// 不透明视图默认不可拖动窗口背景；重写让开启 isMovableByWindowBackground 的窗口（恢复提示）能从边距拖动。
    override var mouseDownCanMoveWindow: Bool { true }
    override func draw(_ dirtyRect: NSRect) { color.setFill(); bounds.fill() }
}

enum UI {
    static func alert(message: String, informative: String = "") -> NSAlert {
        let alert = NSAlert()
        alert.messageText = message
        alert.informativeText = informative
        alert.icon = BrandAssets.icon(size: 64)
        return alert
    }
    static func label(_ text: String, size: CGFloat = 13, weight: NSFont.Weight = .regular,
                      color: NSColor = .labelColor, centered: Bool = false) -> NSTextField {
        let field = NSTextField(wrappingLabelWithString: text)
        field.font = .systemFont(ofSize: size, weight: weight); field.textColor = color
        field.alignment = centered ? .center : .left
        field.maximumNumberOfLines = 0; field.setContentCompressionResistancePriority(.required, for: .vertical)
        return field
    }
    static func stack(_ views: [NSView], vertical: Bool = true, spacing: CGFloat = 10,
                      centered: Bool = false) -> NSStackView {
        let stack = NSStackView(views: views); stack.orientation = vertical ? .vertical : .horizontal
        stack.alignment = vertical ? (centered ? .centerX : .leading) : .centerY
        stack.spacing = spacing; return stack
    }
    static func image(_ image: NSImage?, size: CGFloat) -> NSImageView {
        let view = NSImageView(); view.image = image
        view.widthAnchor.constraint(equalToConstant: size).isActive = true
        view.heightAnchor.constraint(equalToConstant: size).isActive = true
        return view
    }
    static func pin(_ content: NSView, in parent: NSView, padding: CGFloat = 18) {
        content.translatesAutoresizingMaskIntoConstraints = false; parent.addSubview(content)
        NSLayoutConstraint.activate([
            content.leadingAnchor.constraint(equalTo: parent.leadingAnchor, constant: padding),
            content.trailingAnchor.constraint(equalTo: parent.trailingAnchor, constant: -padding),
            content.topAnchor.constraint(equalTo: parent.topAnchor, constant: padding),
            content.bottomAnchor.constraint(equalTo: parent.bottomAnchor, constant: -padding)
        ])
    }
    static func row(title: String, detail: String? = nil, control: NSView) -> NSView {
        var labels: [NSView] = [label(title, size: 13, weight: .medium)]
        if let detail { labels.append(label(detail, size: 12, color: .secondaryLabelColor)) }
        let words = stack(labels, spacing: 4)
        let row = NSView()
        words.translatesAutoresizingMaskIntoConstraints = false; control.translatesAutoresizingMaskIntoConstraints = false
        row.addSubview(words); row.addSubview(control)
        NSLayoutConstraint.activate([
            words.leadingAnchor.constraint(equalTo: row.leadingAnchor),
            words.topAnchor.constraint(equalTo: row.topAnchor, constant: 2),
            words.bottomAnchor.constraint(equalTo: row.bottomAnchor, constant: -2),
            words.trailingAnchor.constraint(lessThanOrEqualTo: control.leadingAnchor, constant: -20),
            control.trailingAnchor.constraint(equalTo: row.trailingAnchor),
            control.centerYAnchor.constraint(equalTo: row.centerYAnchor),
            row.heightAnchor.constraint(greaterThanOrEqualToConstant: 36)
        ])
        return row
    }
    static func group(_ rows: [NSView], width: CGFloat = 524) -> NSView {
        let panel = NSBox(); panel.boxType = .custom
        panel.cornerRadius = 10; panel.borderWidth = 0.5
        panel.borderColor = .separatorColor; panel.fillColor = .controlBackgroundColor
        panel.contentViewMargins = .zero
        let container = NSView(); panel.contentView = container
        var content: [NSView] = []
        for (index, row) in rows.enumerated() {
            if index > 0 { let line = NSBox(); line.boxType = .separator; content.append(line) }
            content.append(row)
        }
        let column = stack(content, spacing: 11)
        for view in content { view.widthAnchor.constraint(equalTo: column.widthAnchor).isActive = true }
        pin(column, in: container, padding: 14)
        // NSBox 的 contentView 因边框宽度（borderWidth 0.5 → 每侧 0.5pt）被 autoresizing 约束内缩；
        // 再写死"列宽 = width-28"或"盒高 = 列高+28"会与该内缩差 1px，每次布局必报约束冲突
        // （AppKit:Layout "Unable to simultaneously satisfy constraints"）。几何已由 pin 的
        // 四边约束 + contentView 自动约束唯一决定，这里只保留盒宽。
        panel.widthAnchor.constraint(equalToConstant: width).isActive = true
        return panel
    }
    static func section(_ title: String) -> NSTextField { label(title, size: 12, weight: .semibold, color: .secondaryLabelColor) }
    static func link(_ title: String, target: AnyObject, action: Selector) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.isBordered = false; button.font = .systemFont(ofSize: 12, weight: .medium)
        button.contentTintColor = .linkColor; return button
    }
    static func actionButton(_ title: String, target: AnyObject, action: Selector,
                             primary: Bool = false, width: CGFloat) -> NSButton {
        let button = NSButton(title: title, target: target, action: action)
        button.bezelStyle = .rounded
        button.controlSize = .large
        button.font = .systemFont(ofSize: 13, weight: primary ? .semibold : .medium)
        button.keyEquivalent = ""
        button.widthAnchor.constraint(equalToConstant: width).isActive = true
        button.heightAnchor.constraint(equalToConstant: 34).isActive = true
        if primary {
            button.isBordered = false
            button.wantsLayer = true
            button.layer?.backgroundColor = BrandAssets.accent.cgColor
            button.layer?.cornerRadius = 7
            button.contentTintColor = .white
        }
        return button
    }
    static func menuHeader(headline: String, detail: String) -> MenuHeaderView {
        let title = label(headline, size: 14, weight: .medium)
        let info = label(detail, size: 12, color: .secondaryLabelColor)
        let header = MenuHeaderView(title: title, detail: info)
        header.widthAnchor.constraint(equalToConstant: 316).isActive = true
        header.heightAnchor.constraint(equalToConstant: 72).isActive = true
        let name = stack([image(BrandAssets.mark(size: 14), size: 14), label("声音守卫", size: 12, weight: .medium, color: .secondaryLabelColor)], vertical: false, spacing: 6)
        name.widthAnchor.constraint(equalToConstant: 110).isActive = true
        name.detachesHiddenViews = false
        for field in [title, info] {
            field.maximumNumberOfLines = 1; field.lineBreakMode = .byTruncatingTail
            field.toolTip = field.stringValue
            field.setAccessibilityLabel(field.stringValue)
            field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        }
        for view in [name, title, info] {
            view.translatesAutoresizingMaskIntoConstraints = false; header.addSubview(view)
        }
        NSLayoutConstraint.activate([
            name.leadingAnchor.constraint(equalTo: header.leadingAnchor, constant: 14),
            name.topAnchor.constraint(equalTo: header.topAnchor, constant: 10),
            title.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            title.topAnchor.constraint(equalTo: name.bottomAnchor, constant: 5),
            title.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -14),
            info.leadingAnchor.constraint(equalTo: name.leadingAnchor),
            info.topAnchor.constraint(equalTo: title.bottomAnchor, constant: 5),
            info.trailingAnchor.constraint(equalTo: header.trailingAnchor, constant: -14)
        ])
        return header
    }
}

final class MenuHeaderView: NSView {
    private let title: NSTextField
    private let detail: NSTextField
    init(title: NSTextField, detail: NSTextField) {
        self.title = title; self.detail = detail
        super.init(frame: NSRect(x: 0, y: 0, width: 316, height: 72))
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    func update(headline: String, detail: String) {
        for (field, text) in [(title, headline), (self.detail, detail)] where field.stringValue != text {
            field.stringValue = text; field.toolTip = text; field.setAccessibilityLabel(text)
        }
    }
}
