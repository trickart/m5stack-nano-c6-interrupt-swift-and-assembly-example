import Registers
import MMIO
import TrapHandler

// MARK: - BSS

@inline(__always)
private func linkerSymbolAddress(_ symbol: inout UInt8) -> UInt {
    withUnsafePointer(to: &symbol) { UInt(bitPattern: $0) }
}

@_extern(c, "_sbss") nonisolated(unsafe) var _sbss: UInt8
@_extern(c, "_ebss") nonisolated(unsafe) var _ebss: UInt8

func clearBSS() {
    let start = linkerSymbolAddress(&_sbss)
    let end = linkerSymbolAddress(&_ebss)
    guard let ptr = UnsafeMutablePointer<UInt8>(bitPattern: start) else { return }
    var i = 0
    while start &+ UInt(i) < end {
        ptr[i] = 0
        i &+= 1
    }
}

// MARK: - GPIO

func configureGPIOOutput(pin: Int, driveStrength: UInt32? = nil) {
    io_mux.gpio[pin].modify {
        $0.raw.storage = ($0.raw.storage & ~(0x7 << 12)) | (1 << 12)  // mcu_sel=1
        $0.raw.storage = $0.raw.storage & ~(1 << 9)                   // fun_ie=0
        if let drv = driveStrength {
            $0.raw.storage = $0.raw.storage & ~(1 << 1)               // slp_sel=0
            $0.raw.storage = ($0.raw.storage & ~(0x3 << 10)) | (drv << 10)
        }
    }
    gpio.func_out_sel_cfg[pin].modify {
        $0.raw.storage = 128 | (1 << 9)  // func_out_sel=128, func_oen_sel=1
    }
    gpio.enable_w1ts.write { $0.raw.storage = 1 << UInt32(pin) }
}

func configureGPIOInput(pin: Int, pullUp: Bool = false) {
    io_mux.gpio[pin].modify {
        $0.raw.storage = ($0.raw.storage & ~(0x7 << 12)) | (1 << 12)  // mcu_sel=1
        $0.raw.storage = $0.raw.storage | (1 << 9)                    // fun_ie=1
        if pullUp {
            $0.raw.storage = $0.raw.storage | (1 << 8)                // fun_wpu=1
        }
    }
}

func configureButtonInterrupt(pin: Int) {
    // int_type=2 (negedge), int_ena bit 13 (CPU interrupt)
    gpio.pin[pin].modify { $0.raw.storage = (2 << 7) | (1 << 13) }
    gpio.status_w1tc.write { $0.raw.storage = 1 << UInt32(pin) }
}

// MARK: - Trap Vector

@_extern(c, "_vector_table") nonisolated(unsafe) var _vector_table_symbol: UInt8

func setupTrapVector() {
    let vecAddr = withUnsafePointer(to: &_vector_table_symbol) {
        UInt32(UInt(bitPattern: $0))
    }
    CSR.setTrapVector(vecAddr)
}

// MARK: - CLINT Timer

func calibrateCLINTTimer(periodMs: UInt32) {
    regStore(0x2000_1804, 0x1)  // CLINT counter enable
    let t0 = regLoad(0x2000_1808)
    delayUs(100_000)
    let t1 = regLoad(0x2000_1808)
    clintPeriod = (t1 &- t0) &* (periodMs / 100)

    let now = regLoad(0x2000_1808)
    let nowH = regLoad(0x2000_180C)
    regStore(0x2000_1814, nowH)
    regStore(0x2000_1810, now &+ clintPeriod)

    regStore(0x2000_1804, 0x3)  // counter_en + timerint_en
    csr_write_mie(csr_read_mie() | (1 << 7))  // MTIE
}

// MARK: - SYSTIMER

func setupSystimerInterrupt(periodTicks: UInt32) {
    systimer.target0_conf.write { $0.raw.storage = (1 << 30) | periodTicks }
    systimer.comp0_load.write { $0.raw.storage = 1 }
    systimer.conf.modify { $0.raw.storage = $0.raw.storage | (1 << 24) }
    systimer.int_ena.modify { $0.raw.storage = $0.raw.storage | (1 << 0) }

    InterruptController.configureInterrupt(
        cpuInterrupt: systimerCpuInterrupt,
        sourceOffset: 0xE4,
        priority: 1,
        edge: false
    )
}

// MARK: - GPIO Button PLIC

func setupButtonPLIC() {
    InterruptController.configureInterrupt(
        cpuInterrupt: gpioButtonCpuInterrupt,
        sourceOffset: 0x78,
        priority: 1,
        edge: false
    )
}

// MARK: - Global Interrupts

func enableGlobalInterrupts() {
    csr_write_mstatus(csr_read_mstatus() | (1 << 3))  // MIE
}
