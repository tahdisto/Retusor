import Testing
@testable import Editor

@Suite struct TypedNumberTests {
    /// Whatever the region says, both marks are on the keyboard and both are meant.
    @Test func eitherDecimalMarkWorks() {
        #expect(TypedNumber.value(of: "1.5") == 1.5 && TypedNumber.value(of: "1,5") == 1.5)
        #expect(TypedNumber.value(of: "-0,25") == -0.25 && TypedNumber.value(of: "−0.25") == -0.25 && TypedNumber.value(of: "+2") == 2)
        #expect(TypedNumber.value(of: " .5 ") == 0.5 && TypedNumber.value(of: "7.") == 7)
    }

    @Test func thousandsAreNotFractions() {
        #expect(TypedNumber.value(of: "5,200", isWhole: true) == 5200 && TypedNumber.value(of: "5 200", isWhole: true) == 5200 && TypedNumber.value(of: "5.200", isWhole: true) == 5200)
        #expect(TypedNumber.value(of: "1,250") == 1.25 && TypedNumber.value(of: "12.5", isWhole: true) == 12.5)
        #expect(TypedNumber.value(of: "1,234.5") == 1234.5 && TypedNumber.value(of: "1.234,5") == 1234.5)
    }

    @Test func whatIsNotANumberIsNothing() {
        for text in ["", "-", ".", "abc", "1..2", "1-2", "nan", "inf", "0x10", "1e5"] { #expect(TypedNumber.value(of: text) == nil, "\(text)") }
    }
}
