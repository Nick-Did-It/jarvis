import Foundation
import Testing

@testable import JarvisCore

private func gate(
  _ id: String = "app", title: String? = nil, _ target: TargetFacts? = nil,
  mode: ComputerUseMode = .drive
) -> GateContext {
  .init(mode: mode, killEngaged: false, frontmostBundleID: id, windowTitle: title,
    target: target, secureInputActive: false, actionsInLastSecond: 0)
}
private let spot = UIAction.click(
  .init(bundleID: "app", point: .init(1, 2)), button: .left, count: 1)

struct ControlLabelTests {
  @Test func consequentialLabelsAsk() {
    for label in ["Shut Down…", "Restart", "Sign Out", "Log Out", "Move to Bin", "Place bid",
      "Donate", "Enviar", "Senden", "OK", "Okay", "Yes", "Continue", "Confirm", "Proceed", "I agree"] {
      for facts in [TargetFacts(role: "AXButton", title: label), .init(role: "AXButton", label: label)] {
        #expect(evaluate(spot, gate("app", facts)) == .confirm(.sensitive), "\(label)")
        #expect(evaluate(.axPress(.init(bundleID: "app")), gate("app", facts, mode: .background))
          == .confirm(.sensitive), "\(label)")
      }
    }
  }

  // Short words only count as the whole label.
  @Test func shortWordsInsideALabelStayPromptFree() {
    for label in ["Book", "Token list", "Yesterday", "Continue reading the guide", "Confirmation email",
      "Forbidden", "Presets"] {
      #expect(evaluate(spot, gate("app", .init(role: "AXButton", title: label))) == .allow, "\(label)")
    }
  }

  @Test func anIdentifierAloneIsNotALabel() {
    for facts in [TargetFacts(role: "AXButton", identifier: "toolbar-item-4"),
      .init(role: "AXButton", title: " ", identifier: "x", label: "")] {
      #expect(evaluate(spot, gate("app", facts)) == .confirm(.unknown))
    }
    // It still counts as evidence of risk.
    #expect(evaluate(spot, gate("app", .init(role: "AXButton", title: "Item", identifier: "delete-all")))
      == .confirm(.sensitive))
  }
}

struct ShortcutGateTests {
  @Test func appSwitchingAndOpeningKeysAsk() {
    for key: KeyName in [.space, .tab] {
      for mods: Set<Modifier> in [[.command], [.command, .shift], [.command, .option]] {
        #expect(evaluate(.keyCombo(key: key, modifiers: mods), gate("com.apple.Notes"))
          == .confirm(.shortcut))
      }
    }
    let open = UIAction.keyCombo(key: .down, modifiers: [.command])
    #expect(evaluate(open, gate("com.apple.finder")) == .confirm(.shortcut))
    #expect(evaluate(open, gate("com.apple.Notes")) == .allow)
  }

  @Test func jarvisNeverPressesHisOwnShortcuts() {
    // Push-to-talk would let a web page open the mic as if a person had pressed the key.
    for mods: Set<Modifier> in [[.control], [.control, .shift]] {
      for role in ["AXTextField", "AXGroup", "AXButton"] {
        #expect(evaluate(.keyCombo(key: .space, modifiers: mods), gate("app", .init(role: role))) == .deny(.blocked))
      }
    }
  }

  @Test func theShortcutsItMayNotPressFollowSettings() {
    var custom = gate("app", .init(role: "AXTextField"))
    custom.hotkeys = [Hotkey(37, 2048), Hotkey(46, 2048), Hotkey(1, 2048)]
    for mods: Set<Modifier> in [[.option], [.option, .shift]] {
      #expect(evaluate(.keyCombo(key: .l, modifiers: mods), custom) == .deny(.blocked))
    }
    #expect(evaluate(.keyCombo(key: .space, modifiers: [.control]), custom) == .allow)
    // The same key with other modifiers is somebody else's shortcut.
    for mods: Set<Modifier> in [[], [.shift], [.option, .command]] {
      #expect(evaluate(.keyCombo(key: .l, modifiers: mods), custom) == .allow)
    }
  }

  @Test func spaceAsksWhereItPressesSomething() {
    let space = UIAction.keyCombo(key: .space, modifiers: [])
    for role in ["AXButton", "AXCheckBox", "AXPopUpButton", "AXMenuButton", "AXMenuItem", "AXWebArea"] {
      #expect(evaluate(space, gate("app", .init(role: role))) == .confirm(.shortcut))
    }
    for role in ["AXTextField", "AXTextArea", "AXGroup"] {
      #expect(evaluate(space, gate("app", .init(role: role))) == .allow)
    }
  }

  @Test func codeEditorsAndTerminalsAskBeforeTyping() {
    for id in ["com.google.antigravity", "com.openai.codex", "com.jetbrains.intellij",
      "com.jetbrains.pycharm.ce", "co.zeit.hyper", "com.exafunction.windsurf", "com.vscodium"] {
      let field = gate(id, .init(role: "AXTextArea"))
      #expect(evaluate(.typeText("y"), field) == .confirm(.terminal), "\(id)")
      #expect(evaluate(.keyCombo(key: .return, modifiers: []), field) == .confirm(.terminal), "\(id)")
    }
  }
}

