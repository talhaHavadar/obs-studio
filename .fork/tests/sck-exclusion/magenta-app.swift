import AppKit
// Usage: MagentaTest [--delay seconds]  -- shows a full-screen magenta window (optionally after a delay)
let app = NSApplication.shared
app.setActivationPolicy(.regular)
var delay = 0.0
if let i = CommandLine.arguments.firstIndex(of: "--delay"), i + 1 < CommandLine.arguments.count { delay = Double(CommandLine.arguments[i + 1]) ?? 0 }
var window: NSWindow?
func show() {
  let frame = NSScreen.main!.frame
  let w = NSWindow(contentRect: frame, styleMask: [.borderless], backing: .buffered, defer: false)
  w.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
  w.level = .floating
  w.makeKeyAndOrderFront(nil)
  window = w
}
if delay > 0 { DispatchQueue.main.asyncAfter(deadline: .now() + delay) { show() } } else { show() }
app.activate(ignoringOtherApps: true)
app.run()
