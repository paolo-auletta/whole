import Testing
import WholeKit

struct AwakePresetsTests {
    @Test func stepThroughDurationBoundaries() {
        let hour = AwakeDuration.Component.hours
        let minute = AwakeDuration.Component.minutes
        #expect(hour.adjust(30, by: -1) == 30)
        #expect(hour.adjust(60, by: -1) == 1)
        #expect(hour.adjust(150, by: -3) == 30)
        #expect(minute.adjust(59, by: 1) == 60)
        #expect(minute.adjust(60, by: -1) == 59)
        #expect(minute.adjust(1, by: -1) == 1)
        #expect(hour.adjust(167 * 60 + 30, by: 1) == AwakeDuration.maximum)
        #expect(minute.adjust(AwakeDuration.maximum, by: 1) == AwakeDuration.maximum)
    }

    @Test func quickChoicesKeepTheOtherPartAndIncludeTheCurrentValue() {
        let hour = AwakeDuration.Component.hours
        let minute = AwakeDuration.Component.minutes
        #expect(!hour.quickChoices(for: 60).contains(0))
        #expect(!minute.quickChoices(for: 1).contains(0))
        #expect(minute.quickChoices(for: 61).starts(with: [0, 1, 5]))
        #expect(hour.quickChoices(for: 77 * 60).contains(77))
        #expect(!hour.quickChoices(for: 61).contains(168))
        #expect(minute.quickChoices(for: AwakeDuration.maximum) == [0])
    }

    @Test func editorDurations() {
        #expect(AwakePresets.Choice(input: "1h 25m") == .preset(.minutes(85)))
        #expect(AwakePresets.Choice(input: "45") == .preset(.minutes(45)))
        #expect(AwakePresets.Choice(input: "167h 59m")?.title == "167h59m")
        for invalid in ["", "0m", "169h", "infinity", "forever", "custom"] {
            #expect(AwakePresets.Choice(input: invalid) == nil)
        }
    }

    @Test func independentGridsRoundTrip() {
        var settings = AwakePresets()
        var choices = settings[.start]
        choices.swapAt(0, 5)
        choices[1] = .preset(.minutes(90))
        #expect((settings.replace(.start, with: choices)) == true)
        #expect(settings[.start].first == .custom)
        #expect(settings[.start][1].title == "1h 30m")
        #expect(
            (settings.replace(.extend, with: [.preset(.minutes(60)), .preset(.minutes(1)), .preset(.minutes(90))]))
                == true)
        #expect(AwakePresets(saved: settings.saved) == settings)
        var saved = settings.saved
        saved["start"] = ["0", "custom", "indefinitely", "15m", "30m", "45m"]
        #expect(AwakePresets(saved: saved)[.start] == AwakePresets()[.start])
        #expect(AwakePresets(saved: saved)[.extend] == settings[.extend])
    }

    @Test func invalidEditsDoNotLoseButtons() {
        var settings = AwakePresets()
        for bad in [
            AwakePresets.Choice.custom, .preset(.indefinitely), .preset(.minutes(0)),
            .preset(.minutes(30)), .preset(.minutes(AwakeDuration.maximum + 1)),
        ] {
            var choices = settings[.extend]
            choices[0] = bad
            #expect((settings.replace(.extend, with: choices)) == false)
        }
        #expect((settings.replace(.start, with: Array(settings[.start].dropLast()) + [.preset(.minutes(5))])) == false)
        #expect(settings == AwakePresets())
    }
}
