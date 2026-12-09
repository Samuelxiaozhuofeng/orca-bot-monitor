import Foundation
import Testing
@testable import OrcaMonitorCore

@Suite("提示音纯判定")
struct AlertSoundsTests {
    private func event(_ kind: MonitorEvent.Kind, key: String = UUID().uuidString) -> MonitorEvent {
        MonitorEvent(kind: kind, key: key, title: "标题", body: "内容", jump: .appOnly)
    }

    @Test("默认两款短音效互不相同、非无，且全部内置音效都对应真实系统文件与纯中文名")
    func defaultSoundsAndCatalogValid() {
        #expect(AlertSound.defaultFinished != .none)
        #expect(AlertSound.defaultNeedsYou != .none)
        #expect(AlertSound.defaultFinished != AlertSound.defaultNeedsYou)
        #expect(AlertSound.none.systemName == nil)
        #expect(AlertSound.none.label == "无")

        for sound in AlertSound.allCases {
            #expect(!sound.label.isEmpty)
            // 界面只给用户看中文名，不出现英文字母。
            #expect(sound.label.range(of: "[A-Za-z]", options: .regularExpression) == nil)
            if sound != .none {
                guard let name = sound.systemName else {
                    Issue.record("非无音效缺少系统名：\(sound.rawValue)")
                    continue
                }
                let path = "/System/Library/Sounds/\(name).aiff"
                #expect(FileManager.default.fileExists(atPath: path), "缺少系统音效文件：\(path)")
            }
        }
    }

    @Test("忙完与等你拍板各自响对应音效，新未读不响")
    func distinctSoundsAndUnreadSilent() {
        let cfg = AlertSoundConfig()
        #expect(AlertSoundPlanner.soundToPlay(for: [event(.botFinished)], config: cfg, orcaFrontmost: false) == .defaultFinished)
        #expect(AlertSoundPlanner.soundToPlay(for: [event(.workerFinished)], config: cfg, orcaFrontmost: false) == .defaultFinished)
        #expect(AlertSoundPlanner.soundToPlay(for: [event(.needsYou)], config: cfg, orcaFrontmost: false) == .defaultNeedsYou)
        #expect(AlertSoundPlanner.soundToPlay(for: [event(.unread)], config: cfg, orcaFrontmost: false) == nil)
        #expect(AlertSoundPlanner.soundToPlay(for: [], config: cfg, orcaFrontmost: false) == nil)
    }

    @Test("一轮内多件同类只响一声；既有拍板又有忙完优先拍板（拍板选无则回退忙完）")
    func singleSoundPerRound() {
        let cfg = AlertSoundConfig(isEnabled: true, finished: .pop, needsYou: .glass)
        let manyDone = [event(.botFinished), event(.botFinished), event(.workerFinished)]
        #expect(AlertSoundPlanner.soundToPlay(for: manyDone, config: cfg, orcaFrontmost: false) == .pop)

        let manyNeeds = [event(.needsYou), event(.needsYou), event(.needsYou)]
        #expect(AlertSoundPlanner.soundToPlay(for: manyNeeds, config: cfg, orcaFrontmost: false) == .glass)

        let mixed = [event(.botFinished), event(.needsYou), event(.unread)]
        #expect(AlertSoundPlanner.soundToPlay(for: mixed, config: cfg, orcaFrontmost: false) == .glass)

        let noNeedsSound = AlertSoundConfig(isEnabled: true, finished: .tink, needsYou: .none)
        #expect(AlertSoundPlanner.soundToPlay(for: mixed, config: noNeedsSound, orcaFrontmost: false) == .tink)
    }

    @Test("Orca 在最前台、总开关关闭、或对应项选「无」时均不响")
    func muteConditions() {
        let cfg = AlertSoundConfig(isEnabled: true, finished: .pop, needsYou: .glass)
        #expect(AlertSoundPlanner.soundToPlay(for: [event(.botFinished)], config: cfg, orcaFrontmost: true) == nil)
        #expect(AlertSoundPlanner.soundToPlay(for: [event(.needsYou)], config: cfg, orcaFrontmost: true) == nil)

        let off = AlertSoundConfig(isEnabled: false, finished: .pop, needsYou: .glass)
        #expect(AlertSoundPlanner.soundToPlay(for: [event(.botFinished)], config: off, orcaFrontmost: false) == nil)
        #expect(AlertSoundPlanner.soundToPlay(for: [event(.needsYou)], config: off, orcaFrontmost: false) == nil)

        let noFinished = AlertSoundConfig(isEnabled: true, finished: .none, needsYou: .hero)
        #expect(AlertSoundPlanner.soundToPlay(for: [event(.botFinished)], config: noFinished, orcaFrontmost: false) == nil)
        #expect(AlertSoundPlanner.soundToPlay(for: [event(.needsYou)], config: noFinished, orcaFrontmost: false) == .hero)
    }

    @Test("系统通知声音接管规则：提示音开着时两类通知静音避免叠响，新未读与关提示音时保留原样")
    func notificationSoundSuppression() {
        let on = AlertSoundConfig(isEnabled: true, finished: .pop, needsYou: .glass)
        #expect(AlertSoundPlanner.suppressesNotificationSound(for: .botFinished, config: on))
        #expect(AlertSoundPlanner.suppressesNotificationSound(for: .workerFinished, config: on))
        #expect(AlertSoundPlanner.suppressesNotificationSound(for: .needsYou, config: on))
        #expect(!AlertSoundPlanner.suppressesNotificationSound(for: .unread, config: on))

        // 即使某类音效选成「无」，提示音总开关仍开着，也不该退回系统默认通知声。
        let silentFinished = AlertSoundConfig(isEnabled: true, finished: .none, needsYou: .glass)
        #expect(AlertSoundPlanner.suppressesNotificationSound(for: .botFinished, config: silentFinished))

        // 提示音总开关关掉后，恢复原有系统通知声音行为。
        let off = AlertSoundConfig(isEnabled: false, finished: .pop, needsYou: .glass)
        #expect(!AlertSoundPlanner.suppressesNotificationSound(for: .botFinished, config: off))
        #expect(!AlertSoundPlanner.suppressesNotificationSound(for: .workerFinished, config: off))
        #expect(!AlertSoundPlanner.suppressesNotificationSound(for: .needsYou, config: off))
        #expect(!AlertSoundPlanner.suppressesNotificationSound(for: .unread, config: off))
    }
}
