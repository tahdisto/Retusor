import CoreGraphics
import Foundation

/// Perspective from lines drawn along things that should stand upright or lie level.
public enum GuidedUpright {
    /// The perspective and turn that bring every guide closest to its axis. One line only turns the photo; upright
    /// lines set Vertical and level ones Horizontal.
    public static func solve(_ guides: [PerspectiveGuide], frame: PixelSize) -> (vertical: Double, horizontal: Double, angle: Double) {
        let guides = guides.filter(\.isLongEnough)
        guard !guides.isEmpty else { return (0, 0, 0) }
        let width = Double(frame.width), height = Double(frame.height)
        let isUpright = guides.map { abs($0.end.y - $0.start.y) * height >= abs($0.end.x - $0.start.x) * width }
        // Unknowns are the parts of each slider's range: vertical, horizontal, angle.
        var active = [2]
        if guides.count > 1 {
            if isUpright.contains(true) { active.append(0) }
            if isUpright.contains(false) { active.append(1) }
        }

        /// How far each line leans from its axis, in radians, with a slight pull toward smaller corrections. Two lines leave one
        /// of three numbers open; with less of a pull the solver may follow it to the end of a slider.
        func residuals(_ values: [Double]) -> [Double] {
            var geometry = GeometrySettings()
            geometry.vertical = values[0] * 100
            geometry.horizontal = values[1] * 100
            geometry.angle = values[2] * 45
            let transform = GeometryTransform(uncropped: geometry, source: frame)
            let leans = zip(guides, isUpright).map { guide, upright -> Double in
                let start = transform.outputPoint(ofGuide: guide.start), end = transform.outputPoint(ofGuide: guide.end)
                let dx = end.x - start.x, dy = end.y - start.y
                return upright ? atan(dx / dy) : atan(dy / dx)
            }
            return leans.map { $0.isFinite ? $0 : 1 } + values.map { $0 * 1e-2 }
        }

        var values = [0.0, 0.0, 0.0]
        var damping = 1e-3
        var current = residuals(values)
        func cost(_ residuals: [Double]) -> Double { residuals.reduce(0) { $0 + $1 * $1 } }
        for _ in 0..<40 {
            let columns = active.map { index -> [Double] in
                var nudged = values
                nudged[index] += 1e-5
                return zip(residuals(nudged), current).map { ($0 - $1) / 1e-5 }
            }
            var normal = columns.map { a in columns.map { b in zip(a, b).reduce(0) { $0 + $1.0 * $1.1 } } }
            for index in normal.indices { normal[index][index] *= 1 + damping }
            let gradient = columns.map { column in -zip(column, current).reduce(0) { $0 + $1.0 * $1.1 } }
            guard let step = solveLinear(normal, gradient) else { break }
            var next = values
            for (slot, index) in active.enumerated() { next[index] = min(1, max(-1, values[index] + step[slot])) }
            let nextResiduals = residuals(next)
            if cost(nextResiduals) < cost(current) {
                values = next
                current = nextResiduals
                damping /= 4
            } else {
                damping *= 8
                if damping > 1e8 { break }
            }
        }
        return (values[0] * 100, values[1] * 100, values[2] * 45)
    }

    /// Gaussian elimination, for the two or three unknowns there are.
    private static func solveLinear(_ matrix: [[Double]], _ right: [Double]) -> [Double]? {
        var rows = zip(matrix, right).map { $0 + [$1] }
        let count = rows.count
        for column in 0..<count {
            guard let pivot = (column..<count).max(by: { abs(rows[$0][column]) < abs(rows[$1][column]) }),
                  abs(rows[pivot][column]) > 1e-18 else { return nil }
            rows.swapAt(column, pivot)
            for row in 0..<count where row != column {
                let factor = rows[row][column] / rows[column][column]
                for index in column...count { rows[row][index] -= factor * rows[column][index] }
            }
        }
        return (0..<count).map { rows[$0][count] / rows[$0][$0] }
    }
}
