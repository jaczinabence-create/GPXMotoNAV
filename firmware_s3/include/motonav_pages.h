#pragma once

#include <stdint.h>

namespace motonav {

enum class DisplayPage : uint8_t {
  Navigation = 0,
  Telemetry = 1,
  Calibration = 2,
};

enum class CalibrationState : uint8_t {
  NotCalibrated = 0,
  WaitingForStationary = 1,
  Sampling = 2,
  Complete = 3,
  Unstable = 4,
  SensorError = 5,
};

struct NavigationDisplayState {
  float remainingDistanceMeters = 0.0f;
  float manoeuvreDistanceMeters = 0.0f;
  int16_t manoeuvreType = 0;
  float speedKmh = 0.0f;
  int16_t speedLimitKmh = -1;
  bool imperialUnits = false;
  bool routeAvailable = false;
};

struct TelemetryDisplayState {
  float leanAngleDegrees = 0.0f;
  float longitudinalAccelerationG = 0.0f;
  float lateralAccelerationG = 0.0f;
  float gyroXDegreesPerSecond = 0.0f;
  float gyroYDegreesPerSecond = 0.0f;
  float gyroZDegreesPerSecond = 0.0f;
  bool imuReady = false;
  bool calibrated = false;
};

}  // namespace motonav
