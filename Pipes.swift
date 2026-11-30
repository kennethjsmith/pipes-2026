// Pipes 2026 — a modern take on the classic 3D Pipes screensaver.
// SceneKit, PBR clear-coat pipes with smooth swept bends, glowing heads,
// colour that drifts along each pipe, bloom, AO, fog and a slow orbiting camera.

import AppKit
import ScreenSaver
import SceneKit
import simd

// MARK: - Screensaver view

@objc(Pipes2026View)
final class Pipes2026View: ScreenSaverView {
    private var scnView: SCNView!
    private var engine: PipesEngine!

    override init?(frame: NSRect, isPreview: Bool) {
        super.init(frame: frame, isPreview: isPreview)
        setup()
    }

    required init?(coder: NSCoder) {
        super.init(coder: coder)
        setup()
    }

    private func setup() {
        wantsLayer = true
        engine = PipesEngine(preview: isPreview)
        let v = SCNView(frame: bounds, options: [
            SCNView.Option.preferredRenderingAPI.rawValue: SCNRenderingAPI.metal.rawValue
        ])
        v.autoresizingMask = [.width, .height]
        v.scene = engine.scene
        v.pointOfView = engine.cameraNode
        v.delegate = engine
        v.backgroundColor = .black
        v.antialiasingMode = isPreview ? .none : .multisampling4X
        v.preferredFramesPerSecond = 60
        v.rendersContinuously = true
        v.isPlaying = true
        addSubview(v)
        scnView = v

        // Sonoma+ legacyScreenSaver keeps the view alive after dismissal; stop rendering.
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(willStop(_:)),
            name: NSNotification.Name("com.apple.screensaver.willstop"), object: nil)
    }

    @objc private func willStop(_ n: Notification) { scnView?.isPlaying = false }

    override func startAnimation() { super.startAnimation(); scnView?.isPlaying = true }
    override func stopAnimation() { super.stopAnimation(); scnView?.isPlaying = false }
    override func animateOneFrame() {}
    override var hasConfigureSheet: Bool { false }
    override var configureSheet: NSWindow? { nil }

    func snapshot() -> NSImage? { scnView?.snapshot() }
}

// MARK: - Engine

private typealias I3 = SIMD3<Int>
private typealias F3 = SIMD3<Float>

private let directions: [I3] = [
    I3(1, 0, 0), I3(-1, 0, 0), I3(0, 1, 0), I3(0, -1, 0), I3(0, 0, 1), I3(0, 0, -1),
]

private struct Piece {
    var pts: [F3]
    var cum: [Float]
    var length: Float { cum.last ?? 0 }
    var terminal: Bool

    init(_ pts: [F3], terminal: Bool) {
        self.pts = pts
        self.terminal = terminal
        var c: [Float] = [0]
        for i in 1..<pts.count { c.append(c[i - 1] + simd_distance(pts[i], pts[i - 1])) }
        cum = c
    }

    /// The path cut off at arc length s.
    func partial(_ s: Float) -> ([F3], [Float]) {
        var p: [F3] = [pts[0]], c: [Float] = [0]
        for i in 1..<pts.count {
            if cum[i] < s {
                p.append(pts[i]); c.append(cum[i])
            } else {
                let t = (s - cum[i - 1]) / max(cum[i] - cum[i - 1], 1e-5)
                p.append(simd_mix(pts[i - 1], pts[i], F3(repeating: t))); c.append(s)
                break
            }
        }
        return (p, c)
    }
}

private final class Pipe {
    var cell: I3
    var dir: I3
    let hue: Float
    var lengthSoFar: Float = 0
    var piece: Piece
    var s: Float = 0
    let node = SCNNode()
    let live = SCNNode()
    let head: SCNNode
    var done = false

    init(cell: I3, dir: I3, hue: Float, piece: Piece, head: SCNNode) {
        self.cell = cell; self.dir = dir; self.hue = hue; self.piece = piece; self.head = head
    }
}

final class PipesEngine: NSObject, SCNSceneRendererDelegate {
    let scene = SCNScene()
    let cameraNode = SCNNode()

