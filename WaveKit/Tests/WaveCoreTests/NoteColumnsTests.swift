import Testing
@testable import WaveCore

@Suite struct NoteColumnsTests {
    @Test func eachNoteHasItsColumn() {
        let columns = NoteColumns(pitches: [40, 52, 41, 90, 40, 52, 41, 90])
        #expect(columns.count == 4)
        #expect([40, 41, 52, 90].map(columns.column) == [0, 1, 2, 3])
    }

    @Test func rareNotesShareTheNearestColumn() {
        // 41 notes of 3 pitches: a quarter of the average is 3.4, so 90 is rare.
        let columns = NoteColumns(pitches: Array(repeating: 50, count: 20) + Array(repeating: 60, count: 20) + [90])
        #expect(columns.count == 2)
        #expect(columns.column(of: 90) == 1)
    }

    @Test func noNotesNoColumns() { #expect(NoteColumns(pitches: []).count == 0) }
}
