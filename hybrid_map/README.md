# GPXMotoNAV HYBRID SD MAP — United Kingdom

This directory contains the offline road-map data pipeline for the
`feature/hybrid-sdmap-uk` development branch.

## Design goals

- Preserve the existing Android navigation, BLE, OTA, IMU, telemetry,
  calibration, route logging, settings, and display features.
- Keep the Android phone as the GPS receiver and route-planning authority.
- Move background road context to the ESP32-S3's microSD card.
- Send only live navigation state and the active route from Android.
- Read only the small geographic area around the rider from SD; never load
  the full UK dataset into RAM.
- Keep the current online road-tile path as a compatibility fallback until
  the SD pipeline has passed real-board tests.

## Target coverage and source

The target region is the Geofabrik OpenStreetMap United Kingdom extract,
including Great Britain and Northern Ireland. The Isle of Man and Channel
Islands are separate extracts and are not included in that UK file.

Source page: https://download.geofabrik.de/europe/united-kingdom/

The raw PBF is a build-time input only. It is not intended to be parsed by the
ESP32 at runtime. A build-time converter will retain routable/displayable
highway geometry, simplify it conservatively, and write a compact spatially
indexed format suitable for random reads from FAT32 microSD.

## Runtime architecture

1. Android continues to calculate GPS position, heading, route, next turn,
   distance, speed, speed limit, and telemetry.
2. Android sends the active route and live navigation values over the existing
   BLE characteristic.
3. Firmware queries nearby road records from the SD map using the current
   geographic position.
4. Firmware projects those roads into the existing heading-up display space
   and draws them beneath the active route.
5. If no valid SD map is mounted, the existing Android-provided background
   road data remains available as a fallback during development.

## Data format requirements

The converter writes a version-1 `GPMUKMAP` binary file plus a JSON manifest. The binary uses little-endian fields, a 64-byte header, a 0.01-degree geographic grid, 8-byte cell-index entries, 32-bit record references, and 20-byte road-segment records. The manifest records source URL, generation time, bounds, grid, counts, and byte sizes. The ESP32 protocol is independently versioned; Android navigation frame v2 adds signed E7 latitude/longitude while firmware continues accepting frame v1.

The final on-card format must provide:

- A versioned manifest with source date, geographic bounds, format version,
  and record counts.
- A compact spatial index mapping geographic cells to byte ranges.
- Road-class metadata for Beeline-style subdued background styling.
- Bounded per-frame reads and bounded RAM use.
- Validation of file lengths and format version before use.

The converter and firmware reader must agree on byte order, coordinate
quantisation, record sizes, and index layout. Do not distribute a map image
or the raw PBF as the runtime map database.

## Storage and compatibility

The board's TF slot is wired for native 1-bit SDMMC. Current board wiring:
CMD GPIO1, CLK GPIO2, D0 GPIO3. Use the board's existing SDMMC wiring; do not
reassign these pins.

A 32 GB card has ample capacity for the raw UK extract and a filtered,
indexed road-only runtime dataset. The runtime dataset should be measured
after conversion before fixing a final size estimate. Use FAT32 for broad
Arduino SD_MMC compatibility; do not assume exFAT support.

## Validation gates

- The existing main branch remains unchanged.
- The hybrid workflow must compile the same feature-complete firmware.
- Missing/unformatted SD must not prevent normal boot or BLE navigation.
- A valid SD map must not change orientation, route guidance, speed,
  speed-limit display, IMU, telemetry, calibration, or OTA behavior.
- Test with a small sample region before producing the full UK image.
- Only switch the SD road layer on by default after map correctness,
  frame time, and long-run stability are verified on the physical board.
