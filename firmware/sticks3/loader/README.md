# Flash loader for the StickS3

`esp32s3.json` is the ESP32-S3 program from [Espressif's esp-flasher-stub v2.0.0](https://github.com/espressif/esp-flasher-stub/releases/tag/v2.0.0), copied from esptool 5.7.0 without its NAND and SPI plugins. It runs in the Stick's memory while the Android app reads and writes the flash, and is gone after the Stick restarts. Espressif offers it under Apache 2.0 or MIT; Open GM uses it under [MIT](LICENSE-MIT.txt).

The Mac app uses esptool itself, with the same program. The Android app has its own client for [Espressif's documented serial protocol](https://docs.espressif.com/projects/esptool/en/latest/esp32s3/advanced-topics/serial-protocol.html), in `StickInstaller.kt`, and contains no esptool code.
