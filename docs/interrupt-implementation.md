# ESP32-C6 Interrupt Implementation

## Overview

ESP32-C6 (RISC-V) bare-metal Swift project with interrupt-driven LED blinking.
CPU runs at 160MHz via PLL (configured by bootloader).
CLINT Machine Timer interrupt to toggle GPIO 7 LED at 500ms intervals.
PLIC external interrupt via SYSTIMER TARGET0 (1-second periodic tick).
PLIC external interrupt via GPIO9 button to toggle GPIO20 RGB LED (WS2812).

## Architecture

```
CLINT Timer (mtime >= mtimecmp)
  → mip.MTIP set
  → mie.MTIE gated
  → mstatus.MIE gated
  → CPU trap
  → Vector table (IRAM, entry 7)
  → _interrupt_handler (asm: context save)
  → trap_handler_swift (Swift: dispatch)
  → clintTimerISR (Swift: LED toggle + reschedule)
  → _interrupt_handler (asm: context restore + mret)
```

## Files

### TrapHandler (Assembly)

| File | Description |
|------|-------------|
| `Sources/TrapHandler/trap.S` | Vector table (32 entries, 4-byte aligned) + interrupt/exception handler + CSR accessors + `nop_delay` |
| `Sources/TrapHandler/include/trap.h` | CSR function declarations for Swift import |

### Application

| File | Description |
|------|-------------|
| `Sources/Application/Application.swift` | `main()` — GPIO/interrupt setup, main loop with WS2812 button toggle |
| `Sources/Application/Support/Startup.swift` | BSS init, GPIO config helpers, trap vector setup, CLINT/SYSTIMER/PLIC init, global interrupt enable |
| `Sources/Application/Support/TrapDispatcher.swift` | `trap_handler_swift` (ISR dispatch), CLINT/SYSTIMER/GPIO ISRs, WS2812 bit-bang driver (pure Swift) |
| `Sources/Application/Support/CSR.swift` | CSR operations (setTrapVector, enable/disable global interrupts) |
| `Sources/Application/Support/InterruptController.swift` | PLIC + Interrupt Matrix control |
| `Sources/Application/Support/Delay.swift` | SYSTIMER-based `delayUs()` |
| `Sources/Application/Support/Serial.swift` | USB CDC `usbPrint()` / `usbPrintHex()` debug output |
| `Sources/Application/Support/VolatileRegister.swift` | `regLoad()` / `regStore()` volatile MMIO helpers |
| `Sources/Application/Support/Watchdog.swift` | `disableWatchdogs()` |

### Assembly symbols

| Symbol | Description |
|--------|-------------|
| `nop_delay(count)` | NOP loop delay (~3 cycles/iteration) |
| `csr_read_mstatus` / `csr_write_mstatus` | Machine status CSR access |
| `csr_write_mtvec` | Trap vector CSR write |
| `csr_read_mie` / `csr_write_mie` | Machine interrupt enable CSR access |
| `csr_fence` | Memory fence |

## Key Design Decisions

### Assembly is minimal

`trap.S` contains only what cannot be done in Swift:
- **Vector table**: 32 entries with `.option norvc` (each `j` must be 4 bytes for vectored mode)
- **Interrupt handler**: Save/restore 16 caller-saved registers, call Swift dispatcher
- **CSR accessors**: 2-instruction functions for mstatus, mtvec, mie (RISC-V CSRs cannot be accessed from Swift)
- **`nop_delay`**: Cycle-accurate delay loop for WS2812 timing

### WS2812 driver is pure Swift

The WS2812 bit-bang driver was rewritten from assembly to Swift. It uses `nop_delay()` (asm) for timing and `regStore()` (volatile) for GPIO writes. Timing is tuned for 160MHz PLL clock. Interrupts are disabled during transmission for timing accuracy.

