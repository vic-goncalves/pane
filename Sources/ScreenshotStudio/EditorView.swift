import StudioCore
import SwiftUI

struct EditorView: View {
    @Bindable var model: EditorModel
    let document: ProjectDocument
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        VStack(spacing: 0) {
            ZStack(alignment: .top) {
                // Only the canvas is rebuilt per screenshot; the toolbar and inspector update in place.
                CanvasRepresentable(model: model)
                    .id(ObjectIdentifier(model))
                    .accessibilityLabel("Composition canvas")
                Group {
                    if model.cropMode {
                        CropBar(model: model)
                    } else if model.compareOriginal {
                        CompareBadge(model: model)
                    } else {
                        AnnotationToolbar(model: model)
                    }
                }
                .padding(.top, 12)
            }
            .overlay(alignment: .bottom) {
                if let toast = model.toast {
                    Text(toast)
                        .font(.callout.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 7)
                        .background(.regularMaterial, in: Capsule())
                        .overlay(Capsule().strokeBorder(.separator))
                        .padding(.bottom, 16)
                        .transition(reduceMotion ? .opacity : .move(edge: .bottom).combined(with: .opacity))
                        .accessibilityAddTraits(.updatesFrequently)
                }
            }
            .animation(reduceMotion ? nil : .easeOut(duration: 0.18), value: model.toast)
            Divider()
            FooterBar(model: model)
        }
        .inspector(isPresented: $model.showInspector) {
            InspectorView(model: model)
                .inspectorColumnWidth(min: 260, ideal: 288, max: 360)
        }
        .toolbar { toolbarContent }
    }

    private var canUndo: Bool {
        _ = model.undoTick
        return document.undoManager?.canUndo ?? false
    }

    private var canRedo: Bool {
        _ = model.undoTick
        return document.undoManager?.canRedo ?? false
    }

    @ToolbarContentBuilder
    private var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .navigation) {
            Button { AppController.shared.showLibrary() } label: { Label("Library", systemImage: "chevron.left") }
                .help("Back to the library (⇧⌘L)")
        }

        ToolbarItemGroup(placement: .navigation) {
            Button { document.undoManager?.undo() } label: { Label("Undo", systemImage: "arrow.uturn.backward") }
                .disabled(!canUndo)
                .help("Undo (⌘Z)")
            Button { document.undoManager?.redo() } label: { Label("Redo", systemImage: "arrow.uturn.forward") }
                .disabled(!canRedo)
                .help("Redo (⇧⌘Z)")
        }

        ToolbarItemGroup(placement: .primaryAction) {
            Button { document.toggleCrop(nil) } label: { Label("Crop", systemImage: "crop") }
                .help("Crop the screenshot (C)")
                .disabled(model.compareOriginal)
            Button { document.exportImage(nil) } label: { Label("Export", systemImage: "square.and.arrow.up") }
                .help("Export… (⇧⌘E)")
        }

        ToolbarItem(placement: .primaryAction) {
            Button { document.copyImage(nil) } label: {
                Label("Copy Image", systemImage: "doc.on.doc").labelStyle(.titleAndIcon)
            }
            .buttonStyle(.borderedProminent)
            .help("Copy the finished image (⇧⌘C)")
        }

        ToolbarItem(placement: .primaryAction) {
            Button { model.showInspector.toggle() } label: { Label("Style", systemImage: "paintbrush") }
                .help("Show or hide style options (⌥⌘I)")
        }
    }
}

struct AnnotationToolbar: View {
    @Bindable var model: EditorModel

    /// Whose style the quick controls edit: the selection, or the active drawing tool.
    private var styleKind: AnnotationKind? {
        let kind = model.selectedAnnotations.first?.kind ?? model.tool.kind
        return kind == .redaction ? nil : kind
    }

    var body: some View {
        HStack(spacing: 2) {
            ForEach(Tool.allCases) { tool in
                if tool == .pen || tool == .text || tool == .redaction { Divider().frame(height: 18).padding(.horizontal, 3) }
                ToolButton(tool: tool, isSelected: model.tool == tool) {
                    model.tool = tool
                    if tool != .select { model.selection = [] }
                }
            }
            if let kind = styleKind {
                Divider().frame(height: 18).padding(.horizontal, 3)
                QuickColorButton(model: model, kind: kind)
                if let sizes = QuickSizeButton.sizes(for: kind) {
                    QuickSizeButton(model: model, kind: kind, sizes: sizes)
                }
            }
        }
        .padding(5)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.8)))
        .shadow(color: .black.opacity(0.08), radius: 6, y: 2)
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Annotation tools")
    }
}

struct QuickColorButton: View {
    let model: EditorModel
    let kind: AnnotationKind
    @State private var open = false

    var body: some View {
        let color = model.styleColorBinding(\.color, kind: kind)
        let palette = kind == .highlight ? highlightPalette : annotationPalette
        Button { open.toggle() } label: {
            Circle()
                .fill(color.wrappedValue)
                .overlay(Circle().strokeBorder(.primary.opacity(0.18)))
                .frame(width: 18, height: 18)
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("Color")
        .accessibilityLabel("Color")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 10) {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(24), spacing: 8), count: 4), spacing: 8) {
                    ForEach(palette, id: \.self) { c in
                        Button {
                            color.wrappedValue = c.color
                            open = false
                        } label: {
                            Circle()
                                .fill(c.color)
                                .overlay(Circle().strokeBorder(.primary.opacity(0.18)))
                                .overlay {
                                    if RGBA(nsColor: NSColor(color.wrappedValue)).hex == c.hex {
                                        Circle().strokeBorder(Color.accentColor, lineWidth: 2).padding(-3)
                                    }
                                }
                                .frame(width: 22, height: 22)
                        }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Color \(c.hex)")
                    }
                }
                Divider()
                ColorPicker("Custom…", selection: color, supportsOpacity: kind == .highlight)
                    .font(.callout)
            }
            .padding(12)
        }
    }
}

