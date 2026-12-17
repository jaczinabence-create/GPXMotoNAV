#pragma once

#include <SD_MMC.h>
#include <algorithm>
#include <math.h>
#include <stdint.h>
#include <string.h>

// This header is included after Segment2 has been declared in the sketch.
class HybridSdRoadMap {
 public:
  bool begin(int clkPin, int cmdPin, int dataPin) {
    if (!SD_MMC.setPins(clkPin, cmdPin, dataPin)) {
      Serial.println("SDMMC pin setup failed; phone map fallback active");
      return false;
    }
    if (!SD_MMC.begin("/sdcard", true, false, SDMMC_FREQ_DEFAULT, 5)) {
      Serial.println("microSD not mounted; phone map fallback active");
      return false;
    }
    cardOnline_ = true;
    File candidate = SD_MMC.open("/GPXMotoNAV-UK.gpm", FILE_READ);
    if (!candidate) {
      Serial.println("UK map file missing; phone map fallback active");
      return false;
    }
    mapBytes_ = candidate.size();
    uint8_t raw[64] = {0};
    if (candidate.read(raw, sizeof(raw)) != sizeof(raw)) {
      candidate.close();
      Serial.println("UK map header truncated");
      return false;
    }
    if (memcmp(raw, "GPMUKMAP", 8) != 0 ||
        readU16(raw + 8) != 1 || readU16(raw + 10) != 64) {
      candidate.close();
      Serial.println("UK map magic/version/header invalid");
      return false;
    }

    memcpy(&header_, raw, sizeof(header_));
    const uint64_t cellCount = (uint64_t)header_.cols * header_.rows;
    const uint64_t expectedRefs = 64ULL + cellCount * 8ULL;
    const uint64_t expectedRecords =
        (uint64_t)header_.refsOffset + (uint64_t)header_.refCount * 4ULL;
    const uint64_t expectedSize =
        (uint64_t)header_.recordsOffset +
        (uint64_t)header_.recordCount * 20ULL;
    if (header_.cellMdeg != 10 || header_.cols == 0 || header_.rows == 0 ||
        !isfinite(header_.minLon) || !isfinite(header_.maxLon) ||
        !isfinite(header_.minLat) || !isfinite(header_.maxLat) ||
        header_.minLon >= header_.maxLon || header_.minLat >= header_.maxLat ||
        cellCount > 2000000ULL || mapBytes_ > 0xFFFFFFFFULL ||
        header_.refsOffset != expectedRefs ||
        header_.recordsOffset != expectedRecords ||
        expectedSize != mapBytes_) {
      candidate.close();
      Serial.println("UK map offsets or file size invalid");
      return false;
    }
    file_ = candidate;
    mapValid_ = true;
    Serial.printf("UK SD map ready: %llu bytes, grid %ux%u, %lu road records\n",
                  (unsigned long long)mapBytes_, header_.cols, header_.rows,
                  (unsigned long)header_.recordCount);
    return true;
  }

  bool cardOnline() const { return cardOnline_; }
  bool mapValid() const { return mapValid_; }
  uint64_t mapBytes() const { return mapBytes_; }
  uint8_t roadCount() const { return roadCount_; }
  const Segment2 *roads() const { return roads_; }

