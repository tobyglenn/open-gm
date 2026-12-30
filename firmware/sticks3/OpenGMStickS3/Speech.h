#pragma once
#include <atomic>

// Uncompressed, little-endian mono PCM. Recognition only runs on the Mac.
// No samples leave the Stick without a fresh STREAM request.
namespace speech {
constexpr size_t count = 320;  // 20 ms at 16 kHz
struct Frame {
  uint32_t epoch, sequence, captured;
  int16_t pcm[count];
};
QueueHandle_t frames;
std::atomic<uint32_t> active{0}, peak{0}, lastFrame{0}, cycles{0}, lastSound{0};
bool running = false;
std::atomic<bool> paused{false};
uint32_t wokeAt = 0;
Frame buffers[2];

void capture(Frame &frame) {
  static uint32_t floor = 700, loudFrames = 0, previous = 0, sequence = 0;
  uint32_t high = 0;
  for (auto sample : frame.pcm) {
    const uint32_t level = abs(int(sample));
    if (level > high) high = level;
  }
  frame.captured = millis();
  lastFrame = frame.captured;
  if (high > 1500 && high > floor * 3) {
    if (++loudFrames >= 2) lastSound = frame.captured;
  } else {
    loudFrames = 0;
  }
  floor = (floor * 63 + (high > floor * 3 ? floor * 3 : high)) / 64;
  if (high > peak.load()) peak = high;
  ++cycles;

  // The epoch was stamped *before* recording. Never send pre-roll from
  // before the lease or from a different connection.
  if (!frame.epoch || frame.epoch != active.load()) return;
  if (frame.epoch != previous) {
    previous = frame.epoch;
    sequence = 0;
  }
  frame.sequence = sequence++;  // a full queue must leave a visible gap
  xQueueSend(frames, &frame, 0);
}

// Only the capture task touches the I2S driver. Drain the last pending
// frame before shutting down, with a bound for a stalled capture port.
void recordUntilPaused() {
  if (!M5.Mic.begin()) return;
  unsigned current = 0;
  buffers[current].epoch = 0;
  if (!paused && M5.Mic.record(buffers[current].pcm, count, 16000)) {
    while (!paused) {
      auto &next = buffers[current ^ 1];
      next.epoch = active.load();
      if (!M5.Mic.record(next.pcm, count, 16000)) break;
      while (M5.Mic.isRecording() > 1 && !paused) vTaskDelay(1);
      if (paused) break;
      capture(buffers[current]);
      current ^= 1;
    }
  }
  const uint32_t draining = millis();
  while (M5.Mic.isRecording() && millis() - draining < 100) vTaskDelay(1);
  M5.Mic.end();
  lastFrame = lastSound = peak = 0;
}

void listen(void *) {
  for (;;) {
    while (paused) vTaskDelay(20);
    recordUntilPaused();
    if (!paused) vTaskDelay(250);  // retry a failed codec start
  }
}

bool begin() {
  if (!M5.Mic.isEnabled()) return false;
  auto cfg = M5.Mic.config();
  cfg.sample_rate = 16000;
  cfg.over_sampling = 1;
  cfg.magnification = 6;  // leave headroom for nearby speech
  M5.Mic.config(cfg);
  frames = xQueueCreate(6, sizeof(Frame));
  running = frames &&
            xTaskCreatePinnedToCore(listen, "GM capture", 8192, nullptr, 4, nullptr, 1) == pdPASS;
  return running;
}

bool healthy() {
  const uint32_t frame = lastFrame.load();
  return running && !paused && frame && millis() - frame < 500;
}

bool starting() {
  return running && millis() - wokeAt < 1500;
}

// Fixed-size base64, including the two trailing padding characters for
// 640 bytes. No allocation or variable-length input on the USB path.
size_t encode(char *out, const Frame &frame) {
  static constexpr char alphabet[] =
      "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
  const auto *bytes = reinterpret_cast<const uint8_t *>(frame.pcm);
  size_t n = 0;
  for (size_t i = 0; i < sizeof(frame.pcm); i += 3) {
    unsigned word = unsigned(bytes[i]) << 16;
    if (i + 1 < sizeof(frame.pcm)) word |= unsigned(bytes[i + 1]) << 8;
    if (i + 2 < sizeof(frame.pcm)) word |= bytes[i + 2];
    out[n++] = alphabet[word >> 18];
    out[n++] = alphabet[(word >> 12) & 63];
    out[n++] = i + 1 < sizeof(frame.pcm) ? alphabet[(word >> 6) & 63] : '=';
    out[n++] = i + 2 < sizeof(frame.pcm) ? alphabet[word & 63] : '=';
  }
  return n;
}

void transmit() {
  static char line[900];
  static size_t length = 0, offset = 0;
  static uint32_t last = 0, priorCount = 0, sending = 0, stamp = 0;
  const uint32_t requested = gmLink::streaming() ? gmLink::epoch : 0;
  active = requested;
  if (paused != gmLink::standby) {
    paused = gmLink::standby;
    wokeAt = millis();
    priorCount = cycles.load();
    // Announce the microphone immediately upon resuming USB.
    if (!paused) last = wokeAt - 1000;
  }
  if (!gmSerial) {
    length = offset = 0;
    return;
  }
  if (sending && (sending != requested || millis() - stamp > 125)) {
    // Invalidate a stalled packet before sending anything else. The host
    // checks both base64 size and sequence continuity.
    if (offset && offset < length) {
      line[0] = '!'; line[1] = '\n';
      length = 2;
    } else length = 0;
    offset = sending = 0;
  }
  if (length == offset) {
    length = offset = sending = 0;
    const uint32_t elapsed = millis() - last;
    if (elapsed >= 1000) {
      last = millis();
      const auto total = cycles.load();
      const auto rate = (total - priorCount) * count * 1000 / elapsed;
      priorCount = total;
      const auto level = peak.exchange(0);
      if (paused || (!healthy() && starting()))
        length = snprintf(line, sizeof(line), "MIC 1\n");
      else length = healthy() ? snprintf(line, sizeof(line), "MIC 1\nREADY %lu 0/0 %lu\nRATE %lu\n",
                                   (unsigned long)level, (unsigned long)total, (unsigned long)rate)
                         : snprintf(line, sizeof(line), "MIC 1\nERROR mic\n");
      // How the USB link has fared since the Stick started. Numbers only.
      if (!paused) {
        // The codec shares this bus only while capture starts or stops.
        static uint32_t beats = 0;
        if (healthy() && millis() - wokeAt > 2000 && ++beats % 10 == 1)
          gmLink::readBattery();
        length += snprintf(line + length, sizeof(line) - length, "LINK %lu %lu %lu %d %d\nBATTERY %d %d\nSUPPLY %d\nVERSION " STICK_VERSION "\n",
                           (unsigned long)gmLink::reconnects, (unsigned long)gmLink::restarts,
                           (unsigned long)gmLink::outages, gmLink::battery, gmLink::resetReason,
                           gmLink::percent(), int(gmLink::charging), gmLink::supply);
      }
    } else if (frames) {
      Frame frame;
      while (xQueueReceive(frames, &frame, 0) == pdTRUE) {
        if (!requested || requested != frame.epoch || millis() - frame.captured > 125) continue;
        sending = requested;
        stamp = frame.captured;
        length = snprintf(line, sizeof(line), "PCM %s %lu ", gmLink::stream, (unsigned long)frame.sequence);
        length += encode(line + length, frame);
        line[length++] = '\n';
        break;
      }
    }
  }
  if (length > offset)
    offset += gmSerial.write(reinterpret_cast<uint8_t *>(line + offset), length - offset);
}
}  // namespace speech
