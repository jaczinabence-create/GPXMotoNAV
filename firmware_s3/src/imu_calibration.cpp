#include "imu_calibration.h"

#include <math.h>

namespace motonav {

void ImuCalibrationCollector::begin() {
  reset();
}

void ImuCalibrationCollector::reset() {
  result_ = ImuCalibration{};
  sampleCount_ = 0;
  sumAx_ = sumAy_ = sumAz_ = 0.0;
  sumGx_ = sumGy_ = sumGz_ = 0.0;
}

CalibrationResult ImuCalibrationCollector::addSample(const ImuSample& s) {
  if (result_.valid) return CalibrationResult::Complete;

  const float accelMagnitude = sqrtf(
      s.accelXg * s.accelXg +
      s.accelYg * s.accelYg +
      s.accelZg * s.accelZg);

  const float gyroMagnitude = sqrtf(
      s.gyroXdps * s.gyroXdps +
      s.gyroYdps * s.gyroYdps +
      s.gyroZdps * s.gyroZdps);

  // A moving/tilting unit or implausible gravity magnitude invalidates the
  // current attempt. The UI should ask the rider to stabilise the motorcycle
  // and explicitly start calibration again.
  if (!isfinite(accelMagnitude) || !isfinite(gyroMagnitude) ||
      accelMagnitude < kMinAccelMagnitudeG ||
      accelMagnitude > kMaxAccelMagnitudeG ||
      gyroMagnitude > kMaxGyroMagnitudeDps) {
    reset();
    return CalibrationResult::Unstable;
  }

  sumAx_ += s.accelXg;
  sumAy_ += s.accelYg;
  sumAz_ += s.accelZg;
  sumGx_ += s.gyroXdps;
  sumGy_ += s.gyroYdps;
  sumGz_ += s.gyroZdps;
  ++sampleCount_;

  if (sampleCount_ < kRequiredSamples) return CalibrationResult::Collecting;

  const double n = static_cast<double>(sampleCount_);
  const float gx = static_cast<float>(sumAx_ / n);
  const float gy = static_cast<float>(sumAy_ / n);
  const float gz = static_cast<float>(sumAz_ / n);
  const float gravityMagnitude = sqrtf(gx * gx + gy * gy + gz * gz);

  if (!isfinite(gravityMagnitude) || gravityMagnitude < 0.9f) {
    reset();
    return CalibrationResult::Unstable;
  }

  result_.gyroBiasXdps = static_cast<float>(sumGx_ / n);
  result_.gyroBiasYdps = static_cast<float>(sumGy_ / n);
  result_.gyroBiasZdps = static_cast<float>(sumGz_ / n);
  result_.gravityX = gx / gravityMagnitude;
  result_.gravityY = gy / gravityMagnitude;
  result_.gravityZ = gz / gravityMagnitude;
  result_.valid = true;

  return CalibrationResult::Complete;
}

}  // namespace motonav
