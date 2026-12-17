import JarvisCore
import Testing

struct LoginItemTests {
  @Test func launchIsOptInAndDoesNotOverrideSystemSettings() {
    let flag = "--enable-login-item"
    for state: LoginItemState in [.notRegistered, .enabled, .requiresApproval, .notFound] {
      #expect(state.action(onLaunch: []) == nil)
      #expect(state.action(onLaunch: [flag + "=false"]) == nil)
      let expected: LoginItemState.Action? = state == .notRegistered ? .register : nil
      #expect(state.action(onLaunch: [flag, flag]) == expected)
    }
  }

  @Test func toggleUsesCurrentRegistration() {
    #expect(LoginItemState.notRegistered.action(setting: true) == .register)
    #expect(LoginItemState.notRegistered.action(setting: false) == nil)
    #expect(LoginItemState.enabled.action(setting: true) == nil)
    #expect(LoginItemState.enabled.action(setting: false) == .unregister)
    #expect(LoginItemState.requiresApproval.action(setting: true) == .openSettings)
    #expect(LoginItemState.requiresApproval.action(setting: false) == .unregister)
    #expect(LoginItemState.notFound.action(setting: true) == nil)
    #expect(LoginItemState.notFound.action(setting: false) == nil)
    #expect(LoginItemState.enabled.caption == nil)
    #expect(LoginItemState.notRegistered.caption == nil)
    #expect(LoginItemState.requiresApproval.caption?.contains("Login Items") == true)
    #expect(LoginItemState.notFound.caption?.contains("Jarvis.app") == true)
  }
}
