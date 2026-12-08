import JackdawCore
import SwiftUI

/// Compact tactical sensor & solar-azimuth HUD shown on the viewfinder when environmental
/// sensors and the framing grid are enabled.
struct SolarOverlay: View {
    let sensors: SensorProvider
    let location: LocationProvider
    /// Whether location recording is on; the sun's position needs a fix.
    let showSun: Bool

    var body: some View {
        let chips = items
        if !chips.isEmpty {
            HStack(spacing: 6) {
                ForEach(chips, id: \.0) { label, value in
                    HStack(spacing: 4) {
                        Text(label)
                            .foregroundStyle(Theme.secondary)
                        Text(value)
                            .foregroundStyle(Theme.primary)
                    }
                    .font(.caption2.weight(.semibold).monospaced())
                    .padding(.horizontal, 7)
                    .padding(.vertical, 4)
                    .background(.black.opacity(0.6), in: Capsule())
                    .overlay(Capsule().stroke(Theme.hairline))
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 16)
            .allowsHitTesting(false)
            .accessibilityElement(children: .combine)
            .accessibilityLabel(chips.map { "\($0.0) \($0.1)" }.joined(separator: ", "))
        }
    }

    private var items: [(String, String)] {
        var out: [(String, String)] = []
        if let deg = location.latestHeading?.bestHeading {
            out.append(("HDG", String(format: "%.0f° %@", deg, SunCalc.cardinalLabel(for: deg))))
        }
        if let hpa = sensors.barometricPressureHPa {
            out.append(("BARO", String(format: "%.1f hPa", hpa)))
        }
        if showSun, let loc = location.current {
            let sun = SunCalc.position(at: Date(), latitude: loc.latitude, longitude: loc.longitude)
            out.append(("SUN", String(format: "%.0f° / %.0f°", sun.azimuthDegrees, sun.altitudeDegrees)))
        }
        return out
    }
}