  bool query(int32_t latitudeE7, int32_t longitudeE7, float headingDeg,
             const Point2 *routePoints, uint8_t routeCount) {
    if (!mapValid_ || !file_) return false;
    routeCount = min((uint8_t)10, routeCount);
    const double lat = latitudeE7 / 10000000.0;
    const double lon = longitudeE7 / 10000000.0;
    if (hasLastQuery_) {
      const double meanLat = (lat + lastLat_) * 0.5 * PI / 180.0;
      const double dx = (lon - lastLon_) * 111320.0 * cos(meanLat);
      const double dy = (lat - lastLat_) * 111320.0;
      float headingDelta = fabsf(headingDeg - lastHeading_);
      if (headingDelta > 180.0f) headingDelta = 360.0f - headingDelta;
      bool routeChanged = routeCount != lastRouteCount_;
      if (!routeChanged) {
        for (uint8_t i = 0; i < routeCount; ++i) {
          if (abs((int)routePoints[i].x - (int)lastRoute_[i].x) > 6 ||
              abs((int)routePoints[i].y - (int)lastRoute_[i].y) > 6) {
            routeChanged = true;
            break;
          }
        }
      }
      if (!routeChanged && sqrt(dx * dx + dy * dy) < 15.0 &&
          headingDelta < 4.0f) return false;
    }
    hasLastQuery_ = true;
    lastLat_ = lat;
    lastLon_ = lon;
    lastHeading_ = headingDeg;
    lastRouteCount_ = min((uint8_t)10, routeCount);
    for (uint8_t i = 0; i < lastRouteCount_; ++i) lastRoute_[i] = routePoints[i];
    const uint8_t previousCount = roadCount_;
    Segment2 previousRoads[MAX_DRAW_ROADS];
    memcpy(previousRoads, roads_, sizeof(previousRoads));
    if (lon < header_.minLon || lon > header_.maxLon ||
        lat < header_.minLat || lat > header_.maxLat) {
      roadCount_ = 0;
      return previousCount != 0;
    }

    const double cellSize = header_.cellMdeg / 1000.0;
    const int centerX = (int)((lon - header_.minLon) / cellSize);
    const int centerY = (int)((lat - header_.minLat) / cellSize);
    uint16_t candidateCount = 0;

    // Keep every query strictly bounded: one sequential reference read per
    // nearby cell. Random seeks for hundreds of sampled IDs were starving BLE
    // packet handling and display animation on the ESP32.
    for (int dy = -1; dy <= 1; ++dy) {
      for (int dx = -1; dx <= 1; ++dx) {
        const int x = centerX + dx, y = centerY + dy;
        if (x < 0 || y < 0 || x >= header_.cols || y >= header_.rows) continue;
        const uint32_t cellId = (uint32_t)y * header_.cols + (uint32_t)x;
        const uint32_t indexPos = 64U + cellId * 8U;
        uint8_t entry[8];
        if (!file_.seek(indexPos) || file_.read(entry, sizeof(entry)) != sizeof(entry)) continue;
        const uint32_t refStart = readU32(entry);
        const uint32_t refTotal = readU32(entry + 4);
        if (refStart >= header_.refCount || refTotal == 0 ||
            refTotal > header_.refCount - refStart) continue;
        const uint32_t take = min((uint32_t)MAX_REFS_PER_CELL, refTotal);
        const uint64_t refsBase = (uint64_t)header_.refsOffset +
            (uint64_t)refStart * 4ULL;
        if (!file_.seek((uint32_t)refsBase)) continue;
        for (uint32_t i = 0; i < take; ++i) {
          uint8_t rawId[4];
          if (file_.read(rawId, sizeof(rawId)) != sizeof(rawId)) break;
          const uint32_t id = readU32(rawId);
          if (id < header_.recordCount && candidateCount < MAX_CANDIDATE_IDS) {
            candidateIds_[candidateCount++] = id;
          }
        }
      }
    }

    if (candidateCount == 0) {
      roadCount_ = 0;
      return previousCount != 0;
    }
    std::sort(candidateIds_, candidateIds_ + candidateCount);
    uint16_t uniqueCount = 0;
    for (uint16_t i = 0; i < candidateCount; ++i) {
      if (uniqueCount == 0 || candidateIds_[i] != candidateIds_[uniqueCount - 1]) {
        candidateIds_[uniqueCount++] = candidateIds_[i];
      }
    }

    queryLat_ = lat;
    queryLon_ = lon;
    queryHeading_ = headingDeg;
    queryRouteCount_ = routeCount;
    for (uint8_t i = 0; i < routeCount; ++i) queryRoute_[i] = routePoints[i];
    queryPreviousCount_ = previousCount;
    memcpy(queryPreviousRoads_, previousRoads, sizeof(queryPreviousRoads_));
    queryCandidateCount_ = uniqueCount;
    queryIndex_ = 0;
    previousRecordId_ = 0xFFFFFFFFUL;
    roadCount_ = 0;
    queryActive_ = true;
    return true;
  }

  bool queryBusy() const { return queryActive_; }