```
WS2812 timing at 160MHz (nop_delay ~18.75ns/iteration):
  T0H: nop_delay(1)  + Swift overhead ≈ 300ns
  T0L: nop_delay(40) + Swift overhead ≈ 850ns
  T1H: nop_delay(20) + Swift overhead ≈ 500ns
  T1L: nop_delay(5)  + Swift overhead ≈ 200ns
```

### Button state uses change counter (not dirty flag)

The GPIO button ISR increments `rgbLedChangeCount` instead of setting a boolean dirty flag. The main loop compares against `lastChangeCount`. This prevents missed updates when rapid button presses cause double-toggle (state returns to original but counter still advances).

### PLL clock (160MHz) configured by bootloader

The bootloader (`Sources/Bootloader/ClockConfig.swift`) switches CPU clock from XTAL to 160MHz PLL before jumping to the app. This affects all cycle-based timing (WS2812, `nop_delay`).

### SwiftPM compiles assembly automatically

`TrapHandler` is a `.target()` with `.S` file. No Makefile changes needed — `swift build` handles it.

### Both CLINT and PLIC interrupts

- **CLINT Machine Timer**: Standard RISC-V timer, gated by `mie.MTIE` (bit 7)
- **PLIC external interrupts**: ESP32-C6 custom INTC, each CPU interrupt line N gated by `mie` bit N. Requires `SYSTIMER_TARGET0_WORK_EN` in `SYSTIMER_CONF_REG` and FENCE after PLIC register writes.

### Vectored mode (mtvec MODE=1)

ESP32-C6 requires vectored interrupt mode. Each vector table entry jumps to the shared `_interrupt_handler`. The handler reads `mcause` to determine the interrupt source.

## CLINT Timer Details

### Registers (base: 0x20001800)

| Offset | Register | Description |
|--------|----------|-------------|
| 0x04 | TIMECTL | bit 0: counter enable, bit 1: timer interrupt enable |
| 0x08 | MTIME_L | Timer counter low 32 bits |
| 0x0C | MTIME_H | Timer counter high 32 bits |
| 0x10 | MTIMECMP_L | Compare value low 32 bits |
| 0x14 | MTIMECMP_H | Compare value high 32 bits |

### Clock calibration

At startup, CLINT ticks are measured over 100ms using SYSTIMER (16 MHz) as reference. The measured rate is used to compute the compare interval for the desired period.

### ISR flow

1. Read current `mtimecmp`
2. Add `clintPeriod` (500ms worth of ticks)
3. Write new `mtimecmp` (high word set to max first to prevent spurious interrupt)
4. Toggle LED via GPIO `out_w1ts` / `out_w1tc`

## CSR Setup

```
mtvec   = _vector_table address | 0x1 (vectored mode)
mie     = bit 5 (SYSTIMER) | bit 6 (GPIO button) | bit 7 (MTIE)
mstatus = bit 3 (MIE: Machine Interrupt Enable)
```

## PLIC External Interrupts

### PLIC Register Map

Base address: `DR_REG_PLIC_MX_BASE = 0x2000_1000`

| Offset | Register | Description |
|--------|----------|-------------|
| 0x00 | MXINT_ENABLE | CPU interrupt enable bitmask (bit N = line N) |
| 0x04 | MXINT_TYPE | Trigger type (0=level, 1=edge) per line |
| 0x08 | MXINT_CLEAR | Write 1 to clear pending (edge-triggered) |
| 0x0C | EMIP_STATUS | External interrupt pending status (read-only) |
| 0x10 + N×4 | MXINT_PRI_N | Priority for line N (4 bits, 0-15) |
| 0x90 | MXINT_THRESH | Priority threshold (interrupt fires if priority > threshold) |

### Interrupt Matrix Register Map

Base address: `0x6001_0000`. Each peripheral interrupt source has a 4-byte register.
Write CPU interrupt line number (0-31) to route that source.

Key offsets (from ESP-IDF `interrupt_matrix_reg.h`):

