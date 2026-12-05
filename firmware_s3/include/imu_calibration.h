#pragma once

#include <stdint.h>

namespace motonav {

struct ImuSample {
  float accelXg;
  float accelYg;
  float accelZg;
  float gyroXdps;
  float gyroYdps;
  float gyroZdps;
};

struct ImuCalibration {
  // Gyroscope zero-rate offsets, degrees per second.
  float gyroBiasXdps = 0.0f;
  float gyroBiasYdps = 0.0f;
  float gyroBiasZdps = 0.0f;

  // Normalized gravity vector measured in the installed, upright position.
  float gravityX = 0.0f;
  float gravityY = 0.0f;
  float gravityZ = 1.0f;

  bool valid = false;
};

enum class CalibrationResult : uint8_t {
  Collecting,
  Complete,
  Unstable,
};

// Pure logic: hardware sampling, persistence and UI feedback belong to services.
// Call begin() only after the user confirms the motorcycle/device is stationary
// and upright on reasonably level ground.
class ImuCalibrationCollector {
 public:
  static constexpr uint16_t kRequiredSamples = 200;
  static constexpr float kMaxGyroMagnitudeDps = 3.0f;
  static constexpr float kMinAccelMagnitudeG = 0.90f;
  static constexpr float kMaxAccelMagnitudeG = 1.10f;

  void begin();
  CalibrationResult addSample(const ImuSample& sample);
  const ImuCalibration& result() const { return result_; }
  uint16_t samplesCollected() const { return sampleCount_; }
  void reset();

 private:
  ImuCalibration result_{};
  uint32_t sampleCount_ = 0;
  double sumAx_ = 0.0, sumAy_ = 0.0, sumAz_ = 0.0;
  double sumGx_ = 0.0, sumGy_ = 0.0, sumGz_ = 0.0;
};

}  // namespace motonav
