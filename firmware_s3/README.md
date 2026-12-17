# GPXMotoNAV S3 firmware

Target: Waveshare ESP32-S3-Touch-AMOLED-1.75-B (SKU 31262).

## Build and flash

The GitHub Actions workflow in .github/workflows/build_s3.yml compiles this sketch using the official Waveshare board libraries and Arduino-ESP32 3.3.10. A successful run publishes the GPXMotoNAV-S3-firmware artifact.

The merged image is intended to be flashed at offset 0x0 with esptool. Split images are also included for diagnosis. Do not mix files from different workflow runs.

## First-test features

- CO5300 466x466 AMOLED initialisation and GPX black/gold interface.
- CST9217 touch input for switching Navigation / Telemetry / Calibration pages.
- QMI8658 accelerometer and gyroscope sampling.
- On-device stationary calibration with 200 samples and Preferences persistence.
- BLE GATT service/characteristic compatible with the existing Android app UUIDs.
- Versioned compact binary BLE navigation frames (up to 90 phone-projected road segments) with legacy JSON compatibility.
- Turn-distance values are display-stepped by the phone app (100 m above 500 m, 50 m down to 50 m, then 25 m and 0 m); route progress remains precise on the phone.
- Phone-owned OpenFreeMap / OpenMapTiles vector tile decoding, road-class styling, viewport clipping and heading-up projection; the S3 draws only the geometry received over BLE.
- Android in-memory and 32 MB disk tile caches with a 12-hour refresh window.
- Projected route and layered road rendering in the circular map field.

## Hardware validation required

This is a hardware bring-up candidate, not yet a validated road-use instrument. Verify screen rotation, touch mirroring, sensor axes, lean-angle sign, BLE packet delivery and long-run stability on the actual board. Calibrate only after mounting the display in its final orientation, with the motorcycle stationary and upright on level ground.

Lean telemetry is experimental information only, not a traction, cornering or safety limit. Do not configure or calibrate the device while riding.

## Toolchain

- Arduino-ESP32 3.3.10
- 16 MB flash
- app3M_fat9M_16MB partition scheme
- Official Waveshare bundled libraries, checked out by CI
- ArduinoJson 7.4.2
