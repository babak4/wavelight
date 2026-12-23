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

    @Test func aMelodyOverARepeatedSequenceKeepsItsNotesApart() {
        // 8 notes 75 times each, and 12 heard 8 times each: under a quarter of the average of 34.8.
        let sequence = (0..<600).map { Double(40 + $0 % 8) }, lead = (0..<96).map { Double(60 + $0 % 12) }
        let columns = NoteColumns(pitches: sequence + lead)
        #expect(columns.count == 20)
        #expect((Array(40..<48) + Array(60..<72)).map { columns.column(of: Double($0)) } == Array(0..<20))

        // A stray heard once among them still shares.
        let strayed = NoteColumns(pitches: sequence + lead + [90])
        #expect(strayed.count == 20)
        #expect(strayed.column(of: 90) == 19)
    }

    @Test func inALongSongAStrayHeardAFewTimesStillShares() {
        // 10,005 notes, so one heard fewer than 25 times may be rare.
        let often = Array(repeating: 50.0, count: 5000) + Array(repeating: 60.0, count: 5000)
        let columns = NoteColumns(pitches: often + Array(repeating: 90, count: 5))
        #expect(columns.count == 2)
        #expect(columns.column(of: 90) == 1)
    }

    @Test func aPitchWithNoColumnTakesTheNearestOne() {
        let columns = NoteColumns(pitches: Array(repeating: 50, count: 20) + Array(repeating: 60, count: 20) + [55])
        #expect(columns.count == 2)
        // As near to the one as to the other, it takes the lower.
        #expect(columns.column(of: 55) == 0)
        // So does a pitch that is not in the song at all.
        #expect([20, 54, 56, 100].map(columns.column) == [0, 0, 1, 1])
    }

    @Test func noNotesNoColumns() { #expect(NoteColumns(pitches: []).count == 0) }
}
