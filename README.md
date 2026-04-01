# M5Stack NanoC6 — Interrupt Handling with Swift and Minimal Assembly

A bare-metal interrupt example on ESP32-C6 (RISC-V) using **Embedded Swift** with **minimal assembly**. Based on [m5stack-nano-c6-bare-swift](https://github.com/trickart/m5stack-nano-c6-bare-swift).

## What It Does

| Interrupt Source | CPU Line | Behavior |
|---|---|---|
| CLINT Machine Timer | 7 (RISC-V standard) | Toggle GPIO7 LED every 500ms |
| SYSTIMER TARGET0 (PLIC) | 5 | Print `SYSTIMER` to USB CDC every 1s |
| GPIO9 Button (PLIC) | 6 | Toggle WS2812 RGB LED color (Red ↔ Blue) |

## Architecture

```
Interrupt fires
  → Vector table (trap.S, 32 entries)
  → _interrupt_handler (asm: save caller-saved registers)
  → trap_handler_swift (Swift: dispatch on mcause)
  → ISR (Swift: toggle LED / reschedule timer / handle button)
  → asm: restore registers + mret
```

### What Assembly Does (trap.S only)

Only the bare minimum that cannot be written in Swift:

- **Vector table** — 32 entries of 4-byte `j` instructions (required by ESP32-C6 vectored mode)
- **Interrupt handler** — Save/restore 16 caller-saved registers + `mret`
- **CSR accessors** — Read/write `mstatus`, `mtvec`, `mie` (RISC-V CSRs are inaccessible from Swift)
- **`nop_delay`** — Cycle-accurate NOP loop for WS2812 timing

Everything else — interrupt dispatch, ISR logic, PLIC/interrupt matrix configuration, WS2812 bit-banging — is written in **Swift**.

## Project Structure

```
Sources/
├── Application/
│   ├── Application.swift           # main(): GPIO/interrupt setup, main loop
│   └── Support/
│       ├── CSR.swift               # mtvec configuration
│       ├── Delay.swift             # SYSTIMER-based delayUs()
│       ├── InterruptController.swift # PLIC + interrupt matrix control
│       ├── Serial.swift            # USB CDC debug output
│       ├── Startup.swift           # BSS clear, GPIO config, timer/PLIC init
│       ├── TrapDispatcher.swift    # ISR dispatch, WS2812 driver
│       ├── VolatileRegister.swift  # MMIO helpers
│       └── Watchdog.swift          # Disable watchdogs
├── Bootloader/                     # Bootloader (configures PLL to 160MHz)
├── HeapAllocator/                  # Heap allocator
├── MemoryPrimitives/               # Memory operation primitives
├── Registers/                      # MMIO register definitions (GPIO, IO_MUX, SYSTIMER, USB)
└── TrapHandler/
    ├── trap.S                      # Vector table + interrupt handler + CSR accessors
    └── include/trap.h              # C header for Swift interop
```

## Requirements

- **Swift 6.3 toolchain** (`org.swift.630202603201a`)
- **macOS** (uses xcrun for toolchain resolution)
- **M5Stack NanoC6** (ESP32-C6 board)

## Build and Flash

```bash
# Build the application
make build

# Build the bootloader
make bootloader

# Generate the partition table
make partition-table

# Build everything and flash (bootloader + partition table + app)
make flash

# Specify a serial port
make flash PORT=/dev/cu.usbmodem*
```

## Notable Design Decisions

### WS2812 Driver in Pure Swift

The WS2812 bit-bang driver is implemented entirely in Swift. It calls `nop_delay()` (asm) for timing and `regStore()` (volatile) for GPIO writes. Global interrupts are disabled during transmission to maintain timing accuracy. Tuned for 160MHz PLL clock.

### Button State via Change Counter

The GPIO button ISR increments `rgbLedChangeCount` instead of setting a dirty flag. The main loop compares against `lastChangeCount`, preventing missed updates when rapid presses cause a double-toggle.

### CLINT Timer Clock Calibration

At startup, CLINT tick rate is measured over 100ms using SYSTIMER (16MHz) as reference, then used to compute the compare interval for the desired period.

### ESP32-C6 Specifics

- `mie` CSR gates each CPU interrupt line N via bit N individually (not the standard RISC-V `mie.MEIE` bit 11)
- CPU interrupt lines 0, 3, 7, 11 are reserved by RISC-V — cannot be used for PLIC
- `FENCE` is required after PLIC register writes

## Documentation

See [docs/interrupt-implementation.md](docs/interrupt-implementation.md) for detailed register maps, ISR flows, and design rationale.

## License

Apache License 2.0
