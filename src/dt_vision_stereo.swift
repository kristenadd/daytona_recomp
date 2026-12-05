// Apple Vision Pro: the stereoscopic picture. See dt_vision.h.
//
// A visionOS window composites its layers as one flat image, so the stereo
// pair cannot go through the swapchain. Instead a RealityKit plane is laid
// over the game's window, exactly covering it, with a material
// (ios-build/StereoMaterial.usda) that samples the left half of a
// side-by-side frame for the left eye and the right half for the right eye.
//
// The renderer (dt_plume.cpp, StereoPresent) draws both eyes, copies them into
// one Vulkan image that MoltenVK exports as an MTLTexture, and calls
// dt_vision_stereo_present on its render thread at every guest Swap. That
// frame is copied here at once into a staging texture (the renderer reuses its
// image next frame); the main thread then copies the newest staging frame into
// the plane's LowLevelTexture, which RealityKit draws from. The plane ignores
// touches and gaze, so input still reaches the window beneath, and hiding it
// (stereo off, or the settings overlay open) uncovers the flat picture.

import Foundation
import Metal
import RealityKit
import SwiftUI
import Synchronization
import UIKit

/// The handover between the render thread and the main thread.
final class StereoFrames: @unchecked Sendable {
    static let shared = StereoFrames()

    private let lock = NSLock()
    private var queue: MTLCommandQueue?
    private var staging: MTLTexture?
    private var visible = false
    private var scheduled = false

    /// Render thread: keep a copy of `source` and show it.
    func present(_ source: MTLTexture) {
        lock.lock()
        defer { lock.unlock() }
        if queue == nil || queue!.device !== source.device {
            queue = source.device.makeCommandQueue()
            staging = nil
        }
        if staging == nil || staging!.width != source.width || staging!.height != source.height
            || staging!.pixelFormat != source.pixelFormat {
            let descriptor = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: source.pixelFormat, width: source.width, height: source.height,
                mipmapped: false)
            descriptor.usage = [.shaderRead]
            descriptor.storageMode = .private
            staging = source.device.makeTexture(descriptor: descriptor)
        }
        guard let staging, let commands = queue?.makeCommandBuffer(),
              let blit = commands.makeBlitCommandEncoder() else { return }
        blit.copy(from: source, to: staging)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        visible = true
        scheduleLocked()
    }

    /// Render thread: uncover the flat picture.
    func hide() {
        lock.lock()
        defer { lock.unlock() }
        visible = false
        scheduleLocked()
    }

    private func scheduleLocked() {
        guard !scheduled else { return }
        scheduled = true
        DispatchQueue.main.async {
            MainActor.assumeIsolated { StereoLayer.update() }
        }
    }

    /// Main thread: the newest frame, or nil to hide, under the lock for
    /// `body` (which copies it out).
    func withLatest(_ body: (MTLCommandQueue?, MTLTexture?) -> Void) {
        lock.lock()
        defer { lock.unlock() }
        scheduled = false
        body(queue, visible ? staging : nil)
    }
}

/// The RealityKit side: the plane, its material and its texture. Main thread.
@MainActor
final class StereoModel: ObservableObject {
    let root = Entity()
    let plane = ModelEntity(mesh: .generatePlane(width: 1, height: 1))
    private var material: ShaderGraphMaterial?
    private var materialLoading = false
    private var texture: LowLevelTexture?
    private var planeSize = SIMD3<Float>(0, 0, 0)  // width, height, corner radius

    init() {
        root.addChild(plane)
        root.isEnabled = false
    }

    /// The plane covers the window: `size` in metres, centred on the view's
    /// origin, a millimetre in front of the window's surface, with its corners
    /// rounded like the window's so nothing shows past them.
    func layout(size: SIMD2<Float>, cornerRadius: Float) {
        guard size.x > 0, size.y > 0 else { return }
        let wanted = SIMD3<Float>(size.x, size.y, min(cornerRadius, min(size.x, size.y) / 2))
        if wanted != planeSize {
            plane.model?.mesh = .generatePlane(width: wanted.x, height: wanted.y,
                                               cornerRadius: wanted.z)
            planeSize = wanted
        }
        plane.position = SIMD3<Float>(0, 0, 0.001)
    }

    /// Copy `frame` into the plane's texture and show it; nil hides the plane.
    func show(_ frame: MTLTexture?, queue: MTLCommandQueue?) {
        guard let frame, let queue else {
            root.isEnabled = false
            return
        }
        loadMaterial()
        guard let material, ensureTexture(for: frame, material: material), let texture,
              let commands = queue.makeCommandBuffer() else { return }
        let target = texture.replace(using: commands)
        guard let blit = commands.makeBlitCommandEncoder() else { return }
        blit.copy(from: frame, to: target)
        blit.endEncoding()
        commands.commit()
        commands.waitUntilCompleted()
        root.isEnabled = true
    }

    private func loadMaterial() {
        guard material == nil, !materialLoading else { return }
        materialLoading = true
        Task { @MainActor in
            do {
                material = try await ShaderGraphMaterial(named: "/Root/StereoMaterial",
                                                         from: "StereoMaterial.usda",
                                                         in: Bundle.main)
                log("stereo material loaded")
            } catch {
                log("the stereo material did not load: \(error)")
            }
            materialLoading = false
        }
    }

