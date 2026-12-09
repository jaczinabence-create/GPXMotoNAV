# GPXMotoNAV BLE protocol — S3 target

The phone remains the GPS/navigation source; the S3 board provides display and IMU telemetry.

## GATT
- Service: `4fafc201-1fb5-459e-8fcc-c5c9c331914b`
- Characteristic: `beb5483e-36e1-4688-b7f5-ea07361b26a8`
- One characteristic supports phone writes (navigation) and device notifications (IMU).

## Phone → S3 navigation
Legacy compact JSON keys remain supported: `d` distance to next manoeuvre (m), `t` turn type, `r` remaining route (km), `s` speed (km/h), `u` imperial flag, `l` speed limit (km/h; negative unavailable), `h` heading, `p` route points, `b` road segments.

## S3 → phone IMU notifications
The S3 sends a versioned JSON packet at up to 20 Hz:
```json
{"v":2,"type":"imu","online":true,"calibrated":true,"lean":0.0,"ax":0.0,"ay":0.0,"az":1.0,"gx":0.0,"gy":0.0,"gz":0.0}
```
Acceleration is in g; angular velocity is in degrees/second; lean is in degrees. The phone ignores non-IMU packets and continues using the same characteristic for navigation writes.

Calibration remains local to the S3 and is started on the device while stationary and upright on level ground. Lean is experimental telemetry, not a riding safety or traction limit. Validate sensor axes and lean sign on the actual mounted board before relying on recorded values.
