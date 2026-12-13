import StudioCore
import SwiftUI
import UniformTypeIdentifiers

struct InspectorView: View {
    @Bindable var model: EditorModel
    @AppStorage("inspector2.presets") private var presetsOpen = true
    @AppStorage("inspector2.background") private var backgroundOpen = true
    @AppStorage("inspector2.frame") private var frameOpen = false
    @AppStorage("inspector2.layout") private var layoutOpen = false
    @AppStorage("inspector2.annotation") private var annotationOpen = true
    @AppStorage("inspector2.objects") private var objectsOpen = false

    private var annotationKinds: [AnnotationKind] {
        let kinds = model.selectedAnnotations.map(\.kind)
        if !kinds.isEmpty { return Array(Set(kinds)).sorted { $0.rawValue < $1.rawValue } }
        return model.tool.kind.map { [$0] } ?? []
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                if !annotationKinds.isEmpty {
                    InspectorSection(annotationHeader, isExpanded: $annotationOpen) {
                        AnnotationControls(model: model, kinds: annotationKinds)
                    }
                }
                InspectorSection("Presets", isExpanded: $presetsOpen) {
                    PresetGrid(model: model)
                }
                InspectorSection("Background", isExpanded: $backgroundOpen) {
                    BackgroundControls(model: model)
                }
                InspectorSection("Frame", isExpanded: $frameOpen) {
                    FrameControls(model: model)
                }
                InspectorSection("Layout", isExpanded: $layoutOpen) {
                    LayoutControls(model: model)
                }
                if !model.state.annotations.isEmpty {
                    InspectorSection("Objects", isExpanded: $objectsOpen) {
                        ObjectList(model: model)
                    }
                }
            }
            .padding(.bottom, 20)
        }
        .scrollIndicators(.automatic)
        .background(Theme.page)
        .controlSize(.small)
        .font(.system(size: 12))
        .labeledContentStyle(InspectorRowStyle())
        .toggleStyle(InspectorToggleStyle())
    }

    private var annotationHeader: String {
        let selected = model.selectedAnnotations
        if selected.count == 1, let a = selected.first {
            return model.state.annotations.displayNames()[a.id] ?? a.kind.displayName
        }
        if selected.count > 1 { return "\(selected.count) Objects" }
        return "\(model.tool.title) Style"
    }
}

// MARK: - Bindings

extension EditorModel {
    func binding<T: Equatable>(_ kp: WritableKeyPath<DocumentState, T>, _ name: String) -> Binding<T> {
        Binding(
            get: { self.state[keyPath: kp] },
            set: { v in self.update(name, coalesce: "\(kp)") { $0[keyPath: kp] = v } }
        )
    }

    func colorBinding(_ kp: WritableKeyPath<DocumentState, RGBA>, _ name: String) -> Binding<Color> {
        Binding(
            get: { self.state[keyPath: kp].color },
            set: { c in self.update(name, coalesce: "\(kp)") { $0[keyPath: kp] = RGBA(nsColor: NSColor(c)) } }
        )
    }

    /// Edits the selected annotations' style, or the active tool's default when nothing is selected.
    /// Length values are presented in points and stored in source pixels.
    func styleBinding<T>(_ kp: WritableKeyPath<AnnotationStyle, T>, kind: AnnotationKind?, convert: ((T, Double) -> T)? = nil) -> Binding<T> {
        Binding(
            get: {
                if let a = self.selectedAnnotations.first {
                    let v = a.style[keyPath: kp]
                    return convert?(v, 1 / Double(self.pointScale)) ?? v
                }
                return self.toolStyle(kind ?? .rectangle)[keyPath: kp]
            },
            set: { v in
                if self.selection.isEmpty {
                    guard let kind else { return }
                    var s = self.toolStyle(kind)
                    s[keyPath: kp] = v
                    self.rememberToolStyle(s, for: kind)
                    return
                }
                let stored = convert?(v, Double(self.pointScale)) ?? v
                self.updateSelected("Change Style", coalesce: "style.\(kp)") { $0.style[keyPath: kp] = stored }
                for a in self.selectedAnnotations {
                    self.rememberToolStyle(a.style.scaled(by: 1 / Double(self.pointScale)), for: a.kind)
                }
            }
        )
    }

