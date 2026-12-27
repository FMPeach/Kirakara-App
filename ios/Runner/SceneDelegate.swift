import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  override func sceneDidBecomeActive(_ scene: UIScene) {
    super.sceneDidBecomeActive(scene)
    (UIApplication.shared.delegate as? AppDelegate)?.setForeground(true)
  }

  override func sceneWillResignActive(_ scene: UIScene) {
    (UIApplication.shared.delegate as? AppDelegate)?.setForeground(false)
    super.sceneWillResignActive(scene)
  }
}

class AudienceSceneDelegate: UIResponder, UIWindowSceneDelegate {
  static var onChange: (() -> Void)?
  private static var external: [String: UIWindowScene] = [:]

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
             options connectionOptions: UIScene.ConnectionOptions) {
    guard session.role == .windowExternalDisplayNonInteractive,
          let windowScene = scene as? UIWindowScene else { return }
    Self.external[session.persistentIdentifier] = windowScene
    Self.onChange?()
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    if Self.external[scene.session.persistentIdentifier] === scene { Self.onChange?() }
  }

  @available(iOS 26.0, *)
  func windowScene(_ windowScene: UIWindowScene,
                   didUpdateEffectiveGeometry previousEffectiveGeometry: UIWindowScene.Geometry) {
    Self.onChange?()
  }

  func windowScene(_ windowScene: UIWindowScene, didUpdate previousCoordinateSpace: UICoordinateSpace,
                   interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation,
                   traitCollection previousTraitCollection: UITraitCollection) {
    Self.onChange?()
  }

  func sceneDidDisconnect(_ scene: UIScene) {
    guard Self.external[scene.session.persistentIdentifier] === scene else { return }
    Self.external.removeValue(forKey: scene.session.persistentIdentifier)
    Self.onChange?()
  }

  static func displays() -> [[String: Any]] {
    let primary = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
      .first { $0.session.role == .windowApplication }
    var displays: [[String: Any]] = []
    if let primary {
      displays.append(display(primary, name: "iPad", primary: true))
    }
    for (index, id) in external.keys.sorted().enumerated() {
      if let scene = external[id] {
        displays.append(display(scene, name: "外接显示器 \(index + 1)", primary: false))
      }
    }
    return displays
  }

  private static func display(_ scene: UIWindowScene, name: String, primary: Bool) -> [String: Any] {
    let id = scene.session.persistentIdentifier
    let size = scene.screen.nativeBounds.size
    return [
      "id": id, "name": name, "isPrimary": primary, "isMirrored": scene.screen.mirrored != nil,
      "left": primary ? 0 : Int(UInt(bitPattern: (id as NSString).hash) % UInt(Int32.max)), "top": 0,
      "width": Int(size.width), "height": Int(size.height)
    ]
  }
}
