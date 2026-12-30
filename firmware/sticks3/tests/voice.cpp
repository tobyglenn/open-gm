// Run the production USB parser, PCM transmitter, display and HID code
// with bounded fake queues. Never opens a serial port or moves weights.
#include <algorithm>
#include <cassert>
#include <cstdint>
#include <cstdlib>
#include <cstring>
#include <queue>
#include <string>
#include <iostream>
#include <vector>
#define SET_LOOP_TASK_STACK_SIZE(...)
#define TFT_CYAN 5
using QueueHandle_t = int;
int xQueueCreate(int, int) { return 1; }
std::queue<std::string> q;
constexpr int pdTRUE = 1, pdPASS = 1;
template <class T>
void xQueueSend(int, T* e, int) {
  if (q.size() < 6) q.emplace(reinterpret_cast<char*>(e), sizeof(*e));
}
template <class T>
bool xQueueReceive(int, T* e, int) {
  if (q.empty()) return false;
  memcpy(e, q.front().data(), sizeof(*e));
  q.pop();
  return true;
}
void delay(uint32_t n);
void vTaskDelay(int ms) { delay(ms); }
void vTaskDelete(void*) {}
int xTaskCreatePinnedToCore(...) { return pdPASS; }
int updates = 0;
constexpr int RESTART_BOOTLOADER = 1;
void usb_persist_restart(int mode) { assert(mode == RESTART_BOOTLOADER); ++updates; }
struct USBCDC {
  std::string rx, tx;
  bool connected = true;
  operator bool() { return connected; }
  void begin(int) {}
  void setTxTimeoutMs(int ms) { assert(ms == 0); }
  void enableReboot(bool) {}
  int available() { return int(rx.size()); }
  int read() {
    int c = rx.at(0);
    rx.erase(0, 1);
    return c;
  }
  size_t space = 64;
  size_t write(uint8_t* data, size_t n) {
    n = std::min(space, n);
    tx.append(reinterpret_cast<const char*>(data), n);
    return n;
  }
};
struct Mic {
  struct Settings {
    int sample_rate, over_sampling, magnification;
  };
  Settings config() { return {}; }
  void config(Settings cfg) {
    assert(cfg.sample_rate == 16000 && cfg.over_sampling == 1 &&
           cfg.magnification == 6);
  }
  int starts = 0, stops = 0, records = 0, busy = 0;
  void (*boundary)() = nullptr;
  bool begin() { ++starts; return true; }
  void end() { assert(busy == 0); ++stops; }
  bool record(int16_t*, int, int) {
    if (++records % 2 == 0 && boundary) { busy = 2; boundary(); }
    return true;
  }
  int isRecording() { return busy ? busy-- : 0; }
  bool isEnabled() { return true; }
};
#define CONFIG_IDF_TARGET_ESP32S3
#define TUD_HID_REPORT_DESC_KEYBOARD(...) 1
constexpr int HID_ITF_PROTOCOL_KEYBOARD = 1, HID_REPORT_ID_KEYBOARD = 1,
              KEYBOARD_MODIFIER_LEFTGUI = 8, HID_KEY_N = 17;
constexpr int TFT_ORANGE = 0, TFT_BLACK = 1, TFT_WHITE = 2, TFT_GREEN = 3, TFT_YELLOW = 5, TFT_RED = 6,
              middle_center = 4;
