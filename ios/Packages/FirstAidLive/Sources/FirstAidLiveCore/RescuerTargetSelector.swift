import FirstAidVisionMath

/// Associates human-pose candidates over time and waits for a stable observation
/// before permitting a CPR target to enter the coaching pipeline.
///
/// It retains a locked identity briefly when Vision drops a frame, but reports
/// that measurement is unavailable during that grace period. That prevents a
/// one-frame occlusion from reassigning a patient or bystander as the rescuer.
public struct RescuerTargetSelector {
    private static let associationDistanceInShoulderWidths = 1.25
    /// A single person's apparent shoulder width changes gradually between
    /// adjacent processed frames. A twofold jump is far more likely to be the
    /// nearby patient inheriting the lock than an instantaneous camera zoom.
    private static let maximumAssociationShoulderScaleRatio = 1.75
    private static let initialLockObservationMs = 300.0
    private static let lostTargetGraceMs = 500.0
    private static let requiredTakeoverScoreLead = 0.15
    private static let takeoverObservationMs = 400.0

    /// A relative wrist displacement smaller than this is pose-estimation noise,
    /// not useful evidence that a body is repeatedly performing compressions.
    private static let minimumRelativeWristDisplacement = 0.10
    private static let fullMotionDisplacement = 0.25
    /// Motion must be able to exceed the 0.15 takeover hysteresis even when a
    /// still patient won an equal-confidence geometric tie before CPR began.
    private static let motionEvidenceWeight = 0.20
    private static let motionTrackRetentionMs = 500.0

    private struct PendingTarget {
        var candidate: PoseCandidate
        let firstObservedAtMs: Double
    }

    private struct LockedTarget {
        var candidate: PoseCandidate
        var lastObservedAtMs: Double
    }

    private struct ScoredCandidate {
        let candidate: PoseCandidate
        let score: Double
    }

    /// Only hand-held mode maintains these short geometric histories. They hold
    /// pose data, not images or a person identifier, and decay as soon as a body
    /// is absent.
    private struct MotionTrack {
        var candidate: PoseCandidate
        var lastRelativeWristY: Double?
        var lastDirection: Int
        var evidence: Double
        var lastObservedAtMs: Double
    }

    private let mode: CprCameraMode
    private var pending: PendingTarget?
    private var locked: LockedTarget?
    private var pendingTakeover: PendingTarget?
    private var motionTracks: [MotionTrack] = []
    private var lastInputAtMs: Double?

    public init(mode: CprCameraMode) {
        self.mode = mode
    }

    public mutating func select(_ candidates: [PoseCandidate], atMs: Double) -> RescuerSelection {
        guard atMs.isFinite else {
            resetState()
            return .searching
        }
        if let lastInputAtMs {
            if atMs < lastInputAtMs {
                resetState()
                self.lastInputAtMs = atMs
                return .searching
            }
            if atMs - lastInputAtMs > Self.lostTargetGraceMs {
                // No Vision callback means there was no continuous observation.
                // A body appearing after a long camera/inference gap must earn a
                // fresh 300 ms lock instead of inheriting pending or locked state.
                resetState()
            }
        }
        lastInputAtMs = atMs

        let credible = candidates.filter(Self.isCredible)
        let scored = scoredCandidates(from: credible, atMs: atMs)

        if let locked, atMs - locked.lastObservedAtMs > Self.lostTargetGraceMs {
            // Empty callbacks advance input time but never observation time. Check
            // the latter before association so a body cannot revive an expired
            // identity merely by reappearing near its former location.
            self.locked = nil
            pendingTakeover = nil
        }

        if let locked,
           let observed = Self.associatedCandidate(with: locked.candidate, in: scored)
        {
            self.locked = LockedTarget(candidate: observed.candidate, lastObservedAtMs: atMs)

            // `observed` and every alternative come from this same Vision result,
            // so value equality identifies the exact chosen observation. Do not
            // reuse the much wider cross-frame association radius here: a
            // rescuer leaning over a patient can put two distinct torso centers
            // within one shoulder width, and both must remain takeover candidates.
            let alternatives = scored.filter { $0.candidate != observed.candidate }
            if let superior = Self.bestCandidate(in: alternatives),
               superior.score >= observed.score + Self.requiredTakeoverScoreLead
            {
                if let pendingTakeover,
                   let continued = Self.associatedCandidate(
                       with: pendingTakeover.candidate,
                       in: [superior]
                   )
                {
                    self.pendingTakeover = PendingTarget(
                        candidate: continued.candidate,
                        firstObservedAtMs: pendingTakeover.firstObservedAtMs
                    )
                    if atMs - pendingTakeover.firstObservedAtMs >= Self.takeoverObservationMs {
                        self.locked = LockedTarget(candidate: continued.candidate, lastObservedAtMs: atMs)
                        self.pendingTakeover = nil
                        return .tracking(candidate: continued.candidate)
                    }
                } else {
                    self.pendingTakeover = PendingTarget(
                        candidate: superior.candidate,
                        firstObservedAtMs: atMs
                    )
                }
            } else {
                pendingTakeover = nil
            }

            return .tracking(candidate: observed.candidate)
        }

        if let locked, atMs - locked.lastObservedAtMs <= Self.lostTargetGraceMs {
            pendingTakeover = nil
            return .temporarilyLost
        }

        locked = nil
        pendingTakeover = nil

        guard let best = Self.bestCandidate(in: scored) else {
            pending = nil
            return .searching
        }

        if let pending,
           let observed = Self.associatedCandidate(with: pending.candidate, in: scored),
           observed.candidate == best.candidate
        {
            self.pending = PendingTarget(
                candidate: observed.candidate,
                firstObservedAtMs: pending.firstObservedAtMs
            )
            if atMs - pending.firstObservedAtMs >= Self.initialLockObservationMs {
                locked = LockedTarget(candidate: observed.candidate, lastObservedAtMs: atMs)
                self.pending = nil
                return .tracking(candidate: observed.candidate)
            }
            return .searching
        }

        pending = PendingTarget(candidate: best.candidate, firstObservedAtMs: atMs)
        return .searching
    }

