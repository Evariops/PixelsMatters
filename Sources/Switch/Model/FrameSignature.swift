/// What a frame shows, in brief: along each of `rows` rows spread over it, the sum of
/// R + G + B over each of `stretches` equal stretches. Rows rather than scattered pixels: read
/// in sequence, in place, a full-size frame takes a fraction of a ms.
///
/// Only the sampled rows are seen: a change between two of them (a thin progress bar, a line
/// of text in a full-size frame) goes unnoticed, which `LivePace.refresh` makes up for.
struct FrameSignature: Sendable {
    static let rows = 64
    static let stretches = 16
    /// Average change, in levels of 255 per channel, below which a stretch is the same: the
    /// display's brightness adapting re-tints every frame by a level or two.
    static let tolerance = 4

    let width: Int
    let height: Int
    /// Pixels summed per stretch.
    private let stretchPixels: Int
    private var sums: [UInt32]

    /// A BGRA frame, `rowBytes` per row, read in place.
    init(bgra base: UnsafeRawPointer, width: Int, height: Int, rowBytes: Int) {
        self.width = width
        self.height = height
        stretchPixels = max(1, width / Self.stretches)
        sums = [UInt32](repeating: 0, count: Self.rows * Self.stretches)
        let rows = min(height, Self.rows)
        let stretches = min(Self.stretches, width / stretchPixels)
        for index in 0..<rows {
            let row = base + (index * height / rows + height / rows / 2) * rowBytes
            for stretch in 0..<stretches {
                let start = (row + stretch * stretchPixels * 4).assumingMemoryBound(to: UInt8.self)
                var sum: UInt32 = 0
                for x in 0..<stretchPixels {
                    let pixel = start + x * 4  // BGRA: the alpha byte is left out
                    sum += UInt32(pixel[0]) + UInt32(pixel[1]) + UInt32(pixel[2])
                }
                sums[index * Self.stretches + stretch] = sum
            }
        }
    }

    /// Signatures of two sizes don't compare: their rows and stretches cover other pixels.
    func isComparable(to other: FrameSignature) -> Bool {
        width == other.width && height == other.height
    }

    /// The rows where some stretch changed by more than `tolerance` on average: a video, a
    /// scroll, text coming in show; a global re-tint doesn't (0: any change shows). `old` is of
    /// the same size.
    func changedRows(since old: FrameSignature, tolerance: Int = Self.tolerance) -> Int {
        let threshold = Int64(tolerance * 3 * stretchPixels)
        return (0..<Self.rows)
            .count { row in
                (row * Self.stretches..<(row + 1) * Self.stretches)
                    .contains { abs(Int64(sums[$0]) - Int64(old.sums[$0])) > threshold }
            }
    }
}
