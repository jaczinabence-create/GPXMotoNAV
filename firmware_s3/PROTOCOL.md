# GPXMotoNAV BLE protocol — S3 target

The Android phone remains the navigation source. The S3 display does not require its own GNSS receiver.

## Existing transport (preserve)

- BLE service UUID: `4fafc201-1fb5-459e-8fcc-c5c9c331914b`
- BLE characteristic UUID: `beb5483e-36e1-4688-b7f5-ea07361b26a8`
- Device name may remain `GPXMotoNAV-ESP32` for app discovery compatibility.
- The existing compact JSON keys remain supported during migration:
  - `d`: distance to next manoeuvre, metres
  - `t`: manoeuvre type
  - `r`: remaining route distance, kilometres
  - `s`: speed, km/h
  - `u`: imperial flag (1 = imperial)
  - `l`: speed limit, km/h; negative means unavailable
  - `h`: target heading
  - `p`: route points
  - `b`: background road segments

The exact point/segment coordinate semantics must be retained from the Android sender and documented before changing map rendering.

## S3 additions (versioned)

New device-to-phone status and phone-to-device commands must use an explicit protocol version and must not overload the legacy keys. Proposed envelope:

```json
{
  "v": 2,
  "type": "device_status",
  "page": "navigation",
  "imu": {
    "ready": true,
    "calibrated": false
  }
}
```

Calibration is initiated locally on the device. The phone may receive status/events, but the calibration screen and its start/retry control remain available without the phone connected.

Do not implement a breaking protocol change until both Android sender and S3 receiver are updated together.