namespace m5 {
enum class board_t { board_M5StickS3, other };
}
uint32_t t = 0;
uint32_t millis() { return t; }
void delay(uint32_t n) { t += n; }
#define RTC_NOINIT_ATTR
constexpr int ESP_RST_SW = 3;
int resetWas = 1, reboots = 0, detaches = 0;
bool busUp = true, pullUp = true, heals = false;
int clockMHz = 240;
void setCpuFrequencyMhz(int mhz) { assert(mhz >= 80); clockMHz = mhz; }  // USB stops below 80
int esp_reset_reason() { return resetWas; }
void esp_restart() { ++reboots; }
bool tud_mounted() { return true; }
bool tud_suspended() { return !busUp || !pullUp; }
bool tud_disconnect() { assert(pullUp); pullUp = false; ++detaches; return true; }
bool tud_connect() { assert(!pullUp); pullUp = true; if (heals) busUp = true; return true; }
struct hid_keyboard_report_t {
  uint8_t modifier, reserved, keycode[6];
};
struct USBHIDDevice {
  virtual uint16_t _onGetDescriptor(uint8_t*) = 0;
};
struct USBHID {
  USBHID(int) {}
  void begin() {}
  bool addDevice(USBHIDDevice*, int) { return true; }
  bool available = true, failOnce = false;
  bool ready() { return available; }
  std::vector<hid_keyboard_report_t> reports;
  bool SendReport(int i, const void* data, int size) {
    assert(i == 1 && size == 8);
    reports.push_back(*static_cast<const hid_keyboard_report_t*>(data));
    if (failOnce) {
      failOnce = false;
      return false;
    }
    return true;
  }
};
struct {
  void serialNumber(const char*) {}
  void VID(int v) { assert(v == 0x303a); }
  void PID(int p) { assert(p == 2); }
  void productName(const char* s) { assert(!strcmp(s, "Open GM StickS3")); }
  void manufacturerName(const char*) {}
  bool begin() { return true; }
  bool mounted = false;
  operator bool() { return mounted; }
} USB;
struct {
  struct {
    m5::board_t board = m5::board_t::board_M5StickS3;
    m5::board_t getBoard() { return board; }
    void setRotation(int) {}
    int width() { return 240; }
    int height() { return 135; }
    int brightness = 0;
    void setBrightness(int n) { brightness = n; }
    void fillScreen(int) {}
    int size = 2;
    void setTextSize(int n) { size = n; }
    void setTextColor(int) {}
    void setTextDatum(int) {}
    std::string status;
    int bar = -1, bolts = 0;
    void drawRect(int x, int, int w, int, int color) { assert(x >= 210 && x + w <= 240); bar = color; bolts = 0; }
    void fillRect(int x, int y, int w, int h, int color) { assert(w > 0 && x + w <= 240 && y + h <= 26 && color == bar); }
    void fillTriangle(int, int, int, int, int, int, int) { ++bolts; }
    void drawString(const char* s, int x, int y) {
      assert(strlen(s) * size * 6 <= 240 && x == 120 && y >= 8 && y <= 127);
      if (y == 114) status = s;
    }
  } Display;
  struct Mic Mic;
  struct {
    bool press = false, last = false, edge = false;
    uint32_t at = 0;
    int clicks = 0;
    bool wasDecideClickCount() { return clicks; }
    int getClickCount() { const int n = clicks; clicks = 0; return n; }
    bool wasReleased() { return !press && last; }
    bool pressedFor(uint32_t n) { return press && millis() - at >= n; }
    bool wasReleaseFor(uint32_t n) { return millis() - at >= n; }
    bool isPressed() { return press; }
    bool wasPressed() { return press && !last; }
  } BtnA;
  struct {
    int vin = 5000, reads = 0;
    int getVBUSVoltage() { ++reads; return vin; }
    int cell = 3900, offs = 0;
    bool charge = false;
    int getBatteryVoltage() { return cell; }
    bool isCharging() { return charge; }
    void powerOff() { ++offs; }
    void setBatteryCharge(bool on) { assert(on); }
  } Power;
  struct Config {
    bool output_power, internal_imu, internal_rtc, internal_mic, internal_spk;
    int external_display_value;
  };
  Config config() { return {}; }
  void begin(Config) {}
  void update() {
    bool prev = BtnA.last;
    BtnA.last = BtnA.edge;
    BtnA.edge = BtnA.press;
    if (BtnA.press && !BtnA.last) BtnA.at = millis();
    (void)prev;
  }
} M5;
#include "OpenGMStickS3.ino"

