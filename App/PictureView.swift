import AppKit
import QuartzCore
import SwiftUI
import WaveCore
import WavePlayers
import WaveScene

/// The live picture.
struct PictureView: NSViewRepresentable {
    let model: AppModel

    func makeNSView(context: Context) -> PictureNSView { PictureNSView(model: model) }
    func updateNSView(_ view: PictureNSView, context: Context) {}
}

/// Each time the screen refreshes, it asks what is being heard and draws that, unless it is there already. Only the
/// newest position is ever asked for, so a slow step, after a seek for one, leaves nothing queued behind it.
final class PictureNSView: NSView {
    private let model: AppModel
    private let metalLayer = CAMetalLayer()
    private let renderer: SceneRenderer?
    private var link: CADisplayLink?
    /// The `directorNumber` that the renderer was prepared with.
    private var prepared = 0
    private var lettering: SceneSettings?
    private var drawnFrame = -1
    /// Set when something other than the frame has changed.
    private var isStale = true

    init(model: AppModel) {
        self.model = model
        let device = MTLCreateSystemDefaultDevice()
        renderer = device.flatMap { try? SceneRenderer(device: $0) }
        super.init(frame: .zero)
        metalLayer.device = device
        metalLayer.pixelFormat = SceneRenderer.pixelFormat
        // What the renderer writes are sRGB values.
        metalLayer.colorspace = CGColorSpace(name: CGColorSpace.sRGB)
        wantsLayer = true
        setAccessibilityElement(true)
        setAccessibilityRole(.image)
        setAccessibilityLabel("Picture of the song")
    }

    @available(*, unavailable) required init?(coder: NSCoder) { fatalError("Made in code only") }

    override func makeBackingLayer() -> CALayer { metalLayer }

    // Clicking the picture takes the keys back from a text field.
    override var acceptsFirstResponder: Bool { true }
    override var focusRingType: NSFocusRingType {
        get { .none }
        set {}
    }
    override func mouseDown(with event: NSEvent) { window?.makeFirstResponder(nil) }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        link?.invalidate()
        link = nil
        NotificationCenter.default.removeObserver(self)
        guard let window else { return }
        link = displayLink(target: self, selector: #selector(refresh))
        // In every mode, so that it goes on while a slider is being dragged.
        link?.add(to: .main, forMode: .common)
        NotificationCenter.default.addObserver(
            self, selector: #selector(visibilityChanged), name: NSWindow.didChangeOcclusionStateNotification,
            object: window)
    }

    override func layout() {
        super.layout()
        resize()
    }

    override func viewDidChangeBackingProperties() {
        super.viewDidChangeBackingProperties()
        resize()
    }

    private func resize() {
        let pixels = convertToBacking(bounds).size
        let size = CGSize(width: max(pixels.width.rounded(), 1), height: max(pixels.height.rounded(), 1))
        metalLayer.contentsScale = window?.backingScaleFactor ?? 2
        guard metalLayer.drawableSize != size else { return }
        metalLayer.drawableSize = size
        isStale = true
    }

    private var isVisible: Bool { window?.occlusionState.contains(.visible) == true }

    @objc private func visibilityChanged() {
        link?.isPaused = !isVisible
        isStale = true
    }

    @objc private func refresh() {
        guard let renderer else { return model.pictureFailed(true) }
        guard isVisible, let player = model.player, let director = model.director else { return }

        let frame = player.frameToShow()
        if prepared != model.directorNumber {
            renderer.prepare(director, settings: model.settings, at: frame)
            (prepared, lettering, isStale) = (model.directorNumber, model.settings, true)
        } else {
            if lettering != model.settings {
                renderer.updateText(settings: model.settings)
                (lettering, isStale) = (model.settings, true)
            }
            renderer.move(to: frame)
        }
        model.pictureFailed(renderer.failure != nil)

        guard isStale || frame != drawnFrame,
              let drawable = metalLayer.nextDrawable(),
              let commands = renderer.commandQueue.makeCommandBuffer()
        else { return }
        renderer.draw(into: drawable.texture, commandBuffer: commands)
        commands.present(drawable)
        commands.commit()
        (drawnFrame, isStale) = (frame, false)
    }
}