    private let orbit = SCNNode()
    private var world = SCNNode()
    private let preview: Bool

    // Tunables
    private let size = I3(14, 9, 14)
    private let radius: Float = 0.2
    private let bend: Float = 0.42          // elbow radius (cell = 1)
    private let speed: Float = 4.2          // cells per second
    private let hueDrift: Float = 0.0045    // hue shift per unit of pipe length
    private let maxConcurrent = 4
    private let maxPipes = 16
    private let sides = 32

    private var occupied = Set<I3>()
    private var pipes: [Pipe] = []
    private var spawned = 0
    private var spawnTimer: Float = 0
    private var elapsed: Float = 0
    private var fading: Float = -1
    private var lastTime: TimeInterval = 0
    private var hueSeed = Float.random(in: 0..<1)

    private let pipeMaterial: SCNMaterial = {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        m.diffuse.contents = NSColor.white      // tinted per-vertex
        m.metalness.contents = 0.15
        m.roughness.contents = 0.22
        m.clearCoat.contents = 1.0
        m.clearCoatRoughness.contents = 0.04
        return m
    }()

    init(preview: Bool) {
        self.preview = preview
        super.init()
        buildScene()
        resetWorld()
    }

    // MARK: Scene

    private func buildScene() {
        let bg = NSColor(srgbRed: 0.018, green: 0.022, blue: 0.035, alpha: 1)
        scene.background.contents = bg
        scene.lightingEnvironment.contents = Self.makeEnvironment()
        scene.lightingEnvironment.intensity = 2.2
        scene.fogColor = bg
        scene.fogStartDistance = 17
        scene.fogEndDistance = 38
        scene.fogDensityExponent = 1.4

        let key = SCNNode()
        key.light = SCNLight()
        key.light!.type = .directional
        key.light!.intensity = 900
        key.light!.color = NSColor(srgbRed: 1, green: 0.96, blue: 0.92, alpha: 1)
        key.eulerAngles = SCNVector3(-0.9, 0.6, 0)
        scene.rootNode.addChildNode(key)

        let cam = SCNCamera()
        cam.fieldOfView = 38
        cam.zNear = 0.5
        cam.zFar = 120
        cam.wantsHDR = true
        cam.wantsExposureAdaptation = false
        cam.exposureOffset = -0.1
        cam.bloomIntensity = preview ? 0.6 : 1.1
        cam.bloomThreshold = 0.85
        cam.bloomBlurRadius = 14
        cam.vignettingIntensity = 0.9
        cam.vignettingPower = 0.7
        cam.saturation = 1.08
        cam.contrast = 0.08
        if !preview {
            cam.screenSpaceAmbientOcclusionIntensity = 1.3
            cam.screenSpaceAmbientOcclusionRadius = 0.6
            cam.wantsDepthOfField = true
            cam.focusDistance = 19
            cam.fStop = 1.6
            cam.apertureBladeCount = 8
        }
        cameraNode.camera = cam
        cameraNode.position = SCNVector3(0, 6, 19)
        cameraNode.look(at: SCNVector3(0, 0, 0))
        orbit.addChildNode(cameraNode)
        scene.rootNode.addChildNode(orbit)
        orbit.runAction(.repeatForever(.rotateBy(x: 0, y: .pi * 2, z: 0, duration: 150)))
        let bob = SCNAction.sequence([
            .moveBy(x: 0, y: 1.6, z: 0, duration: 11), .moveBy(x: 0, y: -1.6, z: 0, duration: 11),
        ])
        bob.timingMode = .easeInEaseOut
        cameraNode.runAction(.repeatForever(bob))
    }

    private func resetWorld() {
        world.removeFromParentNode()
        world = SCNNode()
        scene.rootNode.addChildNode(world)
        occupied.removeAll()
        pipes.removeAll()
        spawned = 0
        spawnTimer = 0
        elapsed = 0
        fading = -1
        hueSeed = Float.random(in: 0..<1)
    }

