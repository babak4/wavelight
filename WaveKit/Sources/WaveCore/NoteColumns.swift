/// Which column of the picture each note of a song has. There is one for each pitch that is heard often enough,
/// numbered from the lowest up.
struct NoteColumns {
    /// Those with columns of their own, in ascending order.
    private let pitches: [Double]

    var count: Int { pitches.count }

    /// `pitches` has one entry for each drop shown.
    init(pitches: [Double]) {
        let times = pitches.reduce(into: [Double: Int]()) { $0[$1, default: 0] += 1 }
        // A rare pitch, likely a stray, would leave its column all but empty: one with fewer than a quarter of the
        // average number of entries.
        self.pitches = times.filter { 4 * times.count * $0.value >= pitches.count }.keys.sorted()
    }

    /// The column of a pitch. One with none of its own takes that of the nearest which has, the lower if two are as
    /// near.
    func column(of pitch: Double) -> Int {
        pitches.indices.min { abs(pitches[$0] - pitch) < abs(pitches[$1] - pitch) } ?? 0
    }
}
