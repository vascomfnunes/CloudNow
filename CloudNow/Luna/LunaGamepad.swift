import GameController
import UIKit

@MainActor
struct LunaGamepad: Equatable {
    let id: String
    let category: String
    let axes: [Float]
    let buttons: [Float]
    let pressed: [Bool]

    static func current() -> LunaGamepad? {
        guard UIApplication.shared.applicationState == .active,
              let controller = (GCController.current?.extendedGamepad != nil ? GCController.current : nil)
              ?? GCController.controllers().first(where: { $0.extendedGamepad != nil }),
              let pad = controller.extendedGamepad
        else { return nil }
        // W3C standard mapping, with positive Y pointing down.
        let keys: [GCControllerButtonInput?] = [
            pad.buttonA, pad.buttonB, pad.buttonX, pad.buttonY,
            pad.leftShoulder, pad.rightShoulder, pad.leftTrigger, pad.rightTrigger,
            pad.buttonOptions, pad.buttonMenu, pad.leftThumbstickButton, pad.rightThumbstickButton,
            pad.dpad.up, pad.dpad.down, pad.dpad.left, pad.dpad.right, pad.buttonHome,
        ]
        let name = controller.vendorName ?? "CloudNow Controller"
        let standardID = name.contains("STANDARD GAMEPAD") ? name : "\(name) (STANDARD GAMEPAD)"
        return LunaGamepad(
            id: standardID,
            category: controller.productCategory,
            axes: [
                pad.leftThumbstick.xAxis.value, -pad.leftThumbstick.yAxis.value,
                pad.rightThumbstick.xAxis.value, -pad.rightThumbstick.yAxis.value,
            ],
            buttons: keys.map { $0?.value ?? 0 },
            pressed: keys.map { $0?.isPressed ?? false }
        )
    }
}
