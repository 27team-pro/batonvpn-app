import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    // Flutter рисует поверх прозрачного фона: сквозь него виден системный
    // материал окна (как у Finder и Настроек в macOS 26).
    flutterViewController.backgroundColor = .clear
    self.contentViewController = flutterViewController
    self.title = "БатонVPN"
    self.setContentSize(NSSize(width: 380, height: 720))
    self.minSize = NSSize(width: 340, height: 420)
    self.center()

    // Заголовок прозрачный, содержимое уходит под него.
    self.titlebarAppearsTransparent = true
    self.styleMask.insert(.fullSizeContentView)
    self.isOpaque = false
    self.backgroundColor = .clear

    // Системный полупрозрачный материал за всем окном: размывает то,
    // что под окном, и сам подстраивается под светлую/тёмную тему,
    // «Уменьшить прозрачность» и настройку вида Liquid Glass.
    if let content = self.contentView, let frame = content.superview {
      let effect = NSVisualEffectView(frame: content.bounds)
      effect.autoresizingMask = [.width, .height]
      effect.material = .underWindowBackground
      effect.blendingMode = .behindWindow
      effect.state = .active
      effect.appearance = NSAppearance(named: .aqua)
      frame.addSubview(effect, positioned: .below, relativeTo: content)
    }

    RegisterGeneratedPlugins(registry: flutterViewController)

    super.awakeFromNib()
  }
}