/// Three sizes cover nearly every annotation; exact values stay in the inspector.
struct QuickSizeButton: View {
    let model: EditorModel
    let kind: AnnotationKind
    let sizes: [(name: String, value: Double)]
    @State private var open = false

    static func sizes(for kind: AnnotationKind) -> [(name: String, value: Double)]? {
        switch kind {
        case .pen, .arrow, .line, .rectangle, .ellipse: [("Thin", 2), ("Medium", 4), ("Thick", 8)]
        case .text: [("Small", 14), ("Medium", 20), ("Large", 32)]
        default: nil
        }
    }

    private var keyPath: WritableKeyPath<AnnotationStyle, Double> { kind == .text ? \.fontSize : \.lineWidth }

    var body: some View {
        let value = model.lengthBinding(keyPath, kind: kind)
        Button { open.toggle() } label: {
            Image(systemName: kind == .text ? "textformat.size" : "lineweight")
                .font(.system(size: 14))
                .frame(width: 30, height: 26)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(kind == .text ? "Text size" : "Line width")
        .accessibilityLabel(kind == .text ? "Text size" : "Line width")
        .popover(isPresented: $open, arrowEdge: .bottom) {
            VStack(spacing: 2) {
                ForEach(sizes, id: \.name) { size in
                    let selected = abs(value.wrappedValue - size.value) < 0.5
                    Button {
                        value.wrappedValue = size.value
                        open = false
                    } label: {
                        HStack(spacing: 10) {
                            if kind == .text {
                                Text("Aa").font(.system(size: min(size.value, 22), weight: .medium)).frame(width: 36)
                            } else {
                                Capsule().frame(width: 36, height: size.value)
                            }
                            Text(size.name)
                            Spacer()
                            if selected { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
                        }
                        .padding(.horizontal, 8)
                        .frame(width: 150, height: 30)
                        .background(selected ? Color.accentColor.opacity(0.1) : .clear, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
            .padding(6)
        }
    }
}

struct ToolButton: View {
    let tool: Tool
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: tool.symbol)
                .font(.system(size: 14, weight: .regular))
                .frame(width: 30, height: 26)
                .foregroundStyle(isSelected ? Color.accentColor : Color.primary)
                .background(isSelected ? Color.accentColor.opacity(0.16) : .clear, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(tool.title) (\(tool.key.uppercased()))")
        .accessibilityLabel(tool.title)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }
}

struct CropBar: View {
    let model: EditorModel

    var body: some View {
        HStack(spacing: 10) {
            Label("Crop", systemImage: "crop").font(.callout.weight(.semibold)).padding(.leading, 6)
            Text("Drag the handles. Annotations outside are hidden, not deleted.")
                .font(.callout).foregroundStyle(.secondary)
            Button("Reset") { model.cropDraft = CGRect(origin: .zero, size: model.source.pixelSize) }
            Button("Cancel") { model.cropMode = false }
                .keyboardShortcut(.cancelAction)
            Button("Done") { model.applyCrop() }
                .keyboardShortcut(.defaultAction)
        }
        .controlSize(.small)
        .padding(6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.8)))
    }
}

struct CompareBadge: View {
    let model: EditorModel

    var body: some View {
        HStack(spacing: 8) {
            Text("Original screenshot").font(.callout.weight(.semibold))
            Button("Back to Edit") { model.compareOriginal = false }.controlSize(.small)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(.separator.opacity(0.8)))
    }
}

struct FooterBar: View {
    let model: EditorModel

    var body: some View {
        let g = model.geometry
        let size = CompositionLayout.outputSize(for: g, scale: 1)
        HStack(spacing: 12) {
            Text("\(size.width) × \(size.height) px")
                .monospacedDigit()
                .accessibilityLabel("Output size \(size.width) by \(size.height) pixels")
            if model.state.crop != nil {
                Text("Cropped").foregroundStyle(.tertiary)
            }
            Spacer()
            Menu {
                Button("Zoom to Fit") {
                    model.zoom = nil
                    model.pan = .zero
                }
                Divider()
                ForEach([0.5, 1, 2], id: \.self) { z in
                    Button("\(Int(z * 100))%") {
                        model.pan = .zero
                        model.zoom = z
                    }
                }
            } label: {
                Text("\(Int((model.displayZoom * 100).rounded()))%").monospacedDigit()
            }
            .menuStyle(.borderlessButton)
            .fixedSize()
            .help("Zoom (⌘+, ⌘−, ⌘0 to fit)")
            .accessibilityLabel("Zoom \(Int((model.displayZoom * 100).rounded())) percent")
            Divider().frame(height: 12)
            HStack(spacing: 4) {
                Image(systemName: "hand.draw")
                Text("Drag Image")
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 2)
            .background(.quaternary.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
            .onDrag { ExportService.dragProvider(model) }
            .help("Drag the finished image into another app")
            .accessibilityLabel("Drag finished image")
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 12)
        .frame(height: 26)
    }
}