| Offset | Register | Peripheral |
|--------|----------|------------|
| 0x78 | GPIO_INTERRUPT_PRO_MAP | GPIO interrupt (CPU) |
| 0x7C | GPIO_INTERRUPT_PRO_NMI_MAP | GPIO interrupt (NMI) — **not** for normal use |
| 0xE4 | SYSTIMER_TARGET0_INT_MAP | SYSTIMER TARGET0 |

**Warning**: GPIO has two interrupt matrix entries. Offset `0x78` is for normal CPU interrupts; offset `0x7C` is for NMI. Always use `0x78`.

### Root Causes (historical, three issues)

1. **`mie` CSR bit per interrupt line**: ESP32-C6 does **NOT** use the standard RISC-V `mie.MEIE` (bit 11). Each CPU interrupt line N is gated by `mie` bit N individually.
2. **`SYSTIMER_CONF_REG` TARGET0_WORK_EN (bit 24)**: The SYSTIMER comparator must be explicitly enabled. Without this, `INT_RAW` stays 0.
3. **Reserved CPU interrupt lines**: RISC-V standard reserves lines 0, 3, 7, 11 (software/timer/external). The PLIC enable register silently ignores writes to these bits. Use non-reserved lines (1, 2, 4-6, 8-10, 12-31).

### Correct Setup

For a PLIC external interrupt on CPU interrupt line N:
1. Enable peripheral interrupt source (e.g., `SYSTIMER_CONF` TARGET0_WORK_EN, or GPIO `pin[N].int_type`/`int_ena`)
2. Enable peripheral interrupt flag (e.g., `SYSTIMER_INT_ENA`)
3. Route via interrupt matrix (`sourceOffset` → CPU line N) — use correct offset from table above
4. Set PLIC type (level/edge), priority (> threshold), and enable
5. Execute FENCE (required after PLIC register writes on APB bus)
6. Set `mie` bit N — **N must not be 0, 3, 7, or 11** (reserved by RISC-V)
7. Set `mstatus.MIE` = 1

### CPU Interrupt Line Allocation

| Line | Usage | Notes |
|------|-------|-------|
| 0 | Reserved | RISC-V standard |
| 3 | Reserved | Machine Software Interrupt (MSI) |
| 5 | SYSTIMER TARGET0 | PLIC, level-triggered, priority 1 |
| 6 | GPIO button (GPIO9) | PLIC, level-triggered, priority 1 |
| 7 | CLINT Machine Timer | Standard RISC-V, not via PLIC |
| 11 | Reserved | Machine External Interrupt (MEI) |

### Demo: SYSTIMER TARGET0

SYSTIMER TARGET0 is configured in period mode (1-second interval at 16 MHz) and routed to CPU interrupt line 5 via PLIC. The ISR prints "SYSTIMER" via USB CDC.

```
Peripheral: SYSTIMER TARGET0
  → Interrupt Matrix (offset 0xE4) → CPU interrupt 5
  → PLIC (enabled, priority 1, level-triggered)
  → mie bit 5
  → mstatus.MIE
  → CPU trap → vector entry 5
  → _interrupt_handler → trap_handler_swift (code=5)
  → systimerISR (clear INT_CLR, print debug)
```

### Demo: GPIO9 Button via PLIC

GPIO9 button press (falling edge) triggers interrupt routed to CPU interrupt line 6. The ISR toggles the RGB LED state; the main loop sends the updated color to the WS2812 via bit-banging.

```
GPIO9 button press (negedge)
  → gpio.pin[9].int_type=2, int_ena=CPU
  → gpio.status bit 9 set
  → Interrupt Matrix (offset 0x78) → CPU interrupt 6
  → PLIC (enabled, priority 1, level-triggered)
  → mie bit 6
  → mstatus.MIE
  → CPU trap → vector entry 6
  → _interrupt_handler → trap_handler_swift (code=6)
  → gpioButtonISR (clear gpio.status_w1tc bit 9, toggle state + increment counter)
  → main loop detects counter change → ws2812Send (Blue/Red toggle)
```