const std::string session = "0123456789abcdef";
const std::string stream = "STREAM " + session + "\n";
const std::string result = "RESULT " + session + " ";
void step(int ms = 20) { while (ms--) loop(); }
void input(const std::string &line, int ms = 20) {
  gmSerial.rx += line;
  step(ms);
}
void key(bool pressed, int ms) {
  M5.BtnA.press = pressed;
  step(ms);
}
void frame(unsigned seed) {
  speech::Frame frame{};
  frame.epoch = speech::active.load();
  for (unsigned i = 0; i < speech::count; ++i)
    frame.pcm[i] = int16_t(seed * 300 + i - 15000);
  speech::capture(frame);
}
int main(int argc, char **argv) {
  USB.mounted = true;
  setup();
  assert(started);
  if (argc == 2 && !strcmp(argv[1], "--pcm")) {
    // Optional fixture mode. Encode raw s16le mono 16 kHz using the same
    // queue and exact line writer as the device. Never opens USB.
    input(stream);
    for (unsigned i = 0; ; ++i) {
      speech::Frame frame{};
      frame.epoch = speech::active.load();
      std::cin.read(reinterpret_cast<char *>(frame.pcm), sizeof(frame.pcm));
      if (!std::cin.gcount()) break;
      if (i % 25 == 0) gmSerial.rx += stream;
      speech::capture(frame);
      step();
      std::cout << gmSerial.tx;
      gmSerial.tx.clear();
    }
    return 0;
  }
  step(600);
  key(true, 1600);
  key(false, 600);
  assert(hid.reports.size() == 2 && hid.reports[0].keycode[0] == HID_KEY_N &&
         hid.reports[0].modifier == KEYBOARD_MODIFIER_LEFTGUI && !hid.reports[1].modifier);
  assert(gmSerial.tx.find("MIC 1\n") != std::string::npos);
  input("STREAM 1234\nSTREAM 0123456789abcdef!\nSTREAM ABCDEF0123456789\n");
  frame(0);
  step();
  assert(!gmLink::streaming() && gmSerial.tx.find("PCM ") == std::string::npos);
  input("UPDATE\n");
  assert(updates == 1);
  input(stream.substr(0, 8));
  assert(!gmLink::streaming());
  input(stream.substr(8));
  assert(gmLink::streaming() && !gmLink::live());
  input(result + "done weights on\nUPDATE\n");
  assert(!*gmLink::label && updates == 1);
  input(result + "practice weights on\n");
  assert(M5.Display.status == "Practice only" && !strcmp(gmLink::label, "weights on"));
  // Capture 100 packets under a simulated 64-byte-per-tick endpoint. Python
  // verifies every byte and sequence including frames near diagnostics.
  gmSerial.tx.clear();
  for (unsigned i = 0; i < 100; ++i) {
    if (i % 25 == 0) gmSerial.rx += stream;
    frame(i);
    step();
  }
  assert(speech::healthy());
  std::cout << gmSerial.tx;
  gmSerial.tx.clear();
  step(1600);
  frame(100);
  step();
  assert(!gmLink::streaming() && gmSerial.tx.find("PCM ") == std::string::npos);
  assert(M5.Display.status == "Waiting for Mac");
  input("GM1 1111111111111111 1 off\n" + stream);
  assert(gmLink::live());
  input(result + "sent turn the weights on\n");
  assert(M5.Display.status == "Sent");
  input(result + "done turn the weights on\n");
  assert(M5.Display.status == "Done");
  input(result + "failed turn the weights off\n");
  assert(M5.Display.status == "Not verified");
  input("RESULT 1111111111111111 done different\n");
  input(result + "done " + std::string(56, 'x') + "\n");
  assert(M5.Display.status == "Not verified");
  input(result + "done " + std::string(55, 'y') + "\n");
  assert(M5.Display.status == "Done" && strlen(gmLink::label) == 55);
  input(result + "missed noise\n");
  assert(M5.Display.status == "No match");
  key(true, 1600);
  key(false, 50);
  assert(hid.reports.size() == 2);
  input("GM1 1111111111111111 2 off\n");
  // A stalled endpoint must not hold up lease expiry or hide packet loss.
  input(stream);
  gmSerial.space = 0;
  for (int i = 0; i < 15; ++i) { frame(i); step(); }
  gmSerial.space = 64;
  step(200);
  frame(15);
  step();
  assert(gmSerial.tx.find("PCM " + session + " 15 ") != std::string::npos);
  frame(16);
  step(2);
  input("STREAM 2222222222222222\n");
  frame(17);
  step();
  assert(gmSerial.tx.find("!\nPCM 2222222222222222 0 ") != std::string::npos);
  // Standby disconnects the old stream even if it was mid-packet.
  frame(18);
  step(1);
  gmSerial.tx.clear();
  input("GM1 3333333333333333 1 ?\nSTANDBY 1\n");
  assert(!strcmp(gmLink::weight, "Linked: no reading"));
  assert(gmLink::standby && !gmLink::streaming() && speech::paused);
  assert(speech::active == 0 && M5.Display.brightness == 0);
  input(stream + "UPDATE\n" + result + "done stale\n");
  assert(!*gmLink::label && updates == 1);
  input("GM1 3333333333333333 2 ?\nSTANDBY 1\n", 1100);
  assert(gmSerial.tx.find("MIC 1\n") != std::string::npos);
  assert(gmSerial.tx.find("ERROR") == std::string::npos);
  assert(gmSerial.tx.find("PCM ") == std::string::npos);
  input("GM1 4444444444444444 1 off\nSTANDBY 0\nSTREAM 2222222222222222\n");
  assert(!gmLink::standby && !speech::paused && !gmLink::streaming());
  assert(M5.Display.brightness == 110);
  input(stream);
  frame(19);
  step();
  assert(gmSerial.tx.find("PCM " + session + " 0 ") != std::string::npos);
  // Simulate a host that suspends USB without explicitly informing us.
  input(stream, 1810);
  assert(gmLink::standby && speech::paused && !gmLink::streaming());
  input("STANDBY 0\n" + stream);
  assert(!gmLink::streaming());
  input("GM1 4444444444444444 2 off\n");
  assert(!gmLink::standby && !gmLink::streaming());
  input(stream);
  assert(gmLink::streaming());
  // Simulate the capture task itself draining in-flight frames twice.
  M5.Mic.boundary = [] { speech::paused = true; };
  for (int i = 1; i <= 2; ++i) {
    speech::paused = false;
    speech::recordUntilPaused();
    assert(M5.Mic.starts == i && M5.Mic.stops == i && !M5.Mic.busy);
  }
  input("UPDATE\n");
  assert(updates == 1);
  gmSerial.connected = false;
  step();
  assert(gmLink::standby && speech::paused && M5.Display.brightness == 0);
  gmSerial.connected = true;
  step();
  assert(!gmLink::standby && !speech::paused && M5.Display.brightness == 110);
  assert(!gmLink::live() && !gmLink::streaming());
  input("UPDATE\n");
  assert(updates == 2);
  input(stream);
  assert(gmLink::streaming() && !gmLink::live());
  assert(gmSerial.tx.find("DO ") == std::string::npos);

  // On the Mac a suspended bus is left alone.
  busUp = false;
  step(200000);
  assert(!detaches && !reboots);
  busUp = true;
  step(20);

  // Switched on without an answer: it keeps offering, never restarts, and stops once somebody answers.
  gmLink::met = gmLink::cold = busUp = false;
  detaches = 0;
  step(2900);
  assert(!detaches);
  step(27000);
  assert(detaches >= 2 && detaches <= 4 && !reboots && !gmLink::standby);
  step(3600000);
  assert(detaches < 60 && !reboots);
  heals = true;
  step(130000);
  assert(busUp && gmLink::met);
  heals = busUp = false;
  detaches = 0;
  step(200000);
  assert(!detaches);
  busUp = true;
  step(20);
  gmLink::reconnects = gmLink::tries = 0;

  // The machine drops the port after waking. The Stick reconnects by itself.
  const std::string beat = "GM1 5555555555555555 ";
  input(beat + "1 off\nSTANDBY 0\n");
  assert(gmLink::live() && gmLink::wanted);
  busUp = false;
  heals = true;
  step(2900);
  assert(!detaches && gmLink::standby && M5.Display.brightness == 0);
  step(600);
  assert(detaches == 1 && busUp && pullUp);
  assert(!gmLink::standby && M5.Display.brightness == 110);
  input("GM1 6666666666666666 1 off\nSTANDBY 0\n", 1100);
  assert(gmSerial.tx.find("\nBATTERY 70 0\nSUPPLY 5000\nVERSION " STICK_VERSION "\n") != std::string::npos);
  assert(gmLink::live() && gmSerial.tx.find("LINK 1 0 0 3900 1\n") != std::string::npos);

  // A helper that is only restarting keeps its USB session and permission.
  step(60000);
  assert(gmLink::standby && detaches == 1);
  input("GM1 7777777777777777 1 off\nSTANDBY 0\n");

  // Five attempts with growing pauses, then exactly one restart.
  busUp = heals = false;

  step(60000);
  assert(detaches >= 4 && detaches <= 6 && !reboots);
  step(40000);
  assert(reboots == 1 || gmLink::tries >= 5);
  for (int i = 0; i < 40 && !reboots; ++i) step(1000);
  assert(reboots >= 1 && gmLink::savedMark == gmLink::SAVED && gmLink::savedRestarts == 1);
  resetWas = ESP_RST_SW;
  gmLink::standby = gmLink::wanted = false;
  gmLink::begin();
  assert(gmLink::wanted && gmLink::standby && gmLink::restarted && !gmLink::savedMark && gmLink::restarts == 1);
  reboots = 0;
  step(600000);
  assert(!reboots && detaches < 40);

  // No power on the port: wait quietly, then act as soon as it returns.
  heals = true;
  busUp = true;
  step(20);
  input("GM1 8888888888888888 1 off\nSTANDBY 1\n");
  busUp = heals = false;
  M5.Power.vin = 0;
  detaches = 0;
  step(600000);
  assert(detaches <= 5 && !reboots && gmLink::outages == 1 && M5.Display.brightness == 0);
  M5.Power.vin = 5000;
  heals = true;
  detaches = 0;
  step(4600);
  assert(detaches == 1 && busUp);

  // Battery colour, bolt and report.
  for (auto [cell, charge, color, percent] : {std::tuple(4200, false, TFT_GREEN, 100), {3750, true, TFT_GREEN, 45},
                                              {3650, false, TFT_YELLOW, 25}, {3336, false, TFT_RED, 1}, {0, false, TFT_RED, 0}}) {
    M5.Power.cell = cell;
    M5.Power.charge = charge;
    gmLink::readBattery();
    input("GM1 aaaaaaaaaaaaaaaa " + std::to_string(cell + 1) + " off\nSTANDBY 0\n");
    gmLink::session[0] = 0;
    assert(gmLink::percent() == percent && M5.Display.bar == color && M5.Display.bolts == (charge ? 2 : 0));
  }

  // On battery the screen dims after a while and comes back for news or a touch. On power it stays bright.
  assert(clockMHz == 80);
  int beats = 0;
  auto stay = [&](const char *state, int seconds) {
    for (int i = 0; i < seconds; ++i) input("GM1 cccccccccccccccc " + std::to_string(++beats) + " " + state + "\nSTANDBY 0\n", 1000);
  };
  stay("off", 30);
  assert(M5.Display.brightness == 110);
  gmLink::supply = 0;
  stay("off", 5);
  assert(M5.Display.brightness == 25);
  stay("on", 5);
  assert(M5.Display.brightness == 110);
  stay("on", 20);
  assert(M5.Display.brightness == 25);
  gmLink::supply = 5000;
  stay("on", 2);
  assert(M5.Display.brightness == 110);

  // Dark for two hours: off when the port gives no power, on when it does.
  const int offs = M5.Power.offs;
  auto sleep = [&](int minutes) {
    for (int i = 0; i < minutes * 60; ++i) input("GM1 cccccccccccccccc " + std::to_string(++beats) + " ?\nSTANDBY 1\n", 1000);
  };
  sleep(180);
  assert(M5.Power.offs == offs && gmLink::standby);
  stay("off", 2);
  M5.Power.vin = 0;
  sleep(115);
  assert(M5.Power.offs == offs);
  sleep(10);
  assert(M5.Power.offs == offs + 1);
  M5.Power.vin = 5000;
  M5.Power.offs = 0;
  stay("off", 2);

  // Only three taps turn it off, awake or dark.
  for (int n : {1, 2, 4, 3}) { M5.BtnA.clicks = n; step(40); }
  assert(M5.Power.offs == 1);
  input("GM1 bbbbbbbbbbbbbbbb 1 off\nSTANDBY 1\n");
  M5.BtnA.clicks = 3;
  step(40);
  assert(M5.Power.offs == 2);

  // The microphone and the power chip never share the bus.
  input("GM1 9999999999999999 1 off\nSTANDBY 0\n");
  const int reads = M5.Power.reads;
  for (int i = 2; i < 12; ++i) input("GM1 9999999999999999 " + std::to_string(i) + " off\nSTANDBY 0\n", 700);
  assert(M5.Power.reads == reads);
}
