import SwiftUI

public struct MenuBarLabelView: View {
    @ObservedObject var monitor: DeviceMonitor
    @ObservedObject var settings: AppSettings

    public init(monitor: DeviceMonitor, settings: AppSettings) {
        self.monitor = monitor
        self.settings = settings
    }

    public var body: some View {
        HStack(spacing: 4) {
            if let device = monitor.activeDevice {
                connectedContent(device)
            } else {
                Image(systemName: "antenna.radiowaves.left.and.right.slash")
                    .symbolRenderingMode(.hierarchical)
                    .opacity(0.6)
            }
        }
        .font(.system(size: 12, weight: .medium))
        .monospacedDigit()
    }

    @ViewBuilder
    private func connectedContent(_ device: ZTEDeviceSnapshot) -> some View {
        switch settings.menuBarDisplayStyle {
        case .iconOnly:
            SignalBarsView(bars: device.rf.signalBars)

        case .speedOnly:
            SignalBarsView(bars: device.rf.signalBars)
            Text("↓\(ByteFormatters.formatCompactSpeed(device.traffic.downloadBytesPerSec))")

        case .compact:
            SignalBarsView(bars: device.rf.signalBars)
            Text(device.rf.shortNetworkBadge)
            if device.battery.hasBattery, let pct = device.battery.percent {
                Text(device.battery.isCharging ? "⚡\(pct)%" : "\(pct)%")
            }

        case .compactWithSpeed:
            SignalBarsView(bars: device.rf.signalBars)
            Text(device.rf.shortNetworkBadge)
            if device.battery.hasBattery, let pct = device.battery.percent {
                Text(device.battery.isCharging ? "⚡\(pct)%" : "\(pct)%")
            } else {
                Text("↓\(ByteFormatters.formatCompactSpeed(device.traffic.downloadBytesPerSec))")
            }
        }
    }
}
