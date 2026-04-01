import Registers
import MMIO

@main
struct Application {
    static func main() {
        clearBSS()
        disableWatchdogs()

        usbPrint("Swift: GPIO init")

        // GPIO setup
        configureGPIOOutput(pin: 7)                        // LED
        configureGPIOOutput(pin: 19)                       // WS2812 power enable
        gpio.out_w1ts.write { $0.raw.storage = 1 << 19 }  // Power ON
        configureGPIOOutput(pin: 20, driveStrength: 3)     // WS2812 data
        gpio.out_w1tc.write { $0.raw.storage = 1 << 20 }  // Start LOW
        configureGPIOInput(pin: 9, pullUp: true)           // Button
        configureButtonInterrupt(pin: 9)

        // Interrupts
        setupTrapVector()
        calibrateCLINTTimer(periodMs: 500)
        setupSystimerInterrupt(periodTicks: 16_000_000)
        setupButtonPLIC()
        enableGlobalInterrupts()

        // Main loop
        var lastChangeCount: UInt32 = 0
        while true {
            let count = rgbLedChangeCount
            if count != lastChangeCount {
                lastChangeCount = count
                if rgbLedState {
                    ws2812Send(pin: 20, r: 0, g: 0, b: 32)   // Blue
                } else {
                    ws2812Send(pin: 20, r: 32, g: 0, b: 0)   // Red
                }
            }
            delayUs(10_000)
        }
    }
}