  bool processQueryStep(uint8_t recordBudget = 2) {
    if (!queryActive_) return false;
    const double lat = queryLat_, lon = queryLon_;
    const float headingDeg = queryHeading_;
    const uint8_t routeCount = queryRouteCount_;
    const Point2 *routePoints = queryRoute_;
    uint8_t processed = 0;
    while (queryIndex_ < queryCandidateCount_ && processed < recordBudget) {
      const uint32_t id = candidateIds_[queryIndex_++];
      ++processed;
      const uint64_t recordPos = (uint64_t)header_.recordsOffset + (uint64_t)id * 20ULL;
      if (recordPos + 20ULL > mapBytes_) continue;
      // IDs are sorted and unique. Consecutive records can be streamed without
      // another seek, reducing random-access overhead on the microSD card.
      if (previousRecordId_ == 0xFFFFFFFFUL || id != previousRecordId_ + 1) {
        if (!file_.seek((uint32_t)recordPos)) continue;
      }
      uint8_t raw[20];
      if (file_.read(raw, sizeof(raw)) != sizeof(raw)) continue;
      previousRecordId_ = id;
      const uint8_t roadClass = min((uint8_t)3, raw[0]);
      int32_t lat1 = readI32(raw + 4), lon1 = readI32(raw + 8);
      int32_t lat2 = readI32(raw + 12), lon2 = readI32(raw + 16);
      if (lat1 < header_.minLat * 1e7 || lat1 > header_.maxLat * 1e7 ||
          lat2 < header_.minLat * 1e7 || lat2 > header_.maxLat * 1e7 ||
          lon1 < header_.minLon * 1e7 || lon1 > header_.maxLon * 1e7 ||
          lon2 < header_.minLon * 1e7 || lon2 > header_.maxLon * 1e7) continue;

      const double metersPerLat = 111320.0;
      const double metersPerLon = 111320.0 * cos(lat * PI / 180.0);
      const double dx1 = (lon1 / 1e7 - lon) * metersPerLon;
      const double dy1 = (lat1 / 1e7 - lat) * metersPerLat;
      const double dx2 = (lon2 / 1e7 - lon) * metersPerLon;
      const double dy2 = (lat2 / 1e7 - lat) * metersPerLat;
      const double heading = headingDeg * PI / 180.0;
      const double cosH = cos(heading), sinH = sin(heading);
      const double scale = 175.0 / 210.0;
      const double right1 = dx1 * cosH - dy1 * sinH;
      const double forward1 = dx1 * sinH + dy1 * cosH;
      const double right2 = dx2 * cosH - dy2 * sinH;
      const double forward2 = dx2 * sinH + dy2 * cosH;
      int x1 = lround(right1 * scale), y1 = lround(-forward1 * scale);
      int x2 = lround(right2 * scale), y2 = lround(-forward2 * scale);
      const double midX = (dx1 + dx2) * 0.5;
      const double midY = (dy1 + dy2) * 0.5;
      const double distance = sqrt(midX * midX + midY * midY);
      if (distance > 285.0) continue;

      // Beeline-style route context: retain only nearby roads that cross,
      // meet, or run close to the active route instead of drawing every street.
      float routeDistance = 10000.0f;
      if (routeCount >= 2) {
        for (uint8_t r = 1; r < routeCount; ++r) {
          const float d = segmentDistance(
              (float)x1, (float)y1, (float)x2, (float)y2,
              (float)routePoints[r - 1].x, (float)routePoints[r - 1].y,
              (float)routePoints[r].x, (float)routePoints[r].y);
          if (d < routeDistance) routeDistance = d;
          if (routeDistance <= 1.0f) break;
        }
      } else if (routeCount == 1) {
        routeDistance = min(
            pointSegmentDistance((float)routePoints[0].x, (float)routePoints[0].y,
                                 (float)x1, (float)y1, (float)x2, (float)y2),
            10000.0f);
      } else {
        routeDistance = 0.0f;
      }
      if (routeDistance > 55.0f) continue;

      if (max(x1, x2) < -205 || min(x1, x2) > 205 ||
          max(y1, y2) < -210 || min(y1, y2) > 160) continue;
      x1 = constrain(x1, -205, 205); x2 = constrain(x2, -205, 205);
      y1 = constrain(y1, -210, 160); y2 = constrain(y2, -210, 160);

      const float score = (float)distance - roadClass * 22.0f;
      uint8_t slot = roadCount_;
      if (roadCount_ >= MAX_DRAW_ROADS) {
        slot = 0;
        for (uint8_t j = 1; j < MAX_DRAW_ROADS; ++j) {
          if (scores_[j] > scores_[slot]) slot = j;
        }
        if (score >= scores_[slot]) continue;
      } else {
        ++roadCount_;
      }
      scores_[slot] = score;
      roads_[slot] = {(int16_t)x1, (int16_t)y1, (int16_t)x2, (int16_t)y2, roadClass};
    }
    if (queryIndex_ < queryCandidateCount_) return false;
    queryActive_ = false;
    if (queryPreviousCount_ != roadCount_) return true;
    for (uint8_t i = 0; i < roadCount_; ++i) {
      const Segment2 &a = queryPreviousRoads_[i];
      const Segment2 &b = roads_[i];
      if (a.x1 != b.x1 || a.y1 != b.y1 || a.x2 != b.x2 ||
          a.y2 != b.y2 || a.style != b.style) return true;
    }
    return false;
  }

