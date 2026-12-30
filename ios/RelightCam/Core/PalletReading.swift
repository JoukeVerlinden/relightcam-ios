import Foundation

extension PalletReader {
    struct Reading {
        var calibration: PalletCalibration
        /// why the colours couldn't be used (the scale still holds)
        var problem: String?
    }

    private static func hasGreyRow(_ seen: [[Double]]?) -> Bool {
        guard let seen else { return false }
        do { try ColorFit.check(seen); return true } catch { return (error as? ColorFit.FitError) == .overexposed }
    }

    /// Scale from the marks, and the colours of the card averaged over `photos`. `pose` is in full-size photo pixels.
    static func read(photos: [URL], frameWidth: Int, pose: PalletPose, reference: CardReference?,
                     progress: (Double) -> Void = { _ in }) throws -> Reading {
        guard pose.isValid, frameWidth > 0 else { throw RelightError.invalid("Put the two marks 50 mm apart on the pallet.") }
        var out = Reading(calibration: PalletCalibration(left: pose.left, right: pose.right, mmPerPixel: pose.mmPerPixel, observed: [],
                                                         photosUsed: 0, fit: nil, reference: reference, takenFrom: nil, date: Date()))
        var pose = pose
        var sum = [[Double]](repeating: [0, 0, 0], count: PalletLayout.patchCount)
        for (n, url) in photos.enumerated() {
            let seen: [[Double]]? = try autoreleasepool {
                guard let img = ImageUtils.load(url, maxPixel: 2048) else { throw RelightError.io("Cannot decode \(url.lastPathComponent)") }
                let s = Double(img.width) / Double(frameWidth)
                let px = ImageUtils.rgba(img, width: img.width, height: img.height)
                func look(_ p: PalletPose) -> [[Double]]? {
                    patches(rgba: px, width: img.width, height: img.height,
                            pose: PalletPose(left: p.left.map { $0 * s }, right: p.right.map { $0 * s }))
                }
                let found = look(pose)
                // left and right mark mixed up? then the card is on the other side of them
                if n == 0, !hasGreyRow(found), let other = look(pose.swapped), hasGreyRow(other) {
                    pose = pose.swapped
                    out.calibration.left = pose.left
                    out.calibration.right = pose.right
                    return other
                }
                return found
            }
            guard let seen else {
                out.problem = "The colour card isn't completely in the photo, so only the scale was read."
                return out
            }
            // one overexposed photo would spoil the average without showing in it
            if (seen[0].max() ?? 1) >= ColorFit.clipped {
                out.problem = ColorFit.FitError.overexposed.localizedDescription
                return out
            }
            for i in sum.indices { for k in 0..<3 { sum[i][k] += seen[i][k] / Double(photos.count) } }
            progress(Double(n + 1) / Double(photos.count))
        }
        guard !photos.isEmpty else { return out }
        do {
            try ColorFit.check(sum)
            out.calibration.observed = sum
            out.calibration.photosUsed = photos.count
            if let reference { out.calibration.fit = try ColorFit.fit(observed: sum, reference: reference) }
        } catch {
            out.problem = error.localizedDescription
        }
        return out
    }
}

/// Kept for all scans: the card's reference colours, and the white balance of the last colour calibration.
enum PalletStore {
    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("card-reference.json")
    }

    static var reference: CardReference? {
        get { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(CardReference.self, from: $0) } }
        set {
            if let newValue { try? JSONEncoder().encode(newValue).write(to: file, options: .atomic) }
            else { try? FileManager.default.removeItem(at: file) }
        }
    }

    /// Dome captures lock to these gains, so the calibration also holds for scans without the pallet.
    static var whiteBalance: [Double]? {
        get { UserDefaults.standard.array(forKey: "pallet.whiteBalance") as? [Double] }
        set { UserDefaults.standard.set(newValue, forKey: "pallet.whiteBalance") }
    }
}
