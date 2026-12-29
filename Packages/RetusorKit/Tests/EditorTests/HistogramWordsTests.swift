import Testing
@testable import Editor

@Suite struct HistogramWordsTests {
    @Test func theMarksSayWhatIsLost() {
        #expect(HistogramWords.help(.highlights, share: 0.024, isOn: false) == "Detail is lost in the highlights, on 2.4% of the photo. Click to mark it in red.")
        #expect(HistogramWords.help(.shadows, share: 0.31, isOn: false) == "Detail is lost in the shadows, on 31% of the photo. Click to mark it in blue.")
        #expect(HistogramWords.help(.shadows, share: 0.31, isOn: true) == "Detail is lost in the shadows, on 31% of the photo. Click to stop marking it in blue.")
        #expect(HistogramWords.help(.shadows, share: 1, isOn: false).contains("on 100% of the photo"))
    }

    @Test func littleIsNotNothing() {
        #expect(HistogramWords.help(.highlights, share: 0.0004, isOn: false).contains("on less than 0.1% of the photo"))
        #expect(HistogramWords.help(.highlights, share: 0.0001, isOn: false) == "Nothing is clipped in the highlights. Click to mark such places in red as soon as there are any.")
        #expect(HistogramWords.help(.shadows, share: nil, isOn: true) == "Nothing is clipped in the shadows. Click to stop marking such places in blue.")
        // Paper is never as white or as black as a screen, whatever is lost in it.
        #expect(HistogramWords.help(.highlights, share: 0, isPrint: true, isOn: false) == "Nothing is clipped in the highlights. The white of the paper isn't counted. Click to mark such places in red as soon as there are any.")
        #expect(HistogramWords.help(.shadows, share: 0, isPrint: true, isOn: true) == "Nothing is clipped in the shadows. The black of the paper isn't counted. Click to stop marking such places in blue.")
        #expect(!HistogramWords.isLost(0.0002) && HistogramWords.isLost(0.0003) && !HistogramWords.isLost(nil))
    }
}
