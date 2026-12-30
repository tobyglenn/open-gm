// USB microphone for the Gym Monster Helper and Mac. The only HID
// shortcut is a separate, physical setup gesture, never a voice command.
#include <M5Unified.h>
#include <USB.h>
#include <USBHID.h>
#include <USBCDC.h>

#if !defined(CONFIG_IDF_TARGET_ESP32S3) || ARDUINO_USB_MODE || ARDUINO_USB_CDC_ON_BOOT
#error Build for ESP32-S3 with TinyUSB and USB CDC on boot disabled.
#endif

SET_LOOP_TASK_STACK_SIZE(24 * 1024);
USBCDC gmSerial;
#include "GMUSB.h"
#include "Speech.h"

namespace {
USBHID hid(HID_ITF_PROTOCOL_KEYBOARD);
constexpr uint8_t descriptor[] = {
    TUD_HID_REPORT_DESC_KEYBOARD(HID_REPORT_ID(HID_REPORT_ID_KEYBOARD))
};
class SetupKeyboard : public USBHIDDevice {
 public:
  uint16_t _onGetDescriptor(uint8_t *buffer) override {
    memcpy(buffer, descriptor, sizeof(descriptor));
    return sizeof(descriptor);
  }
} keyboard;

bool started = false;
using gmLink::message;

// Green, yellow or red, and always the fill level too. The bolt means charging.
void drawBattery() {
  auto &lcd = M5.Display;
  const int percent = gmLink::percent();
  const int color = percent > 40 ? TFT_GREEN : percent > 15 ? TFT_YELLOW : TFT_RED;
  lcd.drawRect(212, 9, 23, 14, color);
  lcd.fillRect(235, 13, 3, 6, color);
  lcd.fillRect(214, 11, percent < 10 ? 2 : percent * 19 / 100, 10, color);
  if (gmLink::charging) {
    lcd.fillTriangle(225, 6, 218, 17, 224, 17, TFT_WHITE);
    lcd.fillTriangle(222, 26, 229, 15, 223, 15, TFT_WHITE);
  }
}

// Three taps on the blue bar. Charging carries on while the Stick is off.
void turnOff() {
  auto &lcd = M5.Display;
  lcd.fillScreen(TFT_BLACK);
  lcd.setTextSize(2);
  lcd.setTextDatum(middle_center);
  lcd.setTextColor(TFT_WHITE);
  lcd.drawString("Turning off", 120, 47);
  lcd.setTextSize(1);
  lcd.drawString("Press Power to turn it on", 120, 81);
  lcd.setBrightness(110);
  delay(1500);
  M5.Power.powerOff();
}

void draw() {
  static const char *oldStatus = nullptr, *oldMic = nullptr;
  static char oldTitle[61]{}, oldHint[21]{};
  static int oldBattery = -1;
  static bool dark = false, dim = false;
  static uint32_t bright = 0;
  if (gmLink::standby) {
    if (!dark) M5.Display.setBrightness(0);
    dark = true;
    oldStatus = nullptr;
    return;
  }
  const bool audio = gmLink::streaming();
  const bool live = gmLink::live();
  const char *status = live ? gmLink::weight : audio ? "Practice only" : "Open GM";
  const char *title = *gmLink::label ? gmLink::label : audio ? "No command yet" : "Software " STICK_VERSION;
  const char *detail = *gmLink::hint ? gmLink::hint : audio ? "Ready" : tud_mounted() ? "Waiting for Mac" : "No USB link";
  const char *mic = audio ? "Listening" : "Mic idle";
  const uint32_t sound = speech::lastSound.load();
  if (!speech::healthy() && !speech::starting()) mic = "Mic unavailable";
  else if (audio && sound && int32_t(sound - gmLink::changedAt) > 0)
    mic = millis() - sound < 1500 ? "Sound detected" : "Sound: no match";
  const int battery = gmLink::percent() * 2 + gmLink::charging;
  // On battery the screen is the largest user after the processor. Bright for
  // anything new or a touch, then low but still readable.
  if (oldStatus != status || strcmp(oldTitle, title) || strcmp(oldHint, detail) || M5.BtnA.isPressed()) bright = millis();
  const bool low = gmLink::supply <= gmLink::SUPPLIED && millis() - bright >= 15000;
  if (!dark && low != dim) M5.Display.setBrightness(low ? 25 : 110);
  dim = low;
  if (oldBattery == battery && oldStatus == status && oldMic == mic && !strcmp(oldTitle, title) && !strcmp(oldHint, detail)) return;
  oldStatus = status;
  oldMic = mic;
  oldBattery = battery;
  strcpy(oldTitle, title);
  strcpy(oldHint, detail);
  auto &lcd = M5.Display;
  lcd.fillScreen(TFT_BLACK);
  lcd.setTextSize(2);
  lcd.setTextDatum(middle_center);
  lcd.setTextColor(TFT_WHITE);
  lcd.drawString(mic, 120, 16);
  lcd.setTextColor(live ? TFT_CYAN : TFT_ORANGE);
  lcd.drawString(status, 120, 47);
  lcd.setTextColor(TFT_WHITE);
  const size_t n = strlen(title);
  if (n <= 20) lcd.drawString(title, 120, 81);
  else {
    lcd.setTextSize(1);
    if (n <= 38) lcd.drawString(title, 120, 81);
    else {
      char first[39];
      size_t width = 38;
      while (width > 22 && title[width] != ' ') --width;
      if (title[width] != ' ') width = 38;
      memcpy(first, title, width);
      first[width] = 0;
      lcd.drawString(first, 120, 74);
      lcd.drawString(title + width + (title[width] == ' '), 120, 88);
    }
    lcd.setTextSize(2);
  }
  lcd.setTextColor(!strcmp(detail, "Done") ? TFT_GREEN : TFT_ORANGE);
  lcd.drawString(detail, 120, 114);
  drawBattery();
  if (dark) {
    lcd.setBrightness(110);
    dark = false;
  }
}

void button() {
  static bool armed = false, held = false, releasePending = false, sent = false;
  static uint32_t lastInactive = 0;
  if (M5.BtnA.wasDecideClickCount() && M5.BtnA.getClickCount() == 3) {
    turnOff();
    return;
  }
  const bool connected = USB && hid.ready() && !gmLink::standby && !gmLink::live() && !gmLink::streaming();
  if (releasePending) {
    hid_keyboard_report_t empty{};
    if (USB && hid.ready() && hid.SendReport(HID_REPORT_ID_KEYBOARD, &empty, sizeof(empty))) {
      releasePending = false;
      message(sent ? "Win+N sent" : "USB error", "Practice only");
    }
    return;
  }
  if (!connected) {
    armed = false;
    held = false;
    lastInactive = millis();
  }
  if (!armed && connected) {
    if (M5.BtnA.isPressed()) lastInactive = millis();
    if (millis() - lastInactive >= 500) armed = true;
  }
  if (armed && M5.BtnA.wasPressed()) held = true;
  if (M5.BtnA.wasReleased()) held = false;
  if (!held || !M5.BtnA.pressedFor(1500)) return;
  armed = held = false;
  hid_keyboard_report_t shortcut{};
  shortcut.modifier = KEYBOARD_MODIFIER_LEFTGUI;
  shortcut.keycode[0] = HID_KEY_N;
  sent = hid.SendReport(HID_REPORT_ID_KEYBOARD, &shortcut, sizeof(shortcut));
  releasePending = true;
}
}  // namespace