    func lengthBinding(_ kp: WritableKeyPath<AnnotationStyle, Double>, kind: AnnotationKind?) -> Binding<Double> {
        styleBinding(kp, kind: kind) { v, f in v * f }
    }

    func styleColorBinding(_ kp: WritableKeyPath<AnnotationStyle, RGBA>, kind: AnnotationKind?) -> Binding<Color> {
        let base = styleBinding(kp, kind: kind)
        return Binding(get: { base.wrappedValue.color }, set: { base.wrappedValue = RGBA(nsColor: NSColor($0)) })
    }
}

// MARK: - Reusable rows

/// A collapsible inspector group: quiet title, hairline separator, no boxes.
struct InspectorSection<Content: View>: View {
    let title: String
    @Binding var isExpanded: Bool
    let content: Content

    init(_ title: String, isExpanded: Binding<Bool>, @ViewBuilder content: () -> Content) {
        self.title = title
        _isExpanded = isExpanded
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.easeOut(duration: 0.15)) { isExpanded.toggle() }
            } label: {
                HStack {
                    Text(title)
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.text)
                        .lineLimit(1)
                    Spacer()
                    Image(systemName: "chevron.right")
                        .font(.system(size: 9, weight: .bold))
                        .foregroundStyle(Theme.tertiaryText)
                        .rotationEffect(.degrees(isExpanded ? 90 : 0))
                }
                .padding(.vertical, 11)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(title)
            .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
            if isExpanded {
                VStack(alignment: .leading, spacing: 12) { content }
                    .padding(.bottom, 16)
            }
            Rectangle().fill(Theme.hairline).frame(height: 1)
        }
        .padding(.horizontal, 16)
    }
}

/// Label above a full-width control, which fits the narrow inspector without truncation.
struct InspectorRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            configuration.label
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
            configuration.content
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct InspectorToggleStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack {
            configuration.label.foregroundStyle(Theme.text)
            Spacer()
            Toggle("", isOn: configuration.$isOn)
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.mini)
        }
    }
}

struct SliderRow: View {
    let title: String
    @Binding var value: Double
    let range: ClosedRange<Double>
    var suffix: String = ""
    var percent = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 2) {
                Text(title).font(.system(size: 11)).foregroundStyle(Theme.secondaryText)
                Spacer()
                TextField(title, value: percent ? Binding(get: { value * 100 }, set: { value = min(max($0 / 100, range.lowerBound), range.upperBound) }) : $value,
                          format: .number.precision(.fractionLength(0)))
                    .textFieldStyle(.plain)
                    .multilineTextAlignment(.trailing)
                    .monospacedDigit()
                    .frame(width: 36)
                    .accessibilityLabel("\(title) value")
                if !suffix.isEmpty || percent {
                    Text(percent ? "%" : suffix).foregroundStyle(Theme.tertiaryText)
                }
            }
            .font(.system(size: 11))
            Slider(value: $value, in: range)
                .accessibilityLabel(title)
        }
    }
}

struct SwatchRow: View {
    @Binding var color: Color
    let swatches: [RGBA]
    var supportsOpacity = false

    var body: some View {
        HStack(spacing: 6) {
            ForEach(swatches, id: \.self) { c in
                Button { color = c.color } label: {
                    Circle()
                        .fill(c.color)
                        .overlay(Circle().strokeBorder(.primary.opacity(0.15)))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Color \(c.hex)")
            }
            Spacer(minLength: 4)
            ColorPicker("Custom color", selection: $color, supportsOpacity: supportsOpacity).labelsHidden()
        }
    }
}

let annotationPalette: [RGBA] = ["#FF3B30", "#FF9500", "#FFCC00", "#34C759", "#007AFF", "#AF52DE", "#1C1C1E", "#FFFFFF"].map { RGBA(hex: $0)! }
let highlightPalette: [RGBA] = ["#FFD60A66", "#34C75966", "#FF2D9566", "#0A84FF55"].map { RGBA(hex: $0)! }

// MARK: - Annotation controls

struct AnnotationControls: View {
    let model: EditorModel
    let kinds: [AnnotationKind]

    private func has(_ ks: AnnotationKind...) -> Bool { kinds.contains { ks.contains($0) } }
    private var kind: AnnotationKind? { kinds.first }

