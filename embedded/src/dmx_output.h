#pragma once

#include <Arduino.h>

// Streams a DMX universe out through the Conceptinetics DMX RDM Shield
// (CTC-DRA-10-1), an RS-485 transceiver on the UNO R4's hardware UART.
//
// Shield jumpers: TX and RX on "uart" (D1/D0), the third jumper on "DE"
// (so D2 switches the transceiver to transmit), and EN.
//
// On the UNO R4, D0/D1 are Serial1. USB serial and uploads use a different
// UART, so the shield can stay enabled while uploading.
namespace dmx_output {

constexpr uint8_t TX_PIN = 1;  // D1 -> shield transceiver DI (via the TX-uart jumper)
constexpr uint8_t DE_PIN = 2;  // D2 -> shield transceiver DE (via the DE jumper)

// Starts the UART and puts the transceiver in transmit mode.
void begin();

// Sends a frame if one is due: about 40 per second, so fixtures see a steady
// signal even when nothing changes. Call often (every loop and while waiting).
// `universe` is 512 bytes, index 0 == DMX channel 1.
void update(const uint8_t* universe);

// Sends a frame on the next `update`, without waiting for the refresh interval.
void markDirty();

// Waits `ms` milliseconds while keeping the DMX signal going.
void delayWithOutput(const uint8_t* universe, unsigned long ms);

// Channels in each frame. Grows to the highest channel that's been in use
// (never below 24, the shortest frame some receivers accept).
uint16_t frameSlots();

}  // namespace dmx_output
