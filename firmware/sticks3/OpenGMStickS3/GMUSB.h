#pragma once
#include <esp32-hal-tinyusb.h>

// Loop task owns all CDC input, output and display state. A USB session
// acknowledges a connection only. Audio additionally needs a current lease.
// Raise this for every release. The Mac reads it from the image and the Stick.
#define STICK_VERSION "1.4"
namespace gmLink {
char session[17]{}, stream[17]{}, line[85]{};
size_t used = 0;
bool overflow = false;
bool standby = false, hostSleep = false;
char retired[17]{};
uint32_t readAt = 0, suppliedAt = 0;
uint32_t lastBeat = 0, tick = 0, requested = 0, epoch = 0;
const char *weight = "Linked";
char label[61]{}, hint[21]{};
uint32_t changedAt = 0;

void message(const char *text, const char *detail) {
  snprintf(label, sizeof(label), "%s", text ? text : "");
  snprintf(hint, sizeof(hint), "%s", detail ? detail : "");
  changedAt = millis();
}

bool live() {
  return gmSerial && tick && millis() - lastBeat < 1800;
}

bool streaming() {
  return !standby && gmSerial && stream[0] && millis() - requested < 2000;
}

void stop() {
  stream[0] = 0;
  message(nullptr, nullptr);
}

void power(bool off) {
  if (off == standby) return;
  standby = off;
  readAt = suppliedAt = millis();
  stop();  // invalidate all pending audio and display feedback
}

// The Stick has its own battery, so losing the Gym Monster never restarts it.
// If the machine drops the USB port while it sleeps or wakes, only a fresh
// connection from this side is certain to be noticed.
constexpr uint32_t FIRST_GAP = 3000, LONGEST_GAP = 30000, SLOW_GAP = 120000;
constexpr uint32_t SAVED = 0x474d5553;
RTC_NOINIT_ATTR uint32_t savedMark, savedReconnects, savedRestarts;
// met: some computer has answered since the Stick was switched on.
bool met = false, cold = false;
bool wanted = false, lost = false, detached = false, restarted = false;
bool powered = true, asleep = false;
uint32_t lostAt = 0, detachedAt = 0, sampledAt = 0, triedAt = 0, wait = 0, gap = FIRST_GAP, tries = 0;
uint32_t reconnects = 0, restarts = 0, outages = 0;
int battery = 0, resetReason = 0;
bool charging = false;
// Volts at the USB socket. A port can carry data and still give no power.
int supply = 0;
constexpr int SUPPLIED = 4000;
constexpr uint32_t DARK_LIMIT = 2 * 60 * 60 * 1000;

void readBattery() {
  readAt = millis();
  supply = M5.Power.getVBUSVoltage();
  battery = M5.Power.getBatteryVoltage();
  charging = M5.Power.isCharging();
}

// Approximate charge of a single lithium cell. It reads a little high while charging.
int percent() {
  static constexpr int curve[][2] = {{3300, 0}, {3500, 6}, {3600, 15}, {3700, 35}, {3800, 55},
                                     {3900, 70}, {4000, 82}, {4100, 92}, {4180, 100}};
  if (battery <= curve[0][0]) return 0;
  for (int i = 1; i < 9; ++i)
    if (battery < curve[i][0])
      return curve[i - 1][1] + (battery - curve[i - 1][0]) * (curve[i][1] - curve[i - 1][1]) /
                                   (curve[i][0] - curve[i - 1][0]);
  return 100;
}

void begin() {
  resetReason = int(esp_reset_reason());
  if (resetReason == int(ESP_RST_SW) && savedMark == SAVED) {
    reconnects = savedReconnects;
    restarts = savedRestarts;
    wanted = restarted = standby = true;  // stay dark until a host opens the port
  }
  savedMark = 0;
  readBattery();
}

void retryFrom(uint32_t now) {
  tries = 0;
  gap = FIRST_GAP;
  triedAt = now;
  wait = asleep ? SLOW_GAP : FIRST_GAP;
}

void reattach(uint32_t now, bool quick) {
  tud_disconnect();
  detached = true;
  detachedAt = triedAt = now;
  ++reconnects;
  ++tries;
  gap = gap * 2 < LONGEST_GAP ? gap * 2 : LONGEST_GAP;
  wait = quick ? gap : SLOW_GAP;
}

void recover() {
  const uint32_t now = millis();
  if (detached) {
    if (now - detachedAt < 250) return;
    tud_connect();
    detached = false;
    return;
  }
  if (tud_mounted() && !tud_suspended()) {
    met = true;
    if (lost && now - lostAt >= 1000) {
      // Whoever is there now starts afresh. It may be the Mac.
      if (stream[0]) strcpy(retired, stream);
      stop();
      hostSleep = false;
      session[0] = 0;
      tick = 0;
    }
    lost = false;
    return;
  }
  if (!wanted) {
    if (met) return;  // practice on a Mac, which may be asleep
    // Switched on and nobody answered. The port may have missed the first
    // connection, so keep offering. On a plain charger this does nothing.
    if (!cold) {
      cold = true;
      retryFrom(now);
    } else if (now - triedAt >= wait) {
      reattach(now, tries < 20);
    }
    return;
  }
  if (!lost) {
    lost = powered = true;
    asleep = hostSleep;
    lostAt = sampledAt = now;
    retryFrom(now);
    return;
  }
  if (!standby) return;  // the microphone shares the power chip's bus
  if (now - sampledAt >= 1000) {
    sampledAt = now;
    readBattery();
    const bool on = supply > SUPPLIED;
    if (on != powered) {
      powered = on;
      if (!on) ++outages;
      else {
        asleep = false;  // the port only gets power back from a machine that is waking
        retryFrom(now);
      }
    }
  }
  if (now - triedAt < wait) return;
  const bool quick = powered && !asleep && tries < 20;
  if (quick && tries >= 5 && !restarted) {
    savedReconnects = reconnects;
    savedRestarts = restarts + 1;
    savedMark = SAVED;
    esp_restart();
    return;
  }
  reattach(now, quick);
}

bool token(const char *value) {
  return strspn(value, "0123456789abcdef") == 16;
}

void receive() {
  if (!strcmp(line, "STANDBY 1") || !strcmp(line, "STANDBY 0")) {
    hostSleep = line[8] == '1';
    if (hostSleep && stream[0]) strcpy(retired, stream);
    power(hostSleep || (tick && !live()));
    return;
  }
  if (!strncmp(line, "STREAM ", 7)) {
    const auto *id = line + 7;
    if (standby || !token(id) || id[16] || !strcmp(id, retired)) return;
    if (!streaming() || strcmp(stream, id)) {
      stop();
      strcpy(stream, id);
      if (++epoch == 0) ++epoch;
    }
    if (!tick) wanted = false;  // practice on a Mac
    requested = millis();
    return;
  }
  if (!strncmp(line, "RESULT ", 7)) {
    if (!streaming() || strncmp(line + 7, stream, 16) || line[23] != ' ') return;
    char *status = line + 24;
    char *phrase = strchr(status, ' ');
    if (!phrase || !phrase[1]) return;
    *phrase++ = 0;
    const char *detail =
        !strcmp(status, "heard") ? "Heard" :
        !strcmp(status, "practice") ? "Practice only" :
        !strcmp(status, "missed") ? "No match" :
        !strcmp(status, "weak") ? "Nothing sent" :
        !live() ? nullptr :
        !strcmp(status, "sent") ? "Sent" :
        !strcmp(status, "failed") ? "Not verified" :
        !strcmp(status, "done") ? "Done" : nullptr;
    if (detail) message(phrase, detail);
    return;
  }
  // The Mac installer may request the ROM bootloader explicitly on an
  // idle practice connection. Never during a workout or via line coding.
  if (!strcmp(line, "UPDATE") && !tick && !standby && !streaming()) {
    usb_persist_restart(RESTART_BOOTLOADER);
    return;
  }
  char id[17], value[8], suffix;
  unsigned long number;
  if (sscanf(line, "GM1 %16[0-9a-f] %lu %7s%c", id, &number, value, &suffix) != 3 ||
      strlen(id) != 16 || !number || number > 0x7fffffffUL) return;
  const char *state = !strcmp(value, "off") ? "Linked: weight off" :
                      !strcmp(value, "on") ? "Linked: weight on" :
                      !strcmp(value, "?") ? "Linked: no reading" : nullptr;
  if (!state) return;
  if (strcmp(session, id)) {
    if (tick && stream[0]) strcpy(retired, stream);
    if (tick || streaming()) stop();
    strcpy(session, id);
    tick = 0;
  }
  if (number <= tick) return;
  tick = number;
  weight = state;
  lastBeat = millis();
  wanted = true;
  restarted = false;
  power(hostSleep);
}

// Dark with no power from the port, the small battery would be flat by
// morning. Switching off keeps it. Power, or a port that gives power again,
// switches it on.
void saveBattery() {
  const uint32_t now = millis();
  if (!standby || now - readAt < 10000) return;
  readBattery();
  if (supply > SUPPLIED || charging) suppliedAt = now;
  else if (now - suppliedAt >= DARK_LIMIT) {
    suppliedAt = now;
    M5.Power.powerOff();
  }
}

void poll() {
  recover();
  saveBattery();
  if (!gmSerial) {
    // Keep the backlight off on battery after the GM removes USB power.
    // A new CDC open may be the Mac, where there is no GM heartbeat.
    if (tick || hostSleep) power(true);
    if (stream[0]) stop();
    hostSleep = false;
    retired[0] = 0;
    tick = used = 0;
    session[0] = 0;
    overflow = false;
    return;
  }
  // A suspended USB host may leave DTR high. Fail closed until a
  // fresh GM heartbeat, even if the old stream is still being refreshed.
  power(hostSleep || (tick && !live()));
  if (stream[0] && !streaming()) stop();
  for (int i = 0; i < 256 && gmSerial.available(); ++i) {
    const int c = gmSerial.read();
    if (c == '\n') {
      line[used] = 0;
      if (!overflow) receive();
      overflow = false;
      used = 0;
    } else if (c < 32 || c > 126 || used >= sizeof(line) - 1) {
      overflow = true;
    } else line[used++] = char(c);
  }
}
}  // namespace gmLink