struct BankPageTests {
  @Test func browserFamiliesAreRecognized() {
    for id in ["com.google.Chrome", "com.google.Chrome.canary", "com.google.Chrome.beta",
      "com.apple.Safari", "com.apple.SafariTechnologyPreview", "com.microsoft.edgemac.Dev",
      "com.brave.Browser.nightly", "org.mozilla.firefox", "org.mozilla.firefoxdeveloperedition",
      "org.mozilla.nightly", "com.vivaldi.Vivaldi", "com.operasoftware.Opera",
      "com.operasoftware.OperaGX", "app.zen-browser.zen", "org.chromium.Chromium",
      "company.thebrowser.Browser", "company.thebrowser.dia", "com.openai.atlas",
      "com.duckduckgo.macos.browser", "com.kagi.kagimacOS", "ai.perplexity.comet"] {
      #expect(isBrowser(id), "\(id)")
      #expect(isBrowser(id.uppercased()), "\(id)")
      #expect(evaluate(.say("hi"), gate(id)) == .deny(.blocked))
    }
    for id in ["org.mozilla.thunderbird", "com.google.drivefs", "com.apple.mail", "com.openai.codex", "app", ""] {
      #expect(!isBrowser(id), "\(id)")
    }
  }

  @Test func bankTitlesBlockTheBrowser() {
    for title in ["Wells Fargo - Accounts", "Capital One | Sign In", "Citibank Online", "Truist",
      "American Express US", "Vanguard: Balances", "Navy Federal", "E*TRADE", "Chase"] {
      #expect(evaluate(.say("hi"), gate("com.vivaldi.Vivaldi", title: title)) == .deny(.blocked), "\(title)")
    }
    for title in ["Cities of Europe", "Citizen science", "Team exercise plan", "The trade deadline",
      "Capital of Oneida County", "Docs"] {
      #expect(evaluate(.say("hi"), gate("com.vivaldi.Vivaldi", title: title)) == .allow, "\(title)")
    }
    // A bank tab cannot be opened from an ordinary page either.
    let tab = UIAction.axPress(.init(bundleID: "com.google.Chrome"))
    #expect(evaluate(tab, gate("com.google.Chrome", title: "Docs",
      .init(role: "AXRadioButton", title: "Wells Fargo"))) == .deny(.blocked))
  }
}

struct ModelLaunchTests {
  private let apps: [String: URL] = {
    func app(_ name: String) -> URL { URL(filePath: "/Applications/\(name).app") }
    return [
      "ableton live 11 suite": app("Ableton Live 11 Suite"), "ableton": app("Ableton Live 11 Suite"),
      "mail": app("Mail"), "email": app("Mail"), "terminal": app("Terminal"),
      "voice memos": app("Voice Memos"), "google chrome": app("Google Chrome"),
      "chrome": app("Google Chrome"),
    ]
  }()

  @Test func aSpokenNameCountsHoweverItWasSaid() {
    for (request, name) in [
      ("could you get Ableton going for me", "ableton"), ("fire up mableton please", "ableton"),
      ("I want to look at my email", "mail"), ("bring the voice memos app to the front", "voice memos"),
      ("get chrome up", "google chrome"),
    ] {
      #expect(AppResolver.mentions(apps[name]!, in: request, apps: apps), "\(request)")
    }
  }

  @Test func anAppTheUserNeverNamedDoesNotCount() {
    for request in ["what's the weather tomorrow", "I want to look at my email", "", "open it"] {
      #expect(!AppResolver.mentions(apps["terminal"]!, in: request, apps: apps), "\(request)")
    }
  }

  @Test func thePromptNamesTheAppPlainly() {
    let pending = PendingAction(
      .ui(.openApp("Terminal"), .launch, app: "Terminal", target: nil), origin: .roomAudio)
    #expect(pending.confirmationText
      == "Open Terminal? It wasn't part of your request. Click Confirm, or say cancel.")
  }
}

struct BankAddressTests {
  @Test func hostsMatchOnDomainBoundaries() {
    for host in ["chase.com", "secure.chase.com", "WWW.WellsFargo.com", "online.citi.com",
      "www.capitalone.com", "client.schwab.com", "public.com", "www.paypal.com", "mybank.bank",
      "onlinebanking.example.com", "checkout.stripe.com", "chase.com."] {
      #expect(isMoneyHost(host), "\(host)")
    }
    for host in ["purchase.com", "notchase.com", "chase.com.example.org", "republic.com", "citi.org",
      "cities.com", "foodbank.org", "docs.stripe.com", "example.com", "com", ""] {
      #expect(!isMoneyHost(host), "\(host)")
    }
  }

  @Test func aBankAddressBlocksWhateverTheTitleSays() {
    var page = gate("com.google.Chrome", title: "Welcome back")
    #expect(evaluate(.say("hi"), page) == .allow)
    page.pageHosts = ["example.com", "secure.chase.com"]
    #expect(evaluate(.say("hi"), page) == .deny(.blocked))
    #expect(evaluate(.scroll(dx: 0, dy: 1), page) == .deny(.blocked))
    page.pageHosts = ["example.com"]
    #expect(evaluate(.say("hi"), page) == .allow)
    // Nothing readable means the title decides, as before.
    page.pageHosts = []
    #expect(evaluate(.say("hi"), page) == .allow)
    page.windowTitle = "Wells Fargo"
    #expect(evaluate(.say("hi"), page) == .deny(.blocked))
  }

  @Test func onlyBrowsersAreCheckedByAddress() {
    var page = gate("com.apple.Notes", title: "Ideas")
    page.pageHosts = ["chase.com"]
    #expect(evaluate(.say("hi"), page) == .allow)
  }
}
