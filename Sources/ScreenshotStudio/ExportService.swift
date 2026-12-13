import AppKit
import StudioCore
import SwiftUI
import UniformTypeIdentifiers

/// Copy, export, and drag of the rendered composition. Everything here renders fresh from the
/// full-resolution source and vector annotations; no project data ever goes into the output.
@MainActor
enum ExportService {
    static func defaultFileName(_ format: ExportFormat) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd-HHmmss"
        return "Screenshot-\(f.string(from: Date())).\(format.fileExtension)"
    }

    static func copyImage(_ model: EditorModel) {
        retrying("Couldn't copy the image") {
            let image = try CompositionRenderer.render(model.scene(), scale: 1)
            try writeToPasteboard(image)
            model.flash("Copied image")
        }
    }

    static func writeToPasteboard(_ image: CGImage) throws {
        let png = try ImageCodec.pngData(image)
        let item = NSPasteboardItem()
        item.setData(png, forType: .png)
        if let tiff = NSBitmapImageRep(cgImage: image).tiffRepresentation { item.setData(tiff, forType: .tiff) }
        let pb = NSPasteboard.general
        pb.clearContents()
        guard pb.writeObjects([item]) else { throw CocoaError(.fileWriteUnknown) }
    }

    /// Writes a rendered PNG to a temporary file for dragging into other apps.
    static func dragProvider(_ model: EditorModel) -> NSItemProvider {
        do {
            return try dragProvider(image: CompositionRenderer.render(model.scene(), scale: 1))
        } catch {
            model.flash("Couldn't prepare the image")
            return NSItemProvider()
        }
    }

    static func dragProvider(image: CGImage) throws -> NSItemProvider {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("drag-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(defaultFileName(.png))
        try ImageCodec.pngData(image).write(to: url, options: .atomic)
        return NSItemProvider(contentsOf: url) ?? NSItemProvider()
    }

    static func presentExportPanel(_ model: EditorModel, window: NSWindow) {
        let options = ExportOptions(model: model)
        let panel = NSSavePanel()
        panel.title = "Export Image"
        panel.prompt = "Export"
        panel.canCreateDirectories = true
        panel.isExtensionHidden = false
        panel.allowedContentTypes = [options.format == .png ? .png : .jpeg]
        panel.nameFieldStringValue = defaultFileName(options.format)
        let accessory = NSHostingView(rootView: ExportAccessoryView(options: options))
        accessory.frame.size = accessory.fittingSize
        panel.accessoryView = accessory
        options.onFormatChange = { [weak panel] format in
            guard let panel else { return }
            panel.allowedContentTypes = [format == .png ? .png : .jpeg]
            let base = (panel.nameFieldStringValue as NSString).deletingPathExtension
            panel.nameFieldStringValue = "\(base).\(format.fileExtension)"
            accessory.frame.size = accessory.fittingSize
        }
        panel.beginSheetModal(for: window) { response in
            guard response == .OK, let url = panel.url else { return }
            MainActor.assumeIsolated { write(model, options: options, to: url) }
        }
    }

    static func write(_ model: EditorModel, options: ExportOptions, to url: URL) {
        model.exportSettings = options.settings
        retrying("Couldn't export the image") {
            let image = try model.renderExport(scale: options.scale)
            let data = options.format == .png
                ? try ImageCodec.pngData(image)
                : try ImageCodec.jpegData(image, quality: options.quality)
            try data.write(to: url, options: .atomic)
            model.flash("Exported \(url.lastPathComponent)")
        }
    }

    /// Runs an output operation, offering Retry on failure. The document is never touched by a failed write.
    static func retrying(_ title: String, _ body: () throws -> Void) {
        while true {
            do {
                try body()
                return
            } catch {
                let alert = NSAlert()
                alert.messageText = title
                alert.informativeText = error.localizedDescription + "\n\nYour document hasn't changed."
                alert.addButton(withTitle: "Try Again")
                alert.addButton(withTitle: "Cancel")
                if alert.runModal() != .alertFirstButtonReturn { return }
            }
        }
    }
}