void setup() {
  auto config = M5.config();
  config.output_power = false;
  config.internal_imu = config.internal_rtc = false;
  config.internal_mic = true;
  config.internal_spk = false;
  config.external_display_value = 0;
  M5.begin(config);
  if (M5.Display.getBoard() != m5::board_t::board_M5StickS3) return;
  M5.Display.setRotation(1);
  if (M5.Display.width() != 240 || M5.Display.height() != 135) return;
  M5.Power.setBatteryCharge(true);
  setCpuFrequencyMhz(80);  // the slowest that USB allows, and plenty for 16 kHz sound
  gmLink::begin();
  M5.Display.setBrightness(gmLink::standby ? 0 : 110);

  USB.VID(0x303a);
  USB.PID(0x0002);
  USB.productName("Open GM StickS3");
  USB.manufacturerName("Open GM");
  USB.serialNumber("__MAC__");  // Arduino uses this board's eFuse MAC.
  gmSerial.begin(115200);
  if (hid.addDevice(&keyboard, sizeof(descriptor))) {
    hid.begin();
    started = USB.begin();
  }
  gmSerial.enableReboot(false);
  gmSerial.setTxTimeoutMs(0);
  message(started ? "Starting microphone" : "USB error", "Starting");
  draw();
  if (started) {
    speech::begin();
    message(nullptr, nullptr);
  }
}

void loop() {
  delay(1);
  if (!started) return;
  gmLink::poll();
  speech::transmit();
  static uint32_t lastDisplay = 0;
  if (millis() - lastDisplay >= 20) {
    lastDisplay = millis();
    M5.update();
    button();
    draw();
  }
}
