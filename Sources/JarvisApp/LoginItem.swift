import Foundation
import JarvisCore
import ServiceManagement

extension AppModel {
  func refreshLoginItem() {
    guard Bundle.main.bundleURL.pathExtension == "app" else {
      loginItemState = .notFound
      return
    }
    let status: LoginItemState
    switch SMAppService.mainApp.status {
    case .notRegistered: status = .notRegistered
    case .enabled: status = .enabled
    case .requiresApproval: status = .requiresApproval
    case .notFound: status = .notFound
    @unknown default: status = .notFound
    }
    if status != loginItemState {
      loginItemState = status
      loginItemError = nil
    }
  }

  func configureLoginItem(arguments: [String]) {
    refreshLoginItem()
    applyLoginItem(loginItemState.action(onLaunch: arguments))
  }

  func setLoginItem(_ enabled: Bool) {
    refreshLoginItem()
    applyLoginItem(loginItemState.action(setting: enabled))
  }

  func openLoginItems() {
    SMAppService.openSystemSettingsLoginItems()
  }

  private func applyLoginItem(_ action: LoginItemState.Action?) {
    loginItemError = nil
    do {
      switch action {
      case .register: try SMAppService.mainApp.register()
      case .unregister: try SMAppService.mainApp.unregister()
      case .openSettings: openLoginItems()
      case nil: return
      }
      refreshLoginItem()
    } catch {
      refreshLoginItem()
      loginItemError = "Couldn't change Open at login. Check Login Items in System Settings."
    }
  }
}
