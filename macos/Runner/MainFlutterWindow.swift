import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    self.contentViewController = flutterViewController
    self.title = "БатонVPN"
    self.setContentSize(NSSize(width: 380, height: 720))
    self.minSize = NSSize(width: 340, height: 420)
    self.center()

    // Заголовок прозрачный, содержимое уходит под него.
    self.titlebarAppearsTransparent = true
    self.styleMask.insert(.fullSizeContentView)

    RegisterGeneratedPlugins(registry: flutterViewController)

    // Настоящие значки SF Symbols из системы: Flutter просит значок по
    // имени, получает PNG в 3x и сам красит его в нужный цвет.
    let sf = FlutterMethodChannel(
      name: "baton/sf",
      binaryMessenger: flutterViewController.engine.binaryMessenger)
    sf.setMethodCallHandler { call, result in
      guard call.method == "png",
        let args = call.arguments as? [String: Any],
        let name = args["name"] as? String
      else {
        result(FlutterMethodNotImplemented)
        return
      }
      let size = (args["size"] as? Double) ?? 17
      let w = (args["weight"] as? String) ?? "regular"
      result(MainFlutterWindow.symbolPNG(name: name, size: size, weight: w))
    }

    super.awakeFromNib()
  }

  static func symbolPNG(name: String, size: Double, weight: String) -> Any? {
    guard #available(macOS 11.0, *) else { return nil }
    let weights: [String: NSFont.Weight] = [
      "light": .light, "medium": .medium, "semibold": .semibold, "bold": .bold,
    ]
    let wt = weights[weight] ?? .regular
    let cfg = NSImage.SymbolConfiguration(pointSize: CGFloat(size), weight: wt)
    guard
      let img = NSImage(systemSymbolName: name, accessibilityDescription: nil)?
        .withSymbolConfiguration(cfg)
    else { return nil }
    let scale: CGFloat = 3
    let pw = Int(ceil(img.size.width * scale))
    let ph = Int(ceil(img.size.height * scale))
    guard
      let rep = NSBitmapImageRep(
        bitmapDataPlanes: nil, pixelsWide: pw, pixelsHigh: ph,
        bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
        colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)
    else { return nil }
    rep.size = img.size
    NSGraphicsContext.saveGraphicsState()
    NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
    img.draw(in: NSRect(origin: .zero, size: img.size))
    NSColor.black.set()
    NSRect(origin: .zero, size: img.size).fill(using: .sourceAtop)
    NSGraphicsContext.restoreGraphicsState()
    guard let png = rep.representation(using: .png, properties: [:]) else { return nil }
    return [
      "png": FlutterStandardTypedData(bytes: png),
      "w": Double(img.size.width),
      "h": Double(img.size.height),
    ]
  }
}