    // MARK: Frame loop

    func renderer(_ renderer: SCNSceneRenderer, updateAtTime time: TimeInterval) {
        let dt = Float(lastTime == 0 ? 1.0 / 60 : min(time - lastTime, 0.1))
        lastTime = time

        if fading >= 0 {
            fading += dt
            world.opacity = CGFloat(max(0, 1 - fading / 2.2))
            if fading > 2.6 { resetWorld() }
            return
        }

        elapsed += dt
        spawnTimer -= dt
        let active = pipes.filter { !$0.done }.count
        if active < maxConcurrent && spawned < maxPipes && spawnTimer <= 0 {
            spawnPipe()
            spawnTimer = Float.random(in: 0.4...1.6)
        }

        for p in pipes where !p.done { advance(p, by: speed * dt) }

        let fill = Float(occupied.count) / Float(size.x * size.y * size.z)
        let allDone = pipes.allSatisfy { $0.done }
        if (spawned >= maxPipes && allDone) || fill > 0.34 || elapsed > 80 { fading = 0 }
    }

    // MARK: Pipes

    private func inBounds(_ c: I3) -> Bool {
        c.x >= 0 && c.y >= 0 && c.z >= 0 && c.x < size.x && c.y < size.y && c.z < size.z
    }

    private func center(_ c: I3) -> F3 {
        F3(Float(c.x) - Float(size.x - 1) / 2,
           Float(c.y) - Float(size.y - 1) / 2,
           Float(c.z) - Float(size.z - 1) / 2)
    }

    private func color(_ hue: Float) -> F3 {
        let h = (hue - floor(hue)) * 6, s: Float = 0.78, v: Float = 1
        let f = h - floor(h), p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch Int(h) % 6 {
        case 0: return F3(v, t, p)
        case 1: return F3(q, v, p)
        case 2: return F3(p, v, t)
        case 3: return F3(p, q, v)
        case 4: return F3(t, p, v)
        default: return F3(v, p, q)
        }
    }

    /// sRGB -> linear, so per-vertex colours keep their saturation.
    private func linear(_ c: F3) -> F3 { F3(pow(c.x, 2.2), pow(c.y, 2.2), pow(c.z, 2.2)) }

    private func spawnPipe() {
        for _ in 0..<60 {
            let c = I3(Int.random(in: 0..<size.x), Int.random(in: 0..<size.y), Int.random(in: 0..<size.z))
            guard !occupied.contains(c) else { continue }
            let opts = directions.filter { inBounds(c &+ $0) && !occupied.contains(c &+ $0) }
            guard let d = opts.randomElement() else { continue }
            occupied.insert(c); occupied.insert(c &+ d)

            let hue = hueSeed + Float(spawned) * 0.618034
            let start = center(c)
            let piece = Piece([start, start + F3(d) * 0.5], terminal: false)

            let headMat = SCNMaterial()
            headMat.lightingModel = .physicallyBased
            let rgb = color(hue)
            let ns = NSColor(srgbRed: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: 1)
            headMat.diffuse.contents = ns
            headMat.emission.contents = ns
            headMat.emission.intensity = 2.5
            let sphere = SCNSphere(radius: CGFloat(radius * 1.04))
            sphere.segmentCount = 32
            sphere.materials = [headMat]
            let head = SCNNode(geometry: sphere)
            if !preview {
                let l = SCNLight()
                l.type = .omni
                l.color = ns
                l.intensity = 260
                l.attenuationStartDistance = 0
                l.attenuationEndDistance = 4.5
                head.light = l
            }

            let p = Pipe(cell: c, dir: d, hue: hue, piece: piece, head: head)
            world.addChildNode(p.node)
            p.node.addChildNode(p.live)
            p.node.addChildNode(head)
            p.node.addChildNode(cap(at: start, hue: hue))
            pipes.append(p)
            spawned += 1
            return
        }
        spawned = maxPipes  // no room left
    }

