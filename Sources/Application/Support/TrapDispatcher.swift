import Registers
import MMIO
import _Volatile
import TrapHandler

nonisolated(unsafe) var ledState: Bool = false
nonisolated(unsafe) var clintPeriod: UInt32 = 0
nonisolated(unsafe) var rgbLedState: Bool = false
nonisolated(unsafe) var rgbLedChangeCount: UInt32 = 0

// CPU interrupt line used for SYSTIMER TARGET0 via PLIC
let systimerCpuInterrupt: UInt32 = 5
// CPU interrupt line used for GPIO button via PLIC
// Note: lines 0,3,7,11 are reserved by RISC-V standard (MSI/MTI/MEI)
let gpioButtonCpuInterrupt: UInt32 = 6

@_cdecl("trap_handler_swift")
func trapHandlerSwift(_ mcause: UInt32) {
    let isInterrupt = (mcause & 0x8000_0000) != 0
    let code = mcause & 0x7FFF_FFFF

    if isInterrupt {
        switch code {
        case 7:
            clintTimerISR()
        case systimerCpuInterrupt:
            systimerISR()
        case gpioButtonCpuInterrupt:
            gpioButtonISR()
        default:
            usbPrint("UNK IRQ:")
            usbPrintHex(code)
        }
    } else {
        usbPrint("EXCEPTION!")
        usbPrintHex(mcause)
        while true {}
    }
}

private func clintTimerISR() {
    // Schedule next interrupt: mtimecmp += period
    let cmpL = regLoad(0x2000_1810)
    let cmpH = regLoad(0x2000_1814)
    let newCmpL = cmpL &+ clintPeriod
    let carry: UInt32 = (newCmpL < cmpL) ? 1 : 0
    regStore(0x2000_1814, 0xFFFF_FFFF)  // prevent spurious interrupt
    regStore(0x2000_1810, newCmpL)
    regStore(0x2000_1814, cmpH &+ carry)

    // Toggle LED (GPIO 7)
    ledState = !ledState
    if ledState {
        gpio.out_w1ts.write { $0.raw.storage = 1 << 7 }
    } else {
        gpio.out_w1tc.write { $0.raw.storage = 1 << 7 }
    }
}

private func systimerISR() {
    // Clear SYSTIMER TARGET0 interrupt (level-triggered: must clear source)
    systimer.int_clr.write { $0.raw.storage = 1 << 0 }

    usbPrint("SYSTIMER")
}

private func gpioButtonISR() {
    // Clear GPIO9 interrupt status
    gpio.status_w1tc.write { $0.raw.storage = 1 << 9 }

    // Toggle RGB LED state (actual WS2812 send deferred to main loop)
    rgbLedState = !rgbLedState
    rgbLedChangeCount &+= 1
}

/// Send 24-bit GRB data to a WS2812/SK6812 LED via bit-banging.
/// Uses direct register writes for minimal overhead.
/// Disables interrupts during the timing-critical section.
func ws2812Send(pin: Int, r: UInt8, g: UInt8, b: UInt8) {
    let mask: UInt32 = 1 << UInt32(pin)
    let w1ts: UInt32 = 0x6009_1008  // GPIO out_w1ts
    let w1tc: UInt32 = 0x6009_100C  // GPIO out_w1tc

    // WS2812/SK6812 GRB order, MSB first
    let bytes: (UInt8, UInt8, UInt8) = (g, r, b)

    // Disable global interrupts for timing accuracy
    let savedMstatus = csr_read_mstatus()
    csr_write_mstatus(savedMstatus & ~UInt32(1 << 3))

    // Send byte 0 (green)
    ws2812SendByte(bytes.0, mask: mask, w1ts: w1ts, w1tc: w1tc)
    // Send byte 1 (red)
    ws2812SendByte(bytes.1, mask: mask, w1ts: w1ts, w1tc: w1tc)
    // Send byte 2 (blue)
    ws2812SendByte(bytes.2, mask: mask, w1ts: w1ts, w1tc: w1tc)

    // Hold low for reset (>80us)
    regStore(w1tc, mask)
    nop_delay(5000)

    // Restore interrupts
    csr_write_mstatus(savedMstatus)
}

// WS2812 bit-bang timing at 160MHz CPU (6.25ns/cycle).
// nop_delay loop: ~3 cycles/iteration ≈ 18.75ns/iteration.
// Swift generates significant overhead (branch, call, etc.) so nop counts
// are kept small — the function-call overhead itself provides base delay.
// WS2812 spec: T0H 220-380ns, T0L 580-1µs, T1H 580-1µs, T1L 580-1µs
private let WS2812_T0H_NOPS: UInt32 = 1
private let WS2812_T0L_NOPS: UInt32 = 40
private let WS2812_T1H_NOPS: UInt32 = 20
private let WS2812_T1L_NOPS: UInt32 = 5

private func ws2812SendByte(_ byte: UInt8, mask: UInt32, w1ts: UInt32, w1tc: UInt32) {
    var data = byte
    for _ in 0..<8 {
        let bit = (data & 0x80) != 0
        data <<= 1

        // GPIO HIGH
        regStore(w1ts, mask)

        if bit {
            nop_delay(WS2812_T1H_NOPS)
            regStore(w1tc, mask)    // GPIO LOW
            nop_delay(WS2812_T1L_NOPS)
        } else {
            nop_delay(WS2812_T0H_NOPS)
            regStore(w1tc, mask)    // GPIO LOW
            nop_delay(WS2812_T0L_NOPS)
        }
    }
}