    private mutating func resetState() {
        pending = nil
        locked = nil
        pendingTakeover = nil
        motionTracks = []
        lastInputAtMs = nil
    }

    private mutating func scoredCandidates(
        from candidates: [PoseCandidate],
        atMs: Double
    ) -> [ScoredCandidate] {
        guard mode == .bystanderHandheld else {
            motionTracks = []
            return candidates.map { ScoredCandidate(candidate: $0, score: Self.baseScore($0)) }
        }

        let orderedCandidates = candidates.sorted(by: Self.isGeometricallyBefore)
        var retainedTracks = motionTracks.filter {
            atMs >= $0.lastObservedAtMs && atMs - $0.lastObservedAtMs <= Self.motionTrackRetentionMs
        }
        var unmatchedTrackIndices = Set(retainedTracks.indices)
        var refreshedTracks: [MotionTrack] = []
        var scored: [ScoredCandidate] = []

        for candidate in orderedCandidates {
            let matchedIndex = Self.nearestMotionTrackIndex(
                for: candidate,
                in: retainedTracks,
                limitedTo: unmatchedTrackIndices
            )
            if let matchedIndex {
                unmatchedTrackIndices.remove(matchedIndex)
            }

            let nextTrack = Self.advancedMotionTrack(
                from: matchedIndex.map { retainedTracks[$0] },
                candidate: candidate,
                atMs: atMs
            )
            refreshedTracks.append(nextTrack)
            // Motion is an additive ranking bonus. Clamping at 1 would erase the
            // exact difference needed to replace a high-confidence still patient;
            // only score deltas are used, so the bounded 0...0.20 bonus preserves
            // the base confidence ordering and the 0.15 takeover contract.
            let score = Self.baseScore(candidate)
                + nextTrack.evidence * Self.motionEvidenceWeight
            scored.append(ScoredCandidate(candidate: candidate, score: score))
        }

        for index in unmatchedTrackIndices {
            retainedTracks[index].evidence *= 0.5
            refreshedTracks.append(retainedTracks[index])
        }
        motionTracks = refreshedTracks.sorted { Self.isGeometricallyBefore($0.candidate, $1.candidate) }
        return scored
    }

    private static func advancedMotionTrack(
        from previous: MotionTrack?,
        candidate: PoseCandidate,
        atMs: Double
    ) -> MotionTrack {
        let currentRelativeWristY = relativeWristY(for: candidate)
        guard var previous,
              atMs >= previous.lastObservedAtMs,
              atMs - previous.lastObservedAtMs <= motionTrackRetentionMs
        else {
            return MotionTrack(
                candidate: candidate,
                lastRelativeWristY: currentRelativeWristY,
                lastDirection: 0,
                evidence: 0,
                lastObservedAtMs: atMs
            )
        }

        if let lastRelativeWristY = previous.lastRelativeWristY,
           let currentRelativeWristY
        {
            let delta = currentRelativeWristY - lastRelativeWristY
            if abs(delta) >= minimumRelativeWristDisplacement {
                let direction = delta > 0 ? 1 : -1
                if previous.lastDirection != 0 && previous.lastDirection != direction {
                    let amplitude = min(1, abs(delta) / fullMotionDisplacement)
                    previous.evidence = min(1, previous.evidence * 0.75 + 0.60 * amplitude)
                } else {
                    previous.evidence *= 0.80
                }
                previous.lastDirection = direction
            } else {
                previous.evidence *= 0.85
            }
        } else {
            previous.evidence *= 0.5
            previous.lastDirection = 0
        }

        previous.candidate = candidate
        previous.lastRelativeWristY = currentRelativeWristY
        previous.lastObservedAtMs = atMs
        return previous
    }

