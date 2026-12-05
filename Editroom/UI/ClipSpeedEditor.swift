import AppKit

/// A single undoable speed change. The presets remain available for large jumps.
@MainActor
final class ClipSpeedEditor: NSObject, NSTextFieldDelegate {
    private let alert = EditroomAlert()
    private let field = NSTextField()
    private let stepper = SpeedStepper()
    private let bounds = 5...10000

    init(speed: Double) {
        super.init()
        alert.messageText = "Clip Speed"
        alert.informativeText = "Enter a percentage from 5 to 10000, or adjust by one percentage point."
        alert.addButton(withTitle: "Apply")
        alert.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"

        let percent = Int((speed * 100).rounded())
        field.stringValue = String(percent)
        field.delegate = self
        field.widthAnchor.constraint(equalToConstant: 80).isActive = true
        field.setAccessibilityLabel("Speed (%)")
        stepper.minValue = Double(bounds.lowerBound)
        stepper.maxValue = Double(bounds.upperBound)
        stepper.increment = 1
        stepper.valueWraps = false
        stepper.doubleValue = Double(percent)
        stepper.target = self
        stepper.action = #selector(step)
        stepper.setAccessibilityLabel("Adjust clip speed")
        let row = NSStackView(views: [field, NSTextField(labelWithString: "%"), stepper])
        row.spacing = 6
        row.setFrameSize(row.fittingSize)
        alert.accessoryView = row
        alert.window.initialFirstResponder = field
    }

    private var percent: Int? {
        guard let value = Int(field.stringValue), bounds.contains(value) else { return nil }
        return value
    }

    func controlTextDidChange(_ notification: Notification) {
        alert.buttons[0].isEnabled = percent != nil
        if let percent { stepper.doubleValue = Double(percent) }
    }

    @objc private func step() {
        field.stringValue = String(stepper.integerValue)
        alert.buttons[0].isEnabled = true
    }

    func run() -> Double? {
        guard alert.runModal() == .alertFirstButtonReturn, let percent else { return nil }
        return Double(percent) / 100
    }
}

// A mouse-wheel notch or a short trackpad drag changes just one percentage point.
private final class SpeedStepper: NSStepper {
    private var remainder: CGFloat = 0

    override func scrollWheel(with event: NSEvent) {
        guard event.momentumPhase.isEmpty else { return }
        if event.phase == .began { remainder = 0 }
        let steps: Int
        if event.hasPreciseScrollingDeltas {
            remainder += event.scrollingDeltaY
            steps = Int(remainder / 12)
            remainder -= CGFloat(steps) * 12
        } else {
            steps = event.scrollingDeltaY == 0 ? 0 : (event.scrollingDeltaY > 0 ? 1 : -1)
        }
        guard steps != 0 else { return }
        doubleValue = max(minValue, min(maxValue, doubleValue + Double(steps)))
        sendAction(action, to: target)
    }
}
