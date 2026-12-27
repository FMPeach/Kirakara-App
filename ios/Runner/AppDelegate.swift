import AVFoundation
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
  private var stage: StageBridge?
  private var windowChannel: FlutterMethodChannel?

  override func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]?
  ) -> Bool {
    do {
      try AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    } catch {
      NSLog("Kirakara audio session: %@", error.localizedDescription)
    }
    return super.application(application, didFinishLaunchingWithOptions: launchOptions)
  }

  func didInitializeImplicitFlutterEngine(_ engineBridge: FlutterImplicitEngineBridge) {
    GeneratedPluginRegistrant.register(with: engineBridge.pluginRegistry)
    guard let registrar = engineBridge.pluginRegistry.registrar(forPlugin: "KirakaraStage") else { return }
    stage = StageBridge(registrar: registrar)
    let channel = FlutterMethodChannel(name: "kirakara/window", binaryMessenger: registrar.messenger())
    windowChannel = channel
    channel.setMethodCallHandler { call, result in
      switch call.method {
      case "getDisplays": result(AudienceSceneDelegate.displays())
      case "getAppVersion": result(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString"))
      case "getAppInfo":
        result([
          "name": "Kirakara",
          "version": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "",
          "developer": "Project Kirakara"
        ])
      default: result(FlutterMethodNotImplemented)
      }
    }
    AudienceSceneDelegate.onChange = { [weak channel] in
      channel?.invokeMethod("onDisplayChange", arguments: nil)
    }
  }

  func setForeground(_ active: Bool) {
    stage?.foreground = active
    UIApplication.shared.isIdleTimerDisabled = active
  }
}

private final class StageBridge {
  private weak var registry: FlutterTextureRegistry?
  private let channel: FlutterMethodChannel
  private var preview: PreviewTexture?
  private var textureID: Int64?
  private var active = false
  var foreground = UIApplication.shared.applicationState != .background {
    didSet { update() }
  }

  init(registrar: FlutterPluginRegistrar) {
    registry = registrar.textures()
    channel = FlutterMethodChannel(name: "kirakara/stage_texture", binaryMessenger: registrar.messenger())
    channel.setMethodCallHandler { [weak self] call, result in
      guard let self else { return result(FlutterMethodNotImplemented) }
      let options = call.arguments as? [String: Any]
      switch call.method {
      case "attach":
        guard let registry = self.registry,
              let value = options?["hostHandle"] as? NSNumber,
              let handle = UnsafeMutableRawPointer(bitPattern: value.intValue),
              let copy = ShowHostLibrary.shared.resolveCopyPreview() else {
          return result(FlutterError(code: "preview", message: "Show preview unavailable", details: nil))
        }
        let texture = PreviewTexture(hostHandleValue: value.int64Value, hostHandle: handle,
                                     copyPreviewFn: copy, textureRegistry: registry)
        let id = registry.register(texture)
        guard id >= 0 else {
          return result(FlutterError(code: "preview", message: "Texture registration failed", details: nil))
        }
        self.detach()
        self.preview = texture
        self.textureID = id
        result(id)
      case "setActive":
        self.active = options?["active"] as? Bool ?? false
        self.update()
        result(nil)
      case "detach":
        self.detach()
        result(nil)
      default: result(FlutterMethodNotImplemented)
      }
    }
  }

  private func update() {
    guard let textureID else { return }
    if active && foreground {
      preview?.start(textureId: textureID)
    } else {
      preview?.stop()
    }
  }

  private func detach() {
    active = false
    preview?.stop()
    if let textureID { registry?.unregisterTexture(textureID) }
    preview = nil
    textureID = nil
  }

  deinit { detach() }
}
