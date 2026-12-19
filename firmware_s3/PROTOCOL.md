# GPXMotoNAV BLE protocol — S3 target

The phone remains the GPS/navigation source; the S3 board provides display and IMU telemetry.

## GATT
- Service: `4fafc201-1fb5-459e-8fcc-c5c9c331914b`
- Characteristic: `beb5483e-36e1-4688-b7f5-ea07361b26a8`
- One characteristic supports phone writes (navigation) and device notifications (IMU).
- The phone requests a 512-byte ATT MTU before sending navigation frames.

## Phone → S3 navigation (binary v1)

The current Android app sends a compact little-endian binary frame inside an ASCII envelope: a leading `!` followed by standard Base64. The raw frame starts with the ASCII signature `GPXN`; byte 4 is protocol version `1`. The Base64 envelope is used because the ESP32 Arduino BLE callback exposes an Arduino `String`, which must not be trusted to preserve embedded zero bytes. Protocol v2 remains supported for older clients. Protocol v3 sends the road layer in ordered chunks of up to 30 segments per packet. Each chunk repeats the current navigation header and carries a chunk index/count; the S3 queues the writes and commits the new road layer only after every chunk arrives. The phone can send up to 90 road segments in three packets, each comfortably below the 509-byte ATT payload at MTU 512.

| Offset | Type | Meaning |
|---:|---|---|
| 0–3 | 4 bytes | `GPXN` signature |
| 4 | uint8 | Version = 1 (legacy), 2 (GPS position), or 3 (chunked road layer) |
| 5–6 | uint16 | Distance to next manoeuvre, metres |
| 7 | uint8 | Turn: 0 straight, 1 left, 2 right, 3 arrive |
| 8 | uint8 | Speed, km/h |
| 9–10 | int16 | Speed limit, km/h; -1 means unavailable |
| 11–12 | uint16 | Remaining route, deci-kilometres |
| 13–14 | uint16 | Heading, degrees |
| 15 | uint8 | Bit 0 = imperial units |
| 16 | uint8 | Route point count (0–10) |
| 17 | uint8 | Road segment count (v1/v2: 0–35; v3: 0–30 per chunk) |

Version 1 and 2 frames retain the original 18-byte and 26-byte headers. Version 3 uses a 28-byte header: the v2 fields are followed by `chunkIndex` (uint8) and `chunkCount` (uint8). The latitude/longitude fields at offsets 18–25 are retained for wire compatibility with older S3 firmware; Phone Map Engine V2 does not use them for map lookup or rendering. Route points follow the header. Each point is two signed little-endian int16 values (x, y), in display-relative pixels. Road segments follow the route points. Each segment is one style byte (0 local/service, 1 secondary/tertiary, 2 primary, 3 trunk/motorway), followed by four signed little-endian int16 values (x1, y1, x2, y2). Version 3 uses up to 30 segments per chunk and up to 90 segments per complete map frame.

The legacy compact JSON keys remain accepted by the firmware for compatibility: `d`, `t`, `r`, `s`, `u`, `l`, `h`, `p`, `b`. JSON road segments use the default local-road style. The current app uses binary v3; JSON and binary v1/v2 parsing remain compatibility paths.

## Map data pipeline

- Android fetches and decodes OpenFreeMap vector tiles using the OpenMapTiles schema around the current position.
- Matching road fragments clipped at neighbouring vector-tile boundaries are stitched by source feature ID and endpoint proximity.
- Android selects road features that approach the planned route, then sends their visible connected geometry in route-relevance order. Up to 90 compact line segments are delivered as three ordered BLE writes; the S3 buffers the chunks and swaps the road layer atomically when the full frame is present.
- The ESP32-S3 only draws screen-space road geometry; it does not read or query a microSD map for navigation context.
- The phone's temporary vector-tile cache is a performance cache; map tiles are never uploaded to or rendered from the S3.
- OpenMapTiles does not provide a dependable general `maxspeed` attribute. Speed-limit lookup therefore remains a separate OpenStreetMap lookup.

## S3 → phone IMU notifications

The S3 sends a versioned JSON packet at up to 20 Hz:
```json
{"v":2,"type":"imu","online":true,"calibrated":true,"lean":0.0,"ax":0.0,"ay":0.0,"az":1.0,"gx":0.0,"gy":0.0,"gz":0.0}
```
Acceleration is in g; angular velocity is in degrees/second; lean is in degrees. The phone ignores non-IMU packets and continues using the same characteristic for navigation writes.

Calibration remains local to the S3 and is started on the device while stationary and upright on level ground. Lean is experimental telemetry, not a riding safety or traction limit. Validate sensor axes and lean sign on the actual mounted board before relying on recorded values.