    var body: some View {
        if has(.redaction) {
            Label("Redactions are fully opaque. Covered pixels are removed from copied and exported images.", systemImage: "eye.slash")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
        if has(.highlight), kinds.count == 1 {
            LabeledContent("Color") {
                SwatchRow(color: model.styleColorBinding(\.color, kind: kind), swatches: highlightPalette, supportsOpacity: true)
            }
        } else {
            LabeledContent(has(.text) && kinds.count == 1 ? "Text Color" : "Color") {
                SwatchRow(color: model.styleColorBinding(\.color, kind: kind), swatches: annotationPalette)
            }
        }
        if has(.pen, .arrow, .line, .rectangle, .ellipse) {
            SliderRow(title: "Width", value: model.lengthBinding(\.lineWidth, kind: kind), range: 1...30, suffix: "pt")
        }
        if has(.arrow) {
            SliderRow(title: "Arrowhead", value: model.styleBinding(\.arrowheadSize, kind: kind), range: 2...8)
        }
        if has(.rectangle, .ellipse) {
            Toggle("Outline", isOn: model.styleBinding(\.outlined, kind: kind))
            Toggle("Fill", isOn: model.styleBinding(\.filled, kind: kind))
            if model.styleBinding(\.filled, kind: kind).wrappedValue {
                LabeledContent("Fill Color") {
                    SwatchRow(color: model.styleColorBinding(\.fillColor, kind: kind), swatches: annotationPalette.map { $0.withAlpha(0.25) }, supportsOpacity: true)
                }
            }
        }
        if has(.rectangle) {
            SliderRow(title: "Corner Radius", value: model.lengthBinding(\.cornerRadius, kind: kind), range: 0...40, suffix: "pt")
        }
        if has(.text) {
            SliderRow(title: "Font Size", value: model.lengthBinding(\.fontSize, kind: kind), range: 8...120, suffix: "pt")
            LabeledContent("Weight") {
                Picker("Weight", selection: model.styleBinding(\.fontWeight, kind: kind)) {
                    ForEach(FontWeightChoice.allCases, id: \.self) { Text($0.rawValue.capitalized).tag($0) }
                }
                .labelsHidden()
            }
            LabeledContent("Alignment") {
                Picker("Alignment", selection: model.styleBinding(\.alignment, kind: kind)) {
                    Image(systemName: "text.alignleft").tag(TextAlign.left).accessibilityLabel("Left")
                    Image(systemName: "text.aligncenter").tag(TextAlign.center).accessibilityLabel("Center")
                    Image(systemName: "text.alignright").tag(TextAlign.right).accessibilityLabel("Right")
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            Toggle("Label Background", isOn: model.styleBinding(\.labelBackground, kind: kind))
            if model.styleBinding(\.labelBackground, kind: kind).wrappedValue {
                LabeledContent("Label Color") {
                    SwatchRow(color: model.styleColorBinding(\.fillColor, kind: kind), swatches: annotationPalette, supportsOpacity: true)
                }
            }
        }
        if has(.marker) {
            SliderRow(title: "Size", value: markerSize, range: 10...60, suffix: "pt")
            if kinds == [.marker], model.selection.count == 1, let a = model.selectedAnnotations.first {
                LabeledContent("Number") {
                    Stepper(value: Binding(get: { a.number }, set: { n in model.updateSelected("Change Number", coalesce: "number") { $0.number = max(0, n) } }), in: 0...999) {
                        TextField("Number", value: Binding(get: { a.number }, set: { n in model.updateSelected("Change Number", coalesce: "number") { $0.number = max(0, n) } }), format: .number)
                            .labelsHidden()
                            .frame(width: 44)
                    }
                }
            }
        }
        if !has(.redaction, .highlight, .marker) {
            SliderRow(title: "Opacity", value: model.styleBinding(\.opacity, kind: kind), range: 0.1...1, percent: true)
        }
        if model.selection.count == 1, let a = model.selectedAnnotations.first {
            GeometryFields(model: model, annotation: a)
        }
        if !model.selection.isEmpty {
            HStack {
                Button { model.bringForward() } label: { Label("Forward", systemImage: "square.2.layers.3d.top.filled") }
                    .help("Bring Forward (⌘])")
                Button { model.sendBackward() } label: { Label("Backward", systemImage: "square.2.layers.3d.bottom.filled") }
                    .help("Send Backward (⌘[)")
                Spacer()
                Button { model.duplicateSelection() } label: { Image(systemName: "plus.square.on.square") }
                    .help("Duplicate (⌘D)").accessibilityLabel("Duplicate")
                Button(role: .destructive) { model.deleteSelection() } label: { Image(systemName: "trash") }
                    .help("Delete (⌫)").accessibilityLabel("Delete")
            }
            .labelStyle(.iconOnly)
        }
    }

    /// Markers size from their font size; resizing keeps the circle centered.
    private var markerSize: Binding<Double> {
        let base = model.lengthBinding(\.fontSize, kind: kind)
        return Binding(get: { base.wrappedValue }, set: { v in
            base.wrappedValue = v
            let pointScale = Double(model.pointScale)
            model.updateSelected("Change Style", coalesce: "style.fontSize") { a in
                guard a.kind == .marker else { return }
                let d = v * pointScale * 1.6
                let c = CGPoint(x: a.rect.midX, y: a.rect.midY)
                a.rect = CGRect(x: c.x - d / 2, y: c.y - d / 2, width: d, height: d)
            }
        })
    }
}

/// Position and size of one object in source pixels, for precise and accessible editing.
struct GeometryFields: View {
    let model: EditorModel
    let annotation: Annotation

    var body: some View {
        let b = annotation.kind.isBoxShaped ? annotation.rect.standardized : annotation.bounds
        LabeledContent("Position") {
            HStack(spacing: 4) {
                field("X", b.minX) { v in move(dx: v - b.minX, dy: 0) }
                field("Y", b.minY) { v in move(dx: 0, dy: v - b.minY) }
            }
        }
        if annotation.kind.isBoxShaped {
            LabeledContent("Size") {
                HStack(spacing: 4) {
                    field("W", b.width) { v in resize(width: v, height: b.height) }
                    field("H", b.height) { v in resize(width: b.width, height: v) }
                }
            }
        }
    }

    private func field(_ label: String, _ value: CGFloat, _ set: @escaping (CGFloat) -> Void) -> some View {
        HStack(spacing: 2) {
            Text(label).foregroundStyle(.secondary)
            TextField(label, value: Binding(get: { Double(value.rounded()) }, set: { set(CGFloat($0)) }), format: .number.precision(.fractionLength(0)).grouping(.never))
                .labelsHidden()
                .frame(width: 52)
                .accessibilityLabel(label == "X" ? "X position" : label == "Y" ? "Y position" : label == "W" ? "Width" : "Height")
        }
    }

    private func move(dx: CGFloat, dy: CGFloat) {
        model.updateSelected("Move", coalesce: nil) { $0.translate(by: CGSize(width: dx, height: dy)) }
    }

    private func resize(width: CGFloat, height: CGFloat) {
        model.updateSelected("Resize", coalesce: nil) { a in
            let r = a.rect.standardized
            a.rect = CGRect(x: r.minX, y: r.minY, width: max(1, width), height: max(1, height))
        }
    }
}

struct ObjectList: View {
    let model: EditorModel

    var body: some View {
        let names = model.state.annotations.displayNames()
        ForEach(model.state.annotations.reversed()) { a in
            let selected = model.selection.contains(a.id)
            Button {
                if NSEvent.modifierFlags.contains(.shift) || NSEvent.modifierFlags.contains(.command) {
                    if selected { model.selection.remove(a.id) } else { model.selection.insert(a.id) }
                } else {
                    model.selection = [a.id]
                    model.tool = .select
                }
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: Tool.allCases.first { $0.kind == a.kind }?.symbol ?? "square")
                        .frame(width: 16)
                        .foregroundStyle(selected ? Color.accentColor : .secondary)
                    Text(names[a.id] ?? a.kind.displayName).lineLimit(1)
                    Spacer()
                    if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor).font(.caption) }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(names[a.id] ?? a.kind.displayName)
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}

// MARK: - Presets

struct PresetGrid: View {
    let model: EditorModel
    @ObservedObject private var store = PresetStore.shared
    @State private var thumbnails: [UUID: NSImage] = [:]
    @State private var showingSave = false
    @State private var newName = ""

    private var thumbnailKey: String {
        "\(model.id)-\(String(describing: model.state.crop))-\(store.all.map(\.id))-\(model.systemIsDark)"
    }

    var body: some View {
        LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 8), count: 3), spacing: 10) {
            ForEach(store.all) { preset in
                let isCurrent = model.state.style.matchesPreset(preset.style)
                Button { model.applyPreset(preset) } label: {
                    VStack(spacing: 4) {
                        ZStack {
                            if let image = thumbnails[preset.id] {
                                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                            } else {
                                Rectangle().fill(.quaternary)
                            }
                        }
                        .frame(height: 46)
                        .frame(maxWidth: .infinity)
                        .background(Checkerboard().opacity(preset.style.background.kind == .transparent ? 1 : 0))
                        .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                        .overlay(
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(isCurrent ? Color.accentColor : Color.primary.opacity(0.1), lineWidth: isCurrent ? 2 : 1)
                        )
                        HStack(spacing: 3) {
                            Text(preset.name).lineLimit(1)
                            if store.defaultPresetID == preset.id {
                                Image(systemName: "star.fill").font(.system(size: 8)).foregroundStyle(.secondary)
                                    .accessibilityLabel("Default")
                            }
                        }
                        .font(.system(size: 10))
                        .foregroundStyle(isCurrent ? Theme.text : Theme.secondaryText)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("\(preset.name) preset\(store.defaultPresetID == preset.id ? ", default" : "")")
                .accessibilityAddTraits(isCurrent ? .isSelected : [])
                .contextMenu {
                    Button("Set as Default") { store.setDefault(preset) }
                    Button("Duplicate") { store.duplicate(preset) }
                    if !preset.isBuiltIn {
                        Button("Rename…") { rename(preset) }
                        Divider()
                        Button("Delete", role: .destructive) { store.delete(preset) }
                    }
                }
            }
        }
        .padding(.vertical, 4)
        .task(id: thumbnailKey) { renderThumbnails() }

        Button("Save as Preset…") {
            newName = "My Preset"
            showingSave = true
        }
        .popover(isPresented: $showingSave, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                Text("New Preset").font(.headline)
                TextField("Name", text: $newName).frame(width: 220)
                Text("Saves background, frame, padding, corners, and shadow. Screenshots, annotations, and window titles aren't included.")
                    .font(.caption).foregroundStyle(.secondary).frame(width: 220, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                HStack {
                    Spacer()
                    Button("Cancel") { showingSave = false }.keyboardShortcut(.cancelAction)
                    Button("Save") { savePreset() }.keyboardShortcut(.defaultAction).disabled(newName.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }
            .padding(14)
        }
    }

    private func savePreset() {
        let style = model.state.style
        let asset = style.background.imageAsset.flatMap { name in model.backgroundAssets[name].map { (name, $0) } }
        let preset = store.add(name: newName.trimmingCharacters(in: .whitespaces), style: style, asset: asset)
        showingSave = false
        model.flash("Saved preset “\(preset.name)”")
    }

    private func rename(_ preset: Preset) {
        let alert = NSAlert()
        alert.messageText = "Rename Preset"
        let field = NSTextField(string: preset.name)
        field.frame = NSRect(x: 0, y: 0, width: 220, height: 24)
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        if alert.runModal() == .alertFirstButtonReturn, !field.stringValue.trimmingCharacters(in: .whitespaces).isEmpty {
            store.rename(preset, to: field.stringValue)
        }
    }

    private func renderThumbnails() {
        var result: [UUID: NSImage] = [:]
        for preset in store.all {
            var state = DocumentState(crop: model.state.crop, annotations: [], style: model.state.style.applying(preset.style))
            state.style.frame.title = ""
            var scene = model.scene(model.thumbnailSource, state: state)
            if scene.backgroundImage == nil, let asset = store.assetData(for: preset), let decoded = try? ImageCodec.decode(asset.data) {
                scene.backgroundImage = ImageCodec.downsample(decoded.image, maxPixelDimension: 400)
            }
            let scale = 260 / max(scene.geometry.canvasSize.width, scene.geometry.canvasSize.height)
            if let image = try? CompositionRenderer.render(scene, scale: scale) {
                result[preset.id] = NSImage(cgImage: image, size: NSSize(width: image.width, height: image.height))
            }
        }
        thumbnails = result
    }
}

struct Checkerboard: View {
    var body: some View {
        Canvas { ctx, size in
            let s: CGFloat = 5
            for row in 0..<Int(size.height / s + 1) {
                for col in 0..<Int(size.width / s + 1) where (row + col) % 2 == 0 {
                    ctx.fill(Path(CGRect(x: CGFloat(col) * s, y: CGFloat(row) * s, width: s, height: s)), with: .color(.gray.opacity(0.25)))
                }
            }
        }
    }
}

// MARK: - Background

struct BackgroundControls: View {
    let model: EditorModel

    private var bg: Background { model.state.style.background }

    var body: some View {
        Picker("Type", selection: Binding(get: { bg.kind }, set: setKind)) {
            Text("None").tag(BackgroundKind.transparent)
            Text("Color").tag(BackgroundKind.solid)
            Text("Gradient").tag(BackgroundKind.gradient)
            Text("Image").tag(BackgroundKind.image)
        }
        .pickerStyle(.segmented)
        .labelsHidden()

        switch bg.kind {
        case .transparent:
            Text("Transparent. PNG and Copy keep transparency; JPEG export fills it with a matte color.")
                .font(.caption).foregroundStyle(.secondary)
        case .solid:
            LabeledContent("Color") {
                SwatchRow(color: model.colorBinding(\.style.background.color, "Background Color"),
                          swatches: ["#FFFFFF", "#F2F2F4", "#E3E5E8", "#1C1C1E", "#0D111C", "#F5EBDD"].map { RGBA(hex: $0)! })
            }
            HexField(model: model)
        case .gradient:
            GradientControls(model: model)
        case .image:
            HStack {
                Button(bg.imageAsset == nil ? "Choose Image…" : "Replace Image…") { chooseImage() }
                Spacer()
            }
            Picker("Placement", selection: model.binding(\.style.background.imageFill, "Image Placement")) {
                Text("Fill").tag(true)
                Text("Fit").tag(false)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            SliderRow(title: "Blur", value: model.binding(\.style.background.imageBlur, "Background Blur"), range: 0...40)
            if !bg.imageFill {
                LabeledContent("Behind Image") {
                    ColorPicker("Behind Image", selection: model.colorBinding(\.style.background.color, "Background Color"), supportsOpacity: false)
                        .labelsHidden()
                }
            }
        }
    }

    private func setKind(_ kind: BackgroundKind) {
        if kind == .image, bg.imageAsset == nil {
            chooseImage()
            return
        }
        model.update("Background Type") {
            if $0.style.background.kind == .gradient, kind == .solid, let first = $0.style.background.stops.first {
                $0.style.background.color = first.color
            }
            $0.style.background.kind = kind
        }
    }

    private func chooseImage() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.png, .jpeg, .heic]
        panel.message = "Choose a background image. It's copied into the project."
        guard panel.runModal() == .OK, let url = panel.url, let data = try? Data(contentsOf: url) else { return }
        guard (try? ImageCodec.decode(data)) != nil else {
            model.flash("That image couldn't be read")
            return
        }
        model.setBackgroundImage(data: data, fileExtension: url.pathExtension.lowercased())
    }
}

struct HexField: View {
    let model: EditorModel
    @State private var text = ""

    var body: some View {
        LabeledContent("Hex") {
            TextField("Hex", text: $text)
                .labelsHidden()
                .font(.body.monospaced())
                .frame(width: 90)
                .onSubmit {
                    if let c = RGBA(hex: text) {
                        model.update("Background Color") { $0.style.background.color = c }
                    }
                    text = model.state.style.background.color.hex
                }
        }
        .onAppear { text = model.state.style.background.color.hex }
        .onChange(of: model.state.style.background.color) { _, c in text = c.hex }
    }
}

struct GradientControls: View {
    let model: EditorModel

    private var stops: [GradientStop] { model.state.style.background.stops }

    private static let swatches: [[String]] = [
        ["#F5F3EF", "#E9E6E0"], ["#1B2236", "#0D111C"], ["#8B96A8", "#5D6878"], ["#EBDFC9", "#D8C3A0"],
        ["#FFD9C2", "#F7A79A"], ["#E6DEFF", "#B9A8F0"], ["#5AB8E6", "#2D63C8"], ["#7FA685", "#2F5547"],
        ["#7B5CE0", "#3FA7D6", "#6DD3A8"],
    ]

    var body: some View {
        HStack(spacing: 5) {
            ForEach(Self.swatches, id: \.self) { colors in
                Button {
                    let g = Background.gradient(colors)
                    model.update("Gradient") { $0.style.background.stops = g.stops }
                } label: {
                    Circle()
                        .fill(LinearGradient(colors: colors.map { RGBA(hex: $0)!.color }, startPoint: .topLeading, endPoint: .bottomTrailing))
                        .overlay(Circle().strokeBorder(.primary.opacity(0.15)))
                        .frame(width: 18, height: 18)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Gradient \(colors.joined(separator: " to "))")
            }
        }
        ForEach(stops.indices, id: \.self) { i in
            LabeledContent("Stop \(i + 1)") {
                HStack {
                    ColorPicker("Stop \(i + 1) color", selection: stopColorBinding(i), supportsOpacity: true)
                        .labelsHidden()
                    Slider(value: stopBinding(i, \.location, "Gradient Stop", fallback: 0), in: 0...1)
                        .accessibilityLabel("Stop \(i + 1) position")
                    if stops.count > 2 {
                        Button { model.update("Remove Stop") { $0.style.background.stops.remove(at: i) } } label: { Image(systemName: "minus.circle") }
                            .buttonStyle(.borderless)
                            .accessibilityLabel("Remove stop \(i + 1)")
                    }
                }
            }
        }
        if stops.count < 4 {
            Button("Add Stop") {
                model.update("Add Stop") {
                    let last = $0.style.background.stops.last?.color ?? .white
                    $0.style.background.stops.append(GradientStop(last, 1))
                    let n = Double($0.style.background.stops.count - 1)
                    for j in $0.style.background.stops.indices { $0.style.background.stops[j].location = Double(j) / n }
                }
            }
        }
        SliderRow(title: "Angle", value: model.binding(\.style.background.angle, "Gradient Angle"), range: 0...360, suffix: "°")
    }

    private func stopColorBinding(_ i: Int) -> Binding<Color> {
        let rgba = stopBinding(i, \.color, "Gradient Color", fallback: RGBA(hex: "#FFFFFF")!)
        return Binding(get: { rgba.wrappedValue.color }, set: { rgba.wrappedValue = RGBA(nsColor: NSColor($0)) })
    }

    /// SwiftUI can read a row's binding after its stop was removed, so out-of-range indices are tolerated.
    private func stopBinding<T>(_ i: Int, _ kp: WritableKeyPath<GradientStop, T>, _ name: String, fallback: T) -> Binding<T> {
        Binding(
            get: {
                let stops = model.state.style.background.stops
                return stops.indices.contains(i) ? stops[i][keyPath: kp] : fallback
            },
            set: { v in
                model.update(name, coalesce: "stop\(i).\(kp)") {
                    guard $0.style.background.stops.indices.contains(i) else { return }
                    $0.style.background.stops[i][keyPath: kp] = v
                }
            }
        )
    }
}

// MARK: - Frame

struct FrameControls: View {
    let model: EditorModel

    private var frame: WindowFrame { model.state.style.frame }

    var body: some View {
        Picker("Style", selection: Binding(get: { frame.style }, set: { style in
            model.update("Frame Style") {
                if $0.style.frame.style == .none || style == .none || $0.style.frame.barHeight == $0.style.frame.style.defaultBarHeight {
                    $0.style.frame.barHeight = style.defaultBarHeight
                }
                $0.style.frame.style = style
            }
        })) {
            ForEach(FrameStyle.allCases, id: \.self) { Text($0.displayName).tag($0) }
        }
        .pickerStyle(.segmented)
        .labelsHidden()

        if frame.style != .none {
            LabeledContent("Appearance") {
                Picker("Appearance", selection: model.binding(\.style.frame.appearance, "Frame Appearance")) {
                    Text("Light").tag(FrameAppearance.light)
                    Text("Dark").tag(FrameAppearance.dark)
                    Text("Auto").tag(FrameAppearance.system)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
            }
            LabeledContent("Title") {
                TextField("Title", text: model.binding(\.style.frame.title, "Window Title"), prompt: Text("Untitled"))
                    .labelsHidden()
            }
            Toggle("Show Title", isOn: model.binding(\.style.frame.showTitle, "Show Title"))
            if frame.style == .macOS {
                Toggle("Window Controls", isOn: model.binding(\.style.frame.showTrafficLights, "Window Controls"))
            }
            SliderRow(title: "Bar Height", value: model.binding(\.style.frame.barHeight, "Bar Height"), range: WindowFrame.barHeightRange, suffix: "pt")
        } else if model.source.captureKind == .window {
            Text("Captured windows keep their own title bar. Crop it out first if you add a frame.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}

// MARK: - Layout

struct LayoutControls: View {
    let model: EditorModel

    private var layout: LayoutSettings { model.state.style.layout }

    var body: some View {
        SliderRow(title: layout.paddingLinked ? "Padding" : "Horizontal", value: model.binding(\.style.layout.paddingX, "Padding"), range: 0...240, suffix: "pt")
        if !layout.paddingLinked {
            SliderRow(title: "Vertical", value: model.binding(\.style.layout.paddingY, "Padding"), range: 0...240, suffix: "pt")
        }
        Toggle("Separate X and Y", isOn: Binding(get: { !layout.paddingLinked }, set: { separate in
            model.update("Padding") {
                $0.style.layout.paddingLinked = !separate
                if separate { $0.style.layout.paddingY = $0.style.layout.paddingX }
            }
        }))

        SliderRow(title: "Corner Radius", value: model.binding(\.style.layout.cornerRadius, "Corner Radius"), range: 0...40, suffix: "pt")

        LabeledContent("Shadow") {
            Picker("Shadow", selection: model.binding(\.style.layout.shadow.kind, "Shadow")) {
                ForEach(ShadowKind.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }
        if layout.shadow.kind == .custom {
            SliderRow(title: "Opacity", value: model.binding(\.style.layout.shadow.opacity, "Shadow"), range: 0...1, percent: true)
            SliderRow(title: "Blur", value: model.binding(\.style.layout.shadow.blur, "Shadow"), range: 0...120, suffix: "pt")
            SliderRow(title: "Offset", value: model.binding(\.style.layout.shadow.offsetY, "Shadow"), range: -40...80, suffix: "pt")
        }
        Toggle("Border", isOn: model.binding(\.style.layout.border, "Border"))

        LabeledContent("Canvas") {
            Picker("Canvas", selection: model.binding(\.style.layout.canvasMode, "Canvas Size")) {
                ForEach(CanvasMode.allCases, id: \.self) { Text($0.displayName).tag($0) }
            }
            .labelsHidden()
        }
        if layout.canvasMode == .custom {
            LabeledContent("Size") {
                HStack(spacing: 4) {
                    TextField("Width", value: model.binding(\.style.layout.customWidth, "Canvas Size"), format: .number.grouping(.never))
                        .labelsHidden().frame(width: 60)
                    Text("×").foregroundStyle(.secondary)
                    TextField("Height", value: model.binding(\.style.layout.customHeight, "Canvas Size"), format: .number.grouping(.never))
                        .labelsHidden().frame(width: 60)
                    Text("px").foregroundStyle(.secondary)
                }
            }
        }
        LabeledContent("Alignment") {
            AlignmentGrid(selection: model.binding(\.style.layout.alignment, "Alignment"))
        }
        if let issue = model.geometry.issue {
            Label(issue, systemImage: "exclamationmark.triangle")
                .font(.caption)
                .foregroundStyle(.orange)
        }
    }
}

struct AlignmentGrid: View {
    @Binding var selection: Int
    private let names = ["Top Left", "Top", "Top Right", "Left", "Center", "Right", "Bottom Left", "Bottom", "Bottom Right"]

    var body: some View {
        Grid(horizontalSpacing: 3, verticalSpacing: 3) {
            ForEach(0..<3) { row in
                GridRow {
                    ForEach(0..<3) { col in
                        let i = row * 3 + col
                        Button { selection = i } label: {
                            RoundedRectangle(cornerRadius: 3)
                                .fill(selection == i ? Color.accentColor : Color.primary.opacity(0.12))
                                .frame(width: 16, height: 12)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel(names[i])
                        .accessibilityAddTraits(selection == i ? .isSelected : [])
                    }
                }
            }
        }
    }
}
