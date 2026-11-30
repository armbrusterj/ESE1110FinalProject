#include "dmx_output.h"

// DMX512 on the wire: a BREAK (line low for at least 88 us), a MARK AFTER
// BREAK (high for at least 8 us), then a start code of 0 and up to 512 channel
// bytes at 250 kbaud, 8 data bits, 2 stop bits. Receivers keep the last value
// of any channel a frame leaves out, and expect a new frame at least every
// second or so.
//
// The UNO R4's UART can't send a break by itself, so the TX pin is taken over
// as a plain output for the break, then handed back to the UART (the same way
// Arduino's own RS485 library does it).

namespace dmx_output {
namespace {

constexpr unsigned long BAUD = 250000;
constexpr unsigned int BREAK_US = 176;           // typical; the spec minimum is 88
constexpr unsigned int MARK_AFTER_BREAK_US = 12;
constexpr unsigned long REFRESH_MS = 25;         // ~40 frames per second
constexpr uint16_t MAX_SLOTS = 512;
constexpr uint16_t MIN_SLOTS = 24;

uint8_t frame[1 + MAX_SLOTS];  // start code + channels
uint16_t slots = MIN_SLOTS;
unsigned long lastFrameMs = 0;
bool dirty = true;

void sendBreak() {
  Serial1.flush();  // let the previous frame's last byte finish
  Serial1.end();
  pinMode(TX_PIN, OUTPUT);
  digitalWrite(TX_PIN, LOW);
  delayMicroseconds(BREAK_US);
  digitalWrite(TX_PIN, HIGH);
  delayMicroseconds(MARK_AFTER_BREAK_US);
  Serial1.begin(BAUD, SERIAL_8N2);  // gives the pin back to the UART
}

// Short frames are quicker to send (44 us per channel), so only send up to the
// highest channel that has been non-zero. It never shrinks: a channel that
// goes back to 0 still has to be sent as 0, or its fixture would hold the old value.
void growSlots(const uint8_t* universe) {
  for (uint16_t i = MAX_SLOTS; i > slots; i--) {
    if (universe[i - 1] != 0) {
      slots = i;
      return;
    }
  }
}

void sendFrame(const uint8_t* universe) {
  growSlots(universe);
  frame[0] = 0;  // start code: dimmer data
  memcpy(frame + 1, universe, slots);
  sendBreak();
  Serial1.write(frame, 1 + slots);  // returns once the last byte is in the UART
  lastFrameMs = millis();
  dirty = false;
}

}  // namespace

void begin() {
  pinMode(DE_PIN, OUTPUT);
  digitalWrite(DE_PIN, HIGH);  // transmit (we never listen on the DMX line)
  pinMode(TX_PIN, OUTPUT);
  digitalWrite(TX_PIN, HIGH);  // idle line is high (mark)
  Serial1.begin(BAUD, SERIAL_8N2);
}

void update(const uint8_t* universe) {
  if (dirty || millis() - lastFrameMs >= REFRESH_MS) sendFrame(universe);
}

void markDirty() { dirty = true; }

void delayWithOutput(const uint8_t* universe, unsigned long ms) {
  unsigned long start = millis();
  while (millis() - start < ms) {
    update(universe);
    delay(1);
  }
}

uint16_t frameSlots() { return slots; }

}  // namespace dmx_output