 private:
  static constexpr uint32_t MAX_REFS_PER_CELL = 24;
  static constexpr uint32_t MAX_CANDIDATE_IDS = 9 * MAX_REFS_PER_CELL;
  static constexpr uint8_t MAX_DRAW_ROADS = 48;

  struct __attribute__((packed)) Header {
    char magic[8];
    uint16_t version, headerSize;
    float minLon, maxLon, minLat, maxLat;
    uint16_t cellMdeg, cols, rows;
    uint32_t recordCount, refCount, refsOffset, recordsOffset;
    uint8_t reserved[14];
  };

  static_assert(sizeof(Header) == 64, "UK map header must be 64 bytes");

  static uint16_t readU16(const uint8_t *p) {
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
  }
  static uint32_t readU32(const uint8_t *p) {
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
  }
  static int32_t readI32(const uint8_t *p) {
    return (int32_t)readU32(p);
  }
  static float pointSegmentDistance(float px, float py, float ax, float ay,
                                    float bx, float by) {
    const float vx = bx - ax, vy = by - ay;
    const float length2 = vx * vx + vy * vy;
    const float t = length2 <= 0.001f ? 0.0f :
        constrain(((px - ax) * vx + (py - ay) * vy) / length2, 0.0f, 1.0f);
    const float dx = px - (ax + t * vx);
    const float dy = py - (ay + t * vy);
    return sqrtf(dx * dx + dy * dy);
  }
  static float segmentDistance(float ax, float ay, float bx, float by,
                               float cx, float cy, float dx, float dy) {
    const float abx = bx - ax, aby = by - ay;
    const float cdx = dx - cx, cdy = dy - cy;
    const float cross1 = abx * (cy - ay) - aby * (cx - ax);
    const float cross2 = abx * (dy - ay) - aby * (dx - ax);
    const float cross3 = cdx * (ay - cy) - cdy * (ax - cx);
    const float cross4 = cdx * (by - cy) - cdy * (bx - cx);
    const bool boxesOverlap =
        max(min(ax, bx), min(cx, dx)) <= min(max(ax, bx), max(cx, dx)) &&
        max(min(ay, by), min(cy, dy)) <= min(max(ay, by), max(cy, dy));
    if (boxesOverlap &&
        ((cross1 <= 0 && cross2 >= 0) || (cross1 >= 0 && cross2 <= 0)) &&
        ((cross3 <= 0 && cross4 >= 0) || (cross3 >= 0 && cross4 <= 0))) {
      return 0.0f;
    }
    return min(
        min(pointSegmentDistance(ax, ay, cx, cy, dx, dy),
            pointSegmentDistance(bx, by, cx, cy, dx, dy)),
        min(pointSegmentDistance(cx, cy, ax, ay, bx, by),
            pointSegmentDistance(dx, dy, ax, ay, bx, by)));
  }

  File file_;
  Header header_{};
  bool cardOnline_ = false;
  bool mapValid_ = false;
  uint64_t mapBytes_ = 0;
  uint32_t candidateIds_[MAX_CANDIDATE_IDS] = {};
  Segment2 roads_[MAX_DRAW_ROADS] = {};
  float scores_[MAX_DRAW_ROADS] = {};
  uint8_t roadCount_ = 0;
  bool queryActive_ = false;
  double queryLat_ = 0, queryLon_ = 0;
  float queryHeading_ = 0;
  Point2 queryRoute_[10] = {};
  uint8_t queryRouteCount_ = 0;
  uint16_t queryCandidateCount_ = 0, queryIndex_ = 0;
  uint32_t previousRecordId_ = 0xFFFFFFFFUL;
  uint8_t queryPreviousCount_ = 0;
  Segment2 queryPreviousRoads_[48] = {};
  bool hasLastQuery_ = false;
  double lastLat_ = 0, lastLon_ = 0;
  float lastHeading_ = 0;
  Point2 lastRoute_[10] = {};
  uint8_t lastRouteCount_ = 0;
};
