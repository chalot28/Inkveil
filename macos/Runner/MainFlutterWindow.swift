import Cocoa
import FlutterMacOS

class MainFlutterWindow: NSWindow {
  override func awakeFromNib() {
    let flutterViewController = FlutterViewController()
    let windowFrame = self.frame
    self.contentViewController = flutterViewController
    self.setFrame(windowFrame, display: true)

    RegisterGeneratedPlugins(registry: flutterViewController)

    let screenSecurityChannel = FlutterMethodChannel(
      name: "inkveil/screen_security",
      binaryMessenger: flutterViewController.engine.binaryMessenger
    )
    screenSecurityChannel.setMethodCallHandler { [weak self] call, result in
      if call.method == "setProtected" {
        let args = call.arguments as? [String: Any]
        let enabled = args?["enabled"] as? Bool ?? false
        DispatchQueue.main.async {
          self?.sharingType = enabled ? .none : .readOnly
          result(true)
        }
      } else {
        result(FlutterMethodNotImplemented)
      }
    }

    super.awakeFromNib()
  }
}