    private func cap(at pos: F3, hue: Float) -> SCNNode {
        let m = SCNMaterial()
        m.lightingModel = .physicallyBased
        let c = color(hue)
        m.diffuse.contents = NSColor(srgbRed: CGFloat(c.x), green: CGFloat(c.y), blue: CGFloat(c.z), alpha: 1)
        m.metalness.contents = 0.15
        m.roughness.contents = 0.22
        m.clearCoat.contents = 1.0
        m.clearCoatRoughness.contents = 0.04
        let s = SCNSphere(radius: CGFloat(radius))
        s.segmentCount = 32
        s.materials = [m]
        let n = SCNNode(geometry: s)
        n.simdPosition = pos
        return n
    }

    private func advance(_ p: Pipe, by ds: Float) {
        p.s += ds
        while p.s >= p.piece.length {
            p.s -= p.piece.length
            // Bake the finished piece.
            let full = SCNNode(geometry: tube(p.piece.pts, p.piece.cum, hueStart: p.hue + p.lengthSoFar * hueDrift))
            p.node.addChildNode(full)
            p.lengthSoFar += p.piece.length

            if p.piece.terminal {
                finish(p)
                return
            }
            nextPiece(p)
        }

        let (pts, cum) = p.piece.partial(p.s)
        p.live.geometry = pts.count >= 2 && p.s > 0.001
            ? tube(pts, cum, hueStart: p.hue + p.lengthSoFar * hueDrift) : nil
        p.head.simdPosition = pts.last!
        let rgb = color(p.hue + (p.lengthSoFar + p.s) * hueDrift)
        let ns = NSColor(srgbRed: CGFloat(rgb.x), green: CGFloat(rgb.y), blue: CGFloat(rgb.z), alpha: 1)
        p.head.geometry?.firstMaterial?.emission.contents = ns
        p.head.geometry?.firstMaterial?.diffuse.contents = ns
        p.head.light?.color = ns
    }

    private func nextPiece(_ p: Pipe) {
        let n = p.cell &+ p.dir
        let entry = center(n) - F3(p.dir) * 0.5
        let opts = directions.filter { $0 != (I3.zero &- p.dir) && inBounds(n &+ $0) && !occupied.contains(n &+ $0) }

        guard !opts.isEmpty else {
            p.piece = Piece([entry, center(n)], terminal: true)
            p.cell = n
            return
        }
        let out: I3
        if opts.contains(p.dir) && (Float.random(in: 0..<1) < 0.7 || opts.count == 1) {
            out = p.dir
        } else {
            out = opts.filter { $0 != p.dir }.randomElement()!
        }
        occupied.insert(n &+ out)

        let c = center(n), din = F3(p.dir), dout = F3(out)
        if out == p.dir {
            p.piece = Piece([entry, c + dout * 0.5], terminal: false)
        } else {
            var pts: [F3] = [entry]
            let a = c - din * bend
            if bend < 0.499 { pts.append(a) }
            let arcCenter = a + dout * bend
            let steps = 14
            for i in 1...steps {
                let phi = Float(i) / Float(steps) * .pi / 2
                pts.append(arcCenter - dout * bend * cos(phi) + din * bend * sin(phi))
            }
            if bend < 0.499 { pts.append(c + dout * 0.5) }
            p.piece = Piece(pts, terminal: false)
        }
        p.cell = n
        p.dir = out
    }

    private func finish(_ p: Pipe) {
        p.done = true
        p.live.removeFromParentNode()
        p.head.removeFromParentNode()
        p.node.addChildNode(cap(at: center(p.cell), hue: p.hue + p.lengthSoFar * hueDrift))
        // Collapse to one node so finished pipes are cheap to draw.
        let flat = p.node.flattenedClone()
        world.replaceChildNode(p.node, with: flat)
    }

    // MARK: Geometry