    private func ensureTexture(for frame: MTLTexture, material: ShaderGraphMaterial) -> Bool {
        if let texture, texture.descriptor.width == frame.width,
           texture.descriptor.height == frame.height,
           texture.descriptor.pixelFormat == frame.pixelFormat {
            return true
        }
        var descriptor = LowLevelTexture.Descriptor()
        descriptor.textureType = .type2D
        descriptor.pixelFormat = frame.pixelFormat
        descriptor.width = frame.width
        descriptor.height = frame.height
        descriptor.depth = 1
        descriptor.mipmapLevelCount = 1
        descriptor.textureUsage = [.shaderRead]
        do {
            let texture = try LowLevelTexture(descriptor: descriptor)
            var updated = material
            try updated.setParameter(name: "StereoFrame",
                                     value: .textureResource(try TextureResource(from: texture)))
            plane.model?.materials = [updated]
            self.texture = texture
            log("stereo frame \(frame.width)x\(frame.height)")
            return true
        } catch {
            log("the stereo texture could not be made: \(error)")
            return false
        }
    }
}

struct StereoView: View {
    @ObservedObject var model: StereoModel
    @Environment(\.physicalMetrics) private var metrics

    /// A visionOS window's corner radius in points; the system does not
    /// report it. This matches the glass outline of a plain window.
    static let cornerRadius: CGFloat = 46

    var body: some View {
        GeometryReader { proxy in
            RealityView { content in
                content.add(model.root)
            } update: { _ in
                model.layout(
                    size: SIMD2<Float>(Float(metrics.convert(proxy.size.width, to: .meters)),
                                       Float(metrics.convert(proxy.size.height, to: .meters))),
                    cornerRadius: Float(metrics.convert(StereoView.cornerRadius, to: .meters)))
            }
        }
        .allowsHitTesting(false)
    }
}

@MainActor
enum StereoLayer {
    static var window: UIWindow?
    static var model: StereoModel?
    static var host: UIHostingController<StereoView>?

    /// Over the game's window, the first time a frame is shown.
    static func attach() -> StereoModel? {
        if let model { return model }
        guard let window else { return nil }
        let model = StereoModel()
        let host = UIHostingController(rootView: StereoView(model: model))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        host.view.frame = window.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        window.addSubview(host.view)
        self.model = model
        self.host = host
        return model
    }

    static func update() {
        StereoFrames.shared.withLatest { queue, frame in
            if frame == nil && model == nil { return }
            guard let model = attach() else { return }
            model.show(frame, queue: queue)
            // Above SDL's view, which may be re-added on a resize.
            if let view = host?.view, let parent = view.superview, parent.subviews.last !== view {
                parent.bringSubviewToFront(view)
            }
        }
    }
}

private func log(_ text: String) {
    // stderr reaches `xcrun devicectl ... --console` and `simctl launch --console`.
    FileHandle.standardError.write(Data("[visionos] \(text)\n".utf8))
}

/// The question at launch: play in 3D or 2D. A plain system alert over the
/// game's window, answered with a pinch; until it is, the renderer draws flat.
@MainActor
enum StereoPrompt {
    nonisolated static let choice = Atomic<Int32>(-1)  // -1 waiting, 0 2D, 1 3D
    private static var asked = false

    static func ask(attempt: Int = 0) {
        guard !asked else { return }
        // The root view controller has to be on screen to present; SDL puts it
        // there a moment after the window is made.
        guard let window = StereoLayer.window, let root = window.rootViewController,
              root.viewIfLoaded?.window != nil,
              root.presentedViewController == nil else {
            if attempt < 50 {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.1) {
                    MainActor.assumeIsolated { ask(attempt: attempt + 1) }
                }
            } else {
                log("no view to ask 3D or 2D from: playing in 3D")
                choose(1)
            }
            return
        }
        asked = true
        let alert = UIAlertController(
            title: "Play in 3D?",
            message: "In 3D the track sits behind the window and the sky far beyond it. "
                + "You can change this later in the settings (Start+Select).",
            preferredStyle: .alert)
        let threeD = UIAlertAction(title: "3D", style: .default) { _ in choose(1) }
        alert.addAction(threeD)
        alert.addAction(UIAlertAction(title: "2D", style: .default) { _ in choose(0) })
        alert.preferredAction = threeD
        root.present(alert, animated: true)
    }

    private static func choose(_ value: Int32) {
        log(value == 1 ? "playing in 3D" : "playing in 2D")
        choice.store(value, ordering: .releasing)
    }
}

@_cdecl("dt_vision_stereo_ask")
public func dt_vision_stereo_ask() {
    DispatchQueue.main.async {
        MainActor.assumeIsolated { StereoPrompt.ask() }
    }
}

@_cdecl("dt_vision_stereo_choice")
public func dt_vision_stereo_choice() -> Int32 {
    StereoPrompt.choice.load(ordering: .acquiring)
}

@_cdecl("dt_vision_stereo_attach")
public func dt_vision_stereo_attach(_ window: UnsafeMutableRawPointer?) {
    let address = UInt(bitPattern: window)
    MainActor.assumeIsolated {
        guard let pointer = UnsafeMutableRawPointer(bitPattern: address) else { return }
        StereoLayer.window = Unmanaged<UIWindow>.fromOpaque(pointer).takeUnretainedValue()
    }
}

@_cdecl("dt_vision_stereo_present")
public func dt_vision_stereo_present(_ texture: UnsafeMutableRawPointer?, _ width: UInt32,
                                     _ height: UInt32) {
    guard let texture,
          let source = Unmanaged<AnyObject>.fromOpaque(texture).takeUnretainedValue()
              as? MTLTexture else { return }
    StereoFrames.shared.present(source)
}

@_cdecl("dt_vision_stereo_hide")
public func dt_vision_stereo_hide() {
    StereoFrames.shared.hide()
}
