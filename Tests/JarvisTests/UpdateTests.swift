import Foundation
import JarvisCore
import Testing

struct UpdateTests {
  @Test func numericVersionOrder() throws {
    let ordered = try ["0.0.0", "v0.2.0", "0.2.10", "0.10.0", "1.0.0", "10.0.0"].map {
      try #require(AppVersion($0))
    }
    #expect(ordered.reversed().sorted() == ordered)
    #expect(ordered[1] == AppVersion("0.2.0"))
    #expect(ordered[1].description == "0.2.0")
  }

  @Test func malformedTags() {
    for tag in [
      "", "1", "1.2", "1.2.3.4", "v.1.2", "1..2", "1.2.", "1.2.3.", "vv1.2.3", "V1.2.3",
      "01.2.3", "1.02.3", "1.2.03", "1.-2.3", "+1.2.3", "1.2.٣", " 1.2.3", "1.2.3\n",
      "1.2.3-beta", "1.2.3+build", "1.2.\(UInt.max)0",
    ] {
      #expect(AppVersion(tag) == nil, "Accepted \(tag)")
    }
  }

  @Test func weeklySchedule() {
    let now = Date(timeIntervalSince1970: 1_000_000)
    var config = Config()
    #expect(!UpdateSchedule.isDue(config, now: now))
    config.checkUpdatesWeekly = true
    #expect(UpdateSchedule.isDue(config, now: now))
    #expect(!UpdateSchedule.isDue(config, lastAttempt: now, now: now))
    #expect(UpdateSchedule.isDue(config, lastAttempt: now.addingTimeInterval(-604800), now: now))
    config.strictLocalOnly = true
    #expect(!UpdateSchedule.isDue(config, now: now))
    config.lastUpdateCheck = now.addingTimeInterval(-604800)
    #expect(!UpdateSchedule.isDue(config, now: now))
    config.strictLocalOnly = false
    #expect(UpdateSchedule.isDue(config, now: now))
    config.lastUpdateCheck = now.addingTimeInterval(-604799)
    #expect(!UpdateSchedule.isDue(config, now: now))
    config.lastUpdateCheck = now.addingTimeInterval(1)
    #expect(!UpdateSchedule.isDue(config, now: now))
  }

  @Test func updateSettingsDecodeIndependently() throws {
    for json in ["{}", #"{"checkUpdatesWeekly":"yes","lastUpdateCheck":true}"#] {
      let config = try JSONDecoder().decode(Config.self, from: Data(json.utf8))
      #expect(!config.checkUpdatesWeekly)
      #expect(config.lastUpdateCheck == nil)
    }
    let data = Data(#"{"checkUpdatesWeekly":true,"lastUpdateCheck":"bad","strictLocalOnly":true}"#.utf8)
    var config = try JSONDecoder().decode(Config.self, from: data)
    #expect(config.checkUpdatesWeekly && config.strictLocalOnly)
    #expect(config.lastUpdateCheck == nil)
    config.lastUpdateCheck = Date(timeIntervalSince1970: 12345)
    #expect(try JSONDecoder().decode(Config.self, from: JSONEncoder().encode(config)) == config)
  }
}
