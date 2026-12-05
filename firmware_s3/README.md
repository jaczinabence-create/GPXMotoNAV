# GPXMotoNAV — ESP32-S3 AMOLED firmware

This directory is the next-generation firmware target for the **Waveshare ESP32-S3-Touch-AMOLED-1.75-B** (SKU 31262).

It is intentionally independent from the legacy WROOM firmware in `esp32/`. The WROOM sketch remains untouched.

## Hardware target

- ESP32-S3R8, dual-core LX7, 8 MB PSRAM, 16 MB flash
- 466×466 CO5300 QSPI AMOLED
- CST9217 capacitive touch
- QMI8658 6-axis IMU
- PCF85063 RTC, AXP2101 PMIC, microSD
- BLE connection to the Android app; the phone remains the navigation/GPS source

The **-B** SKU is the enclosure version, not the GNSS version. This firmware must not expect an onboard GNSS receiver.

## UI pages

1. **Navigation** — unobstructed forward-looking map; remaining route distance on the left; next manoeuvre arrow and distance on the right; speed and speed limit at the bottom.
2. **Telemetry** — lean angle, acceleration, angular-rate diagnostics and speed. Sensor-derived values are informational, not a traction or safety limit.
3. **Calibration** — on-device IMU calibration with stationary/upright guidance, stability check, progress, result and retry.

Trip history and general preferences remain in the phone app. Calibration is deliberately available on the device.

## Architecture rules

- Keep hardware drivers behind interfaces; UI and navigation state must not depend on GPIO details.
- Use the ESP32-S3's PSRAM for display buffers and map rendering where supported.
- Keep BLE packet parsing separate from rendering.
- Never block the UI loop while waiting for BLE, SD, touch or IMU operations.
- Calibration must reject movement and unstable readings; do not silently accept a bad zero.
- No GPS dependency on the display unit. The phone supplies position and route data.

## Board references

Use the official Waveshare repository and its bundled examples as the source of truth for display, touch, IMU, PMIC and SD initialization:
https://github.com/waveshareteam/ESP32-S3-Touch-AMOLED-1.75

The board's official validated Arduino core is newer than the legacy WROOM workflow. The S3 build pipeline will be added only after choosing and pinning the matching board support package and library versions; do not reuse the old WROOM pin map or compile settings.