@MainActor
final class ExportOptions: ObservableObject {
    enum SizeChoice: String, CaseIterable, Identifiable {
        case half, native, double, custom
        var id: String { rawValue }
        var title: String {
            switch self {
            case .half: "50%"
            case .native: "Native"
            case .double: "200%"
            case .custom: "Custom Width"
            }
        }
    }

    @Published var format: ExportFormat { didSet { onFormatChange?(format) } }
    @Published var quality: Double
    @Published var matte: Color
    @Published var sizeChoice: SizeChoice = .native
    @Published var customWidth: Int

    let geometry: CompositionGeometry
    let hasTransparency: Bool
    var onFormatChange: ((ExportFormat) -> Void)?

    init(model: EditorModel) {
        let s = model.exportSettings
        format = s.format
        quality = s.jpegQuality
        matte = Color(cgColor: s.matte.cgColor)
        geometry = model.geometry
        customWidth = Int(model.geometry.canvasSize.width)
        hasTransparency = model.state.style.background.kind == .transparent || model.state.style.layout.cornerRadius > 0
    }

    var scale: CGFloat {
        switch sizeChoice {
        case .half: 0.5
        case .native: 1
        case .double: 2
        case .custom: CGFloat(max(customWidth, 1)) / geometry.canvasSize.width
        }
    }

    var outputSize: (width: Int, height: Int) { CompositionLayout.outputSize(for: geometry, scale: scale) }

    var enlargesPixels: Bool { geometry.imageScale * scale > 1.001 }

    var exceedsBudget: Bool { outputSize.width * outputSize.height > CompositionRenderer.maxExportPixels }

    var settings: ExportSettings {
        ExportSettings(format: format, jpegQuality: quality, matte: RGBA(nsColor: NSColor(matte)), scale: scale)
    }
}

struct ExportAccessoryView: View {
    @ObservedObject var options: ExportOptions

    var body: some View {
        Form {
            Picker("Format", selection: $options.format) {
                Text("PNG").tag(ExportFormat.png)
                Text("JPEG").tag(ExportFormat.jpeg)
            }
            .pickerStyle(.segmented)
            .fixedSize()

            if options.format == .jpeg {
                LabeledContent("Quality") {
                    HStack {
                        Slider(value: $options.quality, in: 0.4...1).frame(width: 160)
                        Text("\(Int(options.quality * 100))%").monospacedDigit().frame(width: 40, alignment: .trailing)
                    }
                }
                if options.hasTransparency {
                    ColorPicker("Matte", selection: $options.matte, supportsOpacity: false)
                        .help("JPEG has no transparency, so transparent areas are filled with this color.")
                }
            }

            Picker("Size", selection: $options.sizeChoice) {
                ForEach(ExportOptions.SizeChoice.allCases) { Text($0.title).tag($0) }
            }
            .fixedSize()
            if options.sizeChoice == .custom {
                LabeledContent("Width") {
                    HStack {
                        TextField("Width", value: $options.customWidth, format: .number.grouping(.never))
                            .frame(width: 80)
                            .labelsHidden()
                        Text("px, height follows aspect ratio").foregroundStyle(.secondary)
                    }
                }
            }
            LabeledContent("Output") {
                Text("\(options.outputSize.width) × \(options.outputSize.height) px").monospacedDigit()
            }
            if options.exceedsBudget {
                Label("Larger than the 40-megapixel limit. Choose a smaller size.", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.orange)
            } else if options.enlargesPixels {
                Label("This enlarges screenshot pixels. Upscaling doesn't add detail.", systemImage: "info.circle")
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
        .frame(width: 420)
    }
}

extension RGBA {
    init(nsColor: NSColor) {
        let c = nsColor.usingColorSpace(.sRGB) ?? .black
        self.init(Double(c.redComponent), Double(c.greenComponent), Double(c.blueComponent), Double(c.alphaComponent))
    }

    var color: Color { Color(cgColor: cgColor) }
}
