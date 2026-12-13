import AppKit
import StudioCore
import SwiftUI

/// The floating thumbnail shown after a capture, like the one macOS shows: click to edit,
/// drag it into another app, or let it slide away. It never activates the app, so it also
/// appears over full-screen apps without switching Spaces.
@MainActor
final class CapturePreviewController {
    static let shared = CapturePreviewController()
    private var panel: NSPanel?
    private var dismissWork: DispatchWorkItem?
    private static let lifetime: TimeInterval = 6
    private static let margin: CGFloat = 20

    func show(image: CGImage, model: EditorModel, copied: CopyAfterCapture) {
        dismiss(animated: false)
        let thumb = NSImage(cgImage: ImageCodec.downsample(image, maxPixelDimension: 480), size: .zero)
        let view = CapturePreviewView(
            image: thumb,
            caption: copied == .none ? "Saved to Library" : "Copied · Saved to Library",
            onEdit: { [weak self] in
                self?.dismiss(animated: false)
                AppController.shared.open(model)
            },
            onCopy: { [weak self] in
                ExportService.retrying("Couldn't copy the screenshot") { try ExportService.writeToPasteboard(image) }
                self?.dismiss(animated: true)
            },
            onClose: { [weak self] in self?.dismiss(animated: true) },
            onDrag: { [weak self] in
                self?.cancelTimer()
                return (try? ExportService.dragProvider(image: image)) ?? NSItemProvider()
            },
            onHover: { [weak self] hovering in hovering ? self?.cancelTimer() : self?.scheduleDismiss() }
        )
        let host = NSHostingView(rootView: view)
        host.frame.size = host.fittingSize

        let panel = NSPanel(contentRect: CGRect(origin: .zero, size: host.frame.size),
                            styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        panel.isOpaque = false
        panel.backgroundColor = .clear
        panel.hasShadow = false
        panel.level = .statusBar
        panel.hidesOnDeactivate = false
        panel.isReleasedWhenClosed = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        panel.contentView = host
        panel.setAccessibilityLabel("Screenshot preview")

        let mouse = NSEvent.mouseLocation
        let screen = NSScreen.screens.first { $0.frame.contains(mouse) } ?? NSScreen.main ?? NSScreen.screens[0]
        let visible = screen.visibleFrame
        let target = CGPoint(x: visible.maxX - host.frame.width - Self.margin, y: visible.minY + Self.margin)
        // Order the panel in on the screen itself. A window that first appears off every display isn't
        // placed in that display's full-screen Space, so the slide starts on screen, faded out.
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        panel.setFrameOrigin(reduceMotion ? target : CGPoint(x: target.x + Self.margin, y: target.y))
        panel.alphaValue = 0
        panel.orderFrontRegardless()
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = reduceMotion ? 0.15 : 0.28
            ctx.timingFunction = CAMediaTimingFunction(controlPoints: 0.2, 0.9, 0.25, 1)
            panel.animator().alphaValue = 1
            if !reduceMotion { panel.animator().setFrameOrigin(target) }
        }
        self.panel = panel
        scheduleDismiss()
    }

    private func scheduleDismiss() {
        cancelTimer()
        let work = DispatchWorkItem { [weak self] in self?.dismiss(animated: true) }
        dismissWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + Self.lifetime, execute: work)
    }

    private func cancelTimer() {
        dismissWork?.cancel()
        dismissWork = nil
    }

    func dismiss(animated: Bool) {
        cancelTimer()
        guard let panel else { return }
        self.panel = nil
        guard animated else {
            panel.orderOut(nil)
            return
        }
        let reduceMotion = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.22
            if reduceMotion {
                panel.animator().alphaValue = 0
            } else {
                var origin = panel.frame.origin
                origin.x = (panel.screen?.frame.maxX ?? origin.x + panel.frame.width) + 8
                panel.animator().setFrameOrigin(origin)
            }
        }, completionHandler: { panel.orderOut(nil) })
    }
}

private struct CapturePreviewView: View {
    let image: NSImage
    let caption: String
    let onEdit: () -> Void
    let onCopy: () -> Void
    let onClose: () -> Void
    let onDrag: () -> NSItemProvider
    let onHover: (Bool) -> Void
    @State private var hovering = false

    private var thumbSize: CGSize {
        let maxW: CGFloat = 220, maxH: CGFloat = 150
        let s = image.size
        let k = min(maxW / max(s.width, 1), maxH / max(s.height, 1))
        return CGSize(width: max(80, (s.width * k).rounded()), height: max(50, (s.height * k).rounded()))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
                .aspectRatio(contentMode: .fill)
                .frame(width: thumbSize.width, height: thumbSize.height)
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 6, style: .continuous).strokeBorder(Theme.hairline))
                .overlay {
                    if hovering {
                        // Narrow screenshots leave no room for labels; fall back to icons rather than wrapping.
                        ViewThatFits(in: .horizontal) {
                            previewButtons(iconOnly: false)
                            previewButtons(iconOnly: true)
                        }
                        .padding(4)
                        .transition(.opacity)
                    }
                }
                .contentShape(Rectangle())
                .onTapGesture(perform: onEdit)
                .onDrag(onDrag)
            HStack(spacing: 5) {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green)
                Text(caption).foregroundStyle(Theme.secondaryText)
            }
            .font(.system(size: 11, weight: .medium))
            .padding(.horizontal, 2)
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(Theme.hairline))
        .overlay(alignment: .topLeading) {
            if hovering {
                Button(action: onClose) {
                    Image(systemName: "xmark")
                        .font(.system(size: 9, weight: .bold))
                        .frame(width: 20, height: 20)
                        .background(.regularMaterial, in: Circle())
                        .overlay(Circle().strokeBorder(Theme.hairline))
                }
                .buttonStyle(.plain)
                .offset(x: -6, y: -6)
                .accessibilityLabel("Dismiss preview")
            }
        }
        .shadow(color: .black.opacity(0.18), radius: 16, y: 6)
        .padding(14)
        .onHover { h in
            withAnimation(.easeOut(duration: 0.12)) { hovering = h }
            onHover(h)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Screenshot preview. Click to edit.")
    }

    private func previewButtons(iconOnly: Bool) -> some View {
        HStack(spacing: 6) {
            PreviewButton(title: "Edit", symbol: "pencil.tip", iconOnly: iconOnly, action: onEdit)
            PreviewButton(title: "Copy", symbol: "doc.on.doc", iconOnly: iconOnly, action: onCopy)
        }
    }
}

private struct PreviewButton: View {
    let title: String
    let symbol: String
    let iconOnly: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Group {
                if iconOnly { Image(systemName: symbol) } else { Label(title, systemImage: symbol) }
            }
            .font(.system(size: 12, weight: .semibold))
            .lineLimit(1)
            .fixedSize()
            .padding(.horizontal, iconOnly ? 8 : 10)
            .padding(.vertical, 6)
            .background(.thickMaterial, in: Capsule())
            .overlay(Capsule().strokeBorder(Theme.hairline))
        }
        .buttonStyle(.plain)
        .help(title)
        .accessibilityLabel(title)
    }
}
