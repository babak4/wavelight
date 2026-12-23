/// Which column of the picture each note of a song has. There is one for each pitch that is heard often enough,
/// numbered from the lowest up.
struct NoteColumns {
    /// Those with columns of their own, in ascending order.
    private let pitches: [Double]

    var count: Int { pitches.count }

    /// `pitches` has one entry for each drop shown.
    init(pitches: [Double]) {
        let times = pitches.reduce(into: [Double: Int]()) { $0[$1, default: 0] += 1 }
        // A rare pitch, likely a stray, would leave its column all but empty. It has both fewer than a quarter of the
        // average number of entries, and fewer than 4, or in a long song than a 400th of them all. The second is so
        // that a melody keeps its notes apart beside a sequence repeated many times, which raises the average.
        let few = max(4, pitches.count / 400)
        self.pitches = times.filter { 4 * times.count * $0.value >= pitches.count || $0.value >= few }.keys.sorted()
    }

    /// The column of a pitch. One with none of its own takes that of the nearest which has, the lower if two are as
    /// near.
    func column(of pitch: Double) -> Int {
        pitches.indices.min { abs(pitches[$0] - pitch) < abs(pitches[$1] - pitch) } ?? 0
    }
}
