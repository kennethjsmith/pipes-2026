// Preview harness: shows the screensaver in a window.
// Usage: PipesPreview [--snap <outdir> <sec> <sec> ...]
import AppKit

let app = NSApplication.shared
app.setActivationPolicy(.regular)

let frame = NSRect(x: 0, y: 0, width: 1280, height: 720)
let window = NSWindow(contentRect: frame, styleMask: [.titled, .closable, .resizable, .miniaturizable],
                      backing: .buffered, defer: false)
window.title = "Pipes 2026"
let view = Pipes2026View(frame: frame, isPreview: false)!
view.autoresizingMask = [.width, .height]
window.contentView = view
window.center()
window.makeKeyAndOrderFront(nil)
app.activate(ignoringOtherApps: true)
view.startAnimation()

final class Quitter: NSObject, NSWindowDelegate {
    func windowWillClose(_ n: Notification) { NSApp.terminate(nil) }
}
let quitter = Quitter()
window.delegate = quitter

let args = CommandLine.arguments
if let i = args.firstIndex(of: "--snap"), i + 1 < args.count {
    let out = args[i + 1]
    let times = args[(i + 2)...].compactMap(Double.init)
    for (n, t) in times.enumerated() {
        DispatchQueue.main.asyncAfter(deadline: .now() + t) {
            if let img = view.snapshot(), let tiff = img.tiffRepresentation,
               let rep = NSBitmapImageRep(data: tiff), let png = rep.representation(using: .png, properties: [:]) {
                try? png.write(to: URL(fileURLWithPath: "\(out)/snap\(n).png"))
            }
            if n == times.count - 1 { NSApp.terminate(nil) }
        }
    }
}
app.run()