    private static func relativeWristY(for candidate: PoseCandidate) -> Double? {
        func usableWrist(_ index: Int) -> PoseLandmark? {
            guard let landmark = candidate.frame.landmarks[index],
                  landmark.y.isFinite,
                  landmark.visibility.isFinite,
                  landmark.visibility > 0
            else {
                return nil
            }
            return landmark
        }

        guard let leftWrist = usableWrist(BlazePoseLandmarkIndex.leftWrist),
              let rightWrist = usableWrist(BlazePoseLandmarkIndex.rightWrist),
              let torsoCenter = candidate.torsoCenter,
              candidate.shoulderWidth.isFinite,
              candidate.shoulderWidth > 0
        else {
            return nil
        }
        return ((leftWrist.y + rightWrist.y) / 2 - torsoCenter.y) / candidate.shoulderWidth
    }

    private static func nearestMotionTrackIndex(
        for candidate: PoseCandidate,
        in tracks: [MotionTrack],
        limitedTo possibleIndices: Set<Int>
    ) -> Int? {
        return possibleIndices.compactMap { index -> (index: Int, distance: Double)? in
            let track = tracks[index]
            guard let distance = associationDistance(
                      from: track.candidate,
                      to: candidate
                  )
            else { return nil }
            return (index, distance)
        }
        .min { lhs, rhs in
            if abs(lhs.distance - rhs.distance) > 0.000_001 { return lhs.distance < rhs.distance }
            return isGeometricallyBefore(tracks[lhs.index].candidate, tracks[rhs.index].candidate)
        }?
        .index
    }

    private static func isCredible(_ candidate: PoseCandidate) -> Bool {
        candidate.coverage >= 0.75 && candidate.confidence >= 0.50
    }

    private static func bestCandidate(in candidates: [ScoredCandidate]) -> ScoredCandidate? {
        candidates.reduce(nil) { currentBest, candidate in
            guard let currentBest else { return candidate }
            return isBetter(candidate, than: currentBest) ? candidate : currentBest
        }
    }

    private static func isBetter(_ lhs: ScoredCandidate, than rhs: ScoredCandidate) -> Bool {
        if abs(lhs.score - rhs.score) > 0.000_001 { return lhs.score > rhs.score }
        return isGeometricallyBefore(lhs.candidate, rhs.candidate)
    }

    /// A deterministic geometric tiebreak prevents result-array order from
    /// becoming an accidental identity source for otherwise equal candidates.
    private static func isGeometricallyBefore(_ lhs: PoseCandidate, _ rhs: PoseCandidate) -> Bool {
        guard let lhsCenter = lhs.torsoCenter, let rhsCenter = rhs.torsoCenter else { return false }
        if abs(lhsCenter.x - rhsCenter.x) > 0.000_001 { return lhsCenter.x < rhsCenter.x }
        if abs(lhsCenter.y - rhsCenter.y) > 0.000_001 { return lhsCenter.y < rhsCenter.y }
        return lhs.shoulderWidth < rhs.shoulderWidth
    }

    private static func baseScore(_ candidate: PoseCandidate) -> Double {
        (candidate.coverage + candidate.confidence) / 2
    }

    private static func associatedCandidate(
        with anchor: PoseCandidate,
        in candidates: [ScoredCandidate]
    ) -> ScoredCandidate? {
        return candidates
            .compactMap { candidate -> (candidate: ScoredCandidate, distance: Double)? in
                guard let distance = associationDistance(
                          from: anchor,
                          to: candidate.candidate
                      )
                else { return nil }
                return (candidate, distance)
            }
            .min { lhs, rhs in
                if abs(lhs.distance - rhs.distance) > 0.000_001 {
                    return lhs.distance < rhs.distance
                }
                return isBetter(lhs.candidate, than: rhs.candidate)
            }?
            .candidate
    }

    /// Cross-frame identity distance relative to the *existing* target's scale.
    /// Dividing by the larger candidate used to make a bigger patient easier to
    /// associate. The scale-ratio gate also makes shoulder width an actual
    /// identity signal rather than diagnostic metadata.
    private static func associationDistance(
        from anchor: PoseCandidate,
        to candidate: PoseCandidate
    ) -> Double? {
        guard let anchorCenter = anchor.torsoCenter,
              let candidateCenter = candidate.torsoCenter,
              anchor.shoulderWidth.isFinite, candidate.shoulderWidth.isFinite,
              anchor.shoulderWidth > 0, candidate.shoulderWidth > 0
        else { return nil }

        let scaleRatio = max(anchor.shoulderWidth, candidate.shoulderWidth)
            / min(anchor.shoulderWidth, candidate.shoulderWidth)
        guard scaleRatio <= maximumAssociationShoulderScaleRatio else { return nil }

        let dx = candidateCenter.x - anchorCenter.x
        let dy = candidateCenter.y - anchorCenter.y
        let distance = (dx * dx + dy * dy).squareRoot() / anchor.shoulderWidth
        guard distance <= associationDistanceInShoulderWidths else { return nil }
        return distance
    }

}
