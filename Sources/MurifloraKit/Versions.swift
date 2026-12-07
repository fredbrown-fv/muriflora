import Foundation

public enum Versions {
    /// "0.10" is newer than "0.9"; an early release comes before its regular release
    /// ("0.7.0-beta.2" < "0.7.0-beta.10" < "0.7.0"), as in semantic versioning.
    public static func newer(_ a: String, than b: String) -> Bool {
        func parts(_ v: String) -> ([Int], [Substring]?) {
            let s = v.split(separator: "-", maxSplits: 1)
            let nums = (s.first ?? "").split(separator: ".").map { Int($0) ?? 0 }
            return (nums, s.count > 1 ? s[1].split(separator: ".") : nil)
        }
        let (x, xp) = parts(a), (y, yp) = parts(b)
        for i in 0..<max(x.count, y.count) {
            let p = i < x.count ? x[i] : 0, q = i < y.count ? y[i] : 0
            if p != q { return p > q }
        }
        switch (xp, yp) {
        case (nil, nil): return false
        case (nil, _): return true           // 0.7.0 is newer than 0.7.0-beta.3
        case (_, nil): return false
        case let (xp?, yp?):
            for i in 0..<max(xp.count, yp.count) {
                guard i < xp.count else { return false }
                guard i < yp.count else { return true }
                let p = xp[i], q = yp[i]
                if p == q { continue }
                if let m = Int(p), let n = Int(q) { return m > n }
                if Int(p) != nil { return false }   // numbers sort before words
                if Int(q) != nil { return true }
                return p > q
            }
            return false
        }
    }
}
