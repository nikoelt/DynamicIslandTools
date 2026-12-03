// SPDX-License-Identifier: GPL-3.0-only
// Ported from Gesturefy (github.com/Robbendebiene/Gesturefy), GPL-3.0:
// core/utils/pattern-constructor.mjs, core/utils/matching-algorithms.mjs and
// core/utils/commons.mjs (vectorDirectionDifference).
// Copyright (C) Robbendebiene; MacTools adaptation (C) 2026 MacTools contributors.

import Foundation

/// A drawn shape as Gesturefy stores it: the straight segments between the points where the
/// stroke changed direction. Coordinates are y-down, as CSS pixels and Quartz events are.
typealias GesturePattern = [[Double]]

/// Gesturefy's angle difference of two vectors, in [-1, 1): 0 is the same direction.
func vectorDirectionDifference(_ v1x: Double, _ v1y: Double, _ v2x: Double, _ v2y: Double) -> Double {
    var angleDifference = atan2(v1x, v1y) - atan2(v2x, v2y)
    if angleDifference > .pi { angleDifference -= 2 * .pi }
    else if angleDifference <= -.pi { angleDifference += 2 * .pi }
    return angleDifference / .pi
}

/// Gesturefy's `PatternConstructor`: builds a pattern from pointer points as they arrive.
struct PatternConstructor {
    /// Gesturefy's defaults: a 0.12 direction change and 10 points between samples.
    var differenceThreshold = 0.12
    var distanceThreshold = 10.0

    private var lastExtracted: (x: Double, y: Double)?
    private var previousPoint: (x: Double, y: Double)?
    private var lastPoint: (x: Double, y: Double)?
    private var previousVector: (x: Double, y: Double)?
    private var extractedVectors: GesturePattern = []

    mutating func addPoint(x: Double, y: Double) {
        if let previous = previousPoint {
            let newVX = x - previous.x, newVY = y - previous.y
            if hypot(newVX, newVY) > distanceThreshold {
                if let vector = previousVector {
                    let difference = vectorDirectionDifference(vector.x, vector.y, newVX, newVY)
                    if abs(difference) > differenceThreshold, let extracted = lastExtracted {
                        extractedVectors.append([previous.x - extracted.x, previous.y - extracted.y])
                        previousVector = (newVX, newVY)
                        lastExtracted = previous
                    }
                } else {
                    previousVector = (newVX, newVY)
                }
                previousPoint = (x, y)
            }
        } else {
            lastExtracted = (x, y)
            previousPoint = (x, y)
        }
        lastPoint = (x, y)
    }

    var pattern: GesturePattern {
        guard let lastPoint, let lastExtracted else { return [] }
        return extractedVectors + [[lastPoint.x - lastExtracted.x, lastPoint.y - lastExtracted.y]]
    }
}

enum GesturefyMatcher {
    /// Gesturefy's default `deviationTolerance`.
    static let maximumDeviation = 0.15
    /// MacTools addition: the best shape must beat the runner-up by this much, so a stroke
    /// halfway between two shapes runs neither.
    static let runnerUpMargin = 0.05

    enum Match<ID> {
        case match(ID)
        /// Two candidates fit about equally well: run neither.
        case ambiguous
        case none
    }

    /// Gesturefy's "combined" matching: DTW filters, then DTW plus proportion ranks. A gesture may
    /// have several samples (BetterTouchTool's variations); each gesture scores its closest one,
    /// and only different gestures compete for the runner-up margin.
    static func match<ID: Hashable>(_ pattern: GesturePattern, in candidates: [(id: ID, pattern: GesturePattern)]) -> Match<ID> {
        guard !pattern.isEmpty else { return .none }
        var best: [ID: Double] = [:]
        for candidate in candidates where !candidate.pattern.isEmpty {
            let byDTW = similarityByDTW(pattern, candidate.pattern)
            guard byDTW <= maximumDeviation else { continue }
            let score = byDTW + similarityByProportion(pattern, candidate.pattern)
            best[candidate.id] = min(best[candidate.id] ?? .infinity, score)
        }
        let scored = best.sorted { $0.value < $1.value }
        guard let winner = scored.first else { return .none }
        if scored.count > 1, scored[1].value - winner.value < runnerUpMargin { return .ambiguous }
        return .match(winner.key)
    }

    static func closest<ID: Hashable>(to pattern: GesturePattern, in candidates: [(id: ID, pattern: GesturePattern)]) -> ID? {
        if case let .match(id) = match(pattern, in: candidates) { return id }
        return nil
    }

    /// 0 = identical, 1 = maximum mismatch.
    static func similarityByProportion(_ a: GesturePattern, _ b: GesturePattern) -> Double {
        let totalA = magnitude(a), totalB = magnitude(b)
        guard totalA > 0, totalB > 0 else { return 1 }
        var totalDifference = 0.0
        var i = 0, j = 0
        var startA = 0.0, startB = 0.0
        while i < a.count, j < b.count {
            let vectorA = a[i], vectorB = b[j]
            let endA = startA + hypot(vectorA[0], vectorA[1]) / totalA
            let endB = startB + hypot(vectorB[0], vectorB[1]) / totalB
            let overlap = max(0, min(endA, endB) - max(startA, startB))
            if endA > endB { j += 1; startB = endB }
            else if endA < endB { i += 1; startA = endA }
            else { i += 1; j += 1; startA = endA; startB = endB }
            let difference = abs(vectorDirectionDifference(vectorA[0], vectorA[1], vectorB[0], vectorB[1]))
            totalDifference += difference * overlap
        }
        return totalDifference
    }

    /// Gesturefy's modified dynamic time warping. 0 = identical, 1 = maximum mismatch.
    static func similarityByDTW(_ a: GesturePattern, _ b: GesturePattern) -> Double {
        let rows = a.count, columns = b.count
        guard rows > 0, columns > 0 else { return 1 }
        var table = Array(repeating: Array(repeating: Double.infinity, count: columns), count: rows)
        for i in 0..<rows {
            for j in 0..<columns {
                let cost = abs(vectorDirectionDifference(a[i][0], a[i][1], b[j][0], b[j][1]))
                if i != 0, j != 0 { table[i][j] = cost + min(table[i - 1][j], table[i][j - 1], table[i - 1][j - 1]) }
                else if i != 0 { table[i][j] = cost + table[i - 1][j] }
                else if j != 0 { table[i][j] = cost + table[i][j - 1] }
                else { table[i][j] = cost }
            }
        }
        return table[rows - 1][columns - 1] / Double(max(rows, columns))
    }

    private static func magnitude(_ pattern: GesturePattern) -> Double {
        pattern.reduce(0) { $0 + hypot($1[0], $1[1]) }
    }
}
