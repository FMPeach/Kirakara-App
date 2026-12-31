import AVFoundation
import AVKit
import Flutter
import UIKit

@main
@objc class AppDelegate: FlutterAppDelegate, FlutterImplicitEngineDelegate {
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
    registrar.register(AirPlayRoutePickerFactory(), withId: "kirakara/airplay_route_picker")
    let channel = FlutterMethodChannel(name: "kirakara/window", binaryMessenger: registrar.messenger())
    let stage = StageBridge(registrar: registrar, windowChannel: channel)
    registrar.publish(stage)
    channel.setMethodCallHandler { [weak stage] call, result in
      guard let stage else { return result(FlutterMethodNotImplemented) }
      switch call.method {
      case "getDisplays":
        let arguments = call.arguments as? [String: Any]
        result(stage.displays(for: arguments?["hostHandle"] as? Int))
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
}

private final class AirPlayRoutePickerFactory: NSObject, FlutterPlatformViewFactory {
  func create(withFrame frame: CGRect, viewIdentifier viewId: Int64,
              arguments args: Any?) -> FlutterPlatformView {
    let picker = AirPlayRoutePicker(frame: frame)
    picker.prioritizesVideoDevices = true
    picker.tintColor = .white
    return picker
  }
}

private final class AirPlayRoutePicker: AVRoutePickerView, FlutterPlatformView {
  func view() -> UIView { self }
}

final class StageBridge: NSObject {
  private weak var registry: FlutterTextureRegistry?
  private let windowChannel: FlutterMethodChannel
  private var audience: (host: UnsafeMutableRawPointer, hide: () -> Void)?
  private let channel: FlutterMethodChannel
  private var preview: PreviewTexture?
  private var textureID: Int64?
  private var active = false
  var foreground = false {
    didSet { if foreground != oldValue { update() } }
  }

  init(registrar: FlutterPluginRegistrar, windowChannel: FlutterMethodChannel) {
    self.windowChannel = windowChannel
    registry = registrar.textures()
    channel = FlutterMethodChannel(name: "kirakara/stage_texture", binaryMessenger: registrar.messenger())
    super.init()
    foreground = registrar.viewController?.viewIfLoaded?.window?.windowScene?.activationState == .foregroundActive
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

  fileprivate func displays(for hostHandle: Int?) -> [[String: Any]] {
    guard let hostHandle, hostHandle > 0,
          let host = UnsafeMutableRawPointer(bitPattern: hostHandle) else { return [] }
    if audience?.host != host {
      guard let hide = ShowHostLibrary.shared.audienceCleanup(for: host) else { return [] }
      audience?.hide()
      audience = (host, hide)
    }
    return AudienceSceneDelegate.displays()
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

  func controllerDisconnected() {
    audience?.hide()
    windowChannel.invokeMethod("onControllerDisconnect", arguments: nil)
  }

  deinit {
    audience?.hide()
    detach()
  }
}