    private func tube(_ pts: [F3], _ cum: [Float], hueStart: Float) -> SCNGeometry {
        let n = pts.count
        var verts: [F3] = [], norms: [F3] = [], cols: [F3] = []
        verts.reserveCapacity(n * (sides + 1))

        var tangents: [F3] = []
        for i in 0..<n {
            tangents.append(simd_normalize(pts[min(i + 1, n - 1)] - pts[max(i - 1, 0)]))
        }
        let t0 = tangents[0]
        var nrm = simd_normalize(simd_cross(t0, abs(t0.x) < 0.9 ? F3(1, 0, 0) : F3(0, 1, 0)))

        for i in 0..<n {
            let t = tangents[i]
            nrm = simd_normalize(nrm - simd_dot(nrm, t) * t)
            let b = simd_cross(t, nrm)
            let c = linear(color(hueStart + cum[i] * hueDrift))
            for k in 0...sides {
                let th = Float(k) / Float(sides) * 2 * .pi
                let d = cos(th) * nrm + sin(th) * b
                verts.append(pts[i] + d * radius)
                norms.append(d)
                cols.append(c)
            }
        }

        var idx: [UInt32] = []
        let ring = UInt32(sides + 1)
        for i in 0..<UInt32(n - 1) {
            for k in 0..<UInt32(sides) {
                let a = i * ring + k, b = a + ring
                idx += [a, a + 1, b, a + 1, b + 1, b]
            }
        }

        func source(_ arr: [F3], _ sem: SCNGeometrySource.Semantic) -> SCNGeometrySource {
            var packed = [Float](); packed.reserveCapacity(arr.count * 3)
            for v in arr { packed += [v.x, v.y, v.z] }
            let data = packed.withUnsafeBufferPointer { Data(buffer: $0) }
            return SCNGeometrySource(data: data, semantic: sem, vectorCount: arr.count,
                                     usesFloatComponents: true, componentsPerVector: 3,
                                     bytesPerComponent: 4, dataOffset: 0, dataStride: 12)
        }
        let el = SCNGeometryElement(indices: idx, primitiveType: .triangles)
        let g = SCNGeometry(sources: [source(verts, .vertex), source(norms, .normal), source(cols, .color)],
                            elements: [el])
        g.materials = [pipeMaterial]
        return g
    }

    // MARK: Environment (procedural studio for reflections)

    static func makeEnvironment() -> NSImage {
        let w = 1024, h = 512
        let cs = CGColorSpace(name: CGColorSpace.sRGB)!
        let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
        func col(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
            CGColor(colorSpace: cs, components: [r, g, b, a])!
        }
        let grad = CGGradient(colorsSpace: cs,
                              colors: [col(0.10, 0.12, 0.20), col(0.03, 0.035, 0.06), col(0.01, 0.01, 0.015)] as CFArray,
                              locations: [0, 0.5, 1])!
        ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: h), end: CGPoint(x: 0, y: 0), options: [])

        func softbox(_ x: CGFloat, _ y: CGFloat, _ rw: CGFloat, _ rh: CGFloat, _ c: (CGFloat, CGFloat, CGFloat)) {
            ctx.saveGState()
            ctx.translateBy(x: x * CGFloat(w), y: y * CGFloat(h))
            ctx.scaleBy(x: rw, y: rh)
            let g = CGGradient(colorsSpace: cs,
                               colors: [col(c.0, c.1, c.2), col(c.0, c.1, c.2, 0.85), col(c.0, c.1, c.2, 0)] as CFArray,
                               locations: [0, 0.55, 1])!
            ctx.setBlendMode(.screen)
            ctx.drawRadialGradient(g, startCenter: .zero, startRadius: 0, endCenter: .zero, endRadius: 1, options: [])
            ctx.restoreGState()
        }
        softbox(0.25, 0.80, 150, 60, (1.0, 0.98, 0.95))   // big warm key above
        softbox(0.62, 0.58, 40, 110, (0.35, 0.85, 1.0))   // cyan strip
        softbox(0.90, 0.55, 40, 110, (1.0, 0.35, 0.75))   // magenta strip
        softbox(0.05, 0.62, 90, 30, (0.95, 0.9, 1.0))     // fill
        let img = ctx.makeImage()!
        return NSImage(cgImage: img, size: NSSize(width: w, height: h))
    }
}
