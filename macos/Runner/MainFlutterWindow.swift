import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  private var windowBridge: WindowBridge?

  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)
    self.title = "Kirakara"
    self.collectionBehavior.insert(.fullScreenPrimary)

    RegisterGeneratedPlugins(registry: flutterViewController)
    self.windowBridge = WindowBridge(window: self, flutterViewController: flutterViewController)

    super.awakeFromNib()
  }
}
