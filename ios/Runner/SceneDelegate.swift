import Flutter
import UIKit

class SceneDelegate: FlutterSceneDelegate {
  private(set) static weak var controllerScene: UIWindowScene?
  private static let controller = UIStoryboard(name: "Main", bundle: nil).instantiateInitialViewController()
  private var unregisterAudience: (() -> Void)?

  private func registerAudience(in scene: UIScene) {
    #if compiler(>=6.4) && !targetEnvironment(macCatalyst)
    if #available(iOS 27.0, *), scene.session.role == .windowApplication,
       unregisterAudience == nil, let root = window?.rootViewController {
      let configuration = UISceneConfiguration()
      configuration.delegateClass = AudienceSceneDelegate.self
      let registration = root.registerSceneAccessory(
        .externalNonInteractive(sceneConfiguration: configuration))
      unregisterAudience = { [weak root] in root?.unregisterSceneAccessory(registration) }
      registration.isEnabled = true
    }
    #endif
  }

  override func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
                      options connectionOptions: UIScene.ConnectionOptions) {
    guard session.role == .windowApplication, let scene = scene as? UIWindowScene else { return }
    if let existing = Self.controllerScene, existing !== scene {
      let app = UIApplication.shared
      if #available(iOS 17.0, *) {
        app.activateSceneSession(for: UISceneSessionActivationRequest(session: existing.session))
      } else {
        app.requestSceneSessionActivation(existing.session, userActivity: nil, options: nil)
      }
      app.requestSceneSessionDestruction(session, options: nil)
      return
    }
    Self.controllerScene = scene
    let mainWindow = UIWindow(windowScene: scene)
    mainWindow.rootViewController = Self.controller
    window = mainWindow
    super.scene(scene, willConnectTo: session, options: connectionOptions)
    mainWindow.makeKeyAndVisible()
    registerAudience(in: scene)
  }

  override func sceneDidBecomeActive(_ scene: UIScene) {
    guard Self.controllerScene === scene else { return }
    super.sceneDidBecomeActive(scene)
    registerAudience(in: scene)
    setForeground(true)
  }

  override func sceneWillResignActive(_ scene: UIScene) {
    guard Self.controllerScene === scene else { return }
    setForeground(false)
    super.sceneWillResignActive(scene)
  }

  override func sceneDidEnterBackground(_ scene: UIScene) {
    guard Self.controllerScene === scene else { return }
    stageBridge?.airPlay.stop()
    setForeground(false)
    super.sceneDidEnterBackground(scene)
  }

  override func sceneDidDisconnect(_ scene: UIScene) {
    guard Self.controllerScene === scene else { return }
    setForeground(false)
    stageBridge?.controllerDisconnected()
    unregisterAudience?()
    unregisterAudience = nil
    super.sceneDidDisconnect(scene)
    window?.rootViewController = nil
    window = nil
    Self.controllerScene = nil
  }

  private var stageBridge: StageBridge? {
    let controller = window?.rootViewController as? FlutterViewController
    return controller?.engine.valuePublished(byPlugin: "KirakaraStage") as? StageBridge
  }

  private func setForeground(_ active: Bool) {
    stageBridge?.foreground = active
    UIApplication.shared.isIdleTimerDisabled = active
  }
}

class AudienceSceneDelegate: UIResponder, UIWindowSceneDelegate {
  static var onChange: (() -> Void)?
  private static var external: [UIWindowScene] = []

  func scene(_ scene: UIScene, willConnectTo session: UISceneSession,
             options connectionOptions: UIScene.ConnectionOptions) {
    guard session.role == .windowExternalDisplayNonInteractive,
          let windowScene = scene as? UIWindowScene else { return }
    if let index = Self.external.firstIndex(where: {
      $0.session.persistentIdentifier == session.persistentIdentifier
    }) {
      Self.external[index] = windowScene
    } else {
      Self.external.append(windowScene)
    }
    Self.onChange?()
  }

  func sceneDidBecomeActive(_ scene: UIScene) {
    if Self.external.contains(where: { $0 === scene }) { Self.onChange?() }
  }

  func sceneWillEnterForeground(_ scene: UIScene) {
    if Self.external.contains(where: { $0 === scene }) { Self.onChange?() }
  }

  #if compiler(>=6.2)
  @available(iOS 26.0, *)
  func windowScene(_ windowScene: UIWindowScene,
                   didUpdateEffectiveGeometry previousEffectiveGeometry: UIWindowScene.Geometry) {
    Self.onChange?()
  }
  #endif

  func windowScene(_ windowScene: UIWindowScene, didUpdate previousCoordinateSpace: UICoordinateSpace,
                   interfaceOrientation previousInterfaceOrientation: UIInterfaceOrientation,
                   traitCollection previousTraitCollection: UITraitCollection) {
    Self.onChange?()
  }

  func sceneDidDisconnect(_ scene: UIScene) {
    guard let index = Self.external.firstIndex(where: { $0 === scene }) else { return }
    Self.external.remove(at: index)
    Self.onChange?()
  }

  static func displays() -> [[String: Any]] {
    guard let primary = SceneDelegate.controllerScene else { return [] }
    var displays = [display(primary, name: "iPad", token: nil)]
    let byToken = Dictionary(grouping: external, by: displayToken)
    for (index, scene) in external.enumerated() {
      let token = displayToken(scene)
      guard byToken[token]?.count == 1 else { continue }
      displays.append(display(scene, name: "外接显示器 \(index + 1)", token: token))
    }
    return displays
  }

  private static func displayToken(_ scene: UIWindowScene) -> Int {
    let id = scene.session.persistentIdentifier as NSString
    return Int(UInt(bitPattern: id.hash) % UInt(Int32.max))
  }

  private static func display(_ scene: UIWindowScene, name: String, token: Int?) -> [String: Any] {
    let bounds: CGRect
    #if compiler(>=6.2)
    if #available(iOS 26.0, *) {
      bounds = scene.effectiveGeometry.coordinateSpace.bounds
    } else {
      bounds = scene.coordinateSpace.bounds
    }
    #else
    bounds = scene.coordinateSpace.bounds
    #endif
    let scale = scene.screen.scale
    let size = bounds.isEmpty ? scene.screen.nativeBounds.size :
      CGSize(width: (bounds.width * scale).rounded(), height: (bounds.height * scale).rounded())
    return [
      "id": scene.session.persistentIdentifier, "name": name, "isPrimary": token == nil,
      "isMirrored": scene.screen.mirrored != nil, "left": token ?? 0, "top": 0,
      "width": Int(size.width), "height": Int(size.height)
    ]
  }
}
