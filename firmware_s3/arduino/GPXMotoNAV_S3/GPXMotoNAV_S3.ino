#include <Arduino.h>
#include <esp_heap_caps.h>
#include <string>
#include <cstring>
#include <Wire.h>
#include <Preferences.h>
#include <ArduinoJson.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>
#include "Arduino_GFX_Library.h"
#include "pin_config.h"
#include "SensorQMI8658.hpp"
#include "TouchDrvCSTXXX.hpp"

// GPXMotoNAV S3 — Waveshare ESP32-S3-Touch-AMOLED-1.75-B, SKU 31262.
// The Android phone remains the GPS and navigation source.

static constexpr char SERVICE_UUID[] = "4fafc201-1fb5-459e-8fcc-c5c9c331914b";
static constexpr char CHARACTERISTIC_UUID[] = "beb5483e-36e1-4688-b7f5-ea07361b26a8";
static constexpr char DEVICE_NAME[] = "GPXMotoNAV-ESP32";

static constexpr uint16_t BLACK = 0x0000, PANEL = 0x1082, GOLD = 0xD6A5;
static constexpr uint16_t WHITE = 0xFFFF, MUTED = 0x9CF3, GREEN = 0x7E8C;
static constexpr uint16_t RED = 0xF986, ROAD = 0x4208, ROUTE = 0x5FEF;

Arduino_DataBus *displayBus = new Arduino_ESP32QSPI(
  LCD_CS, LCD_SCLK, LCD_SDIO0, LCD_SDIO1, LCD_SDIO2, LCD_SDIO3);
Arduino_CO5300 *display = new Arduino_CO5300(
  displayBus, LCD_RESET, 0, LCD_WIDTH, LCD_HEIGHT, 6, 0, 0, 0);

// The 466x466 RGB565 frame is rendered in PSRAM, then flushed as one image.
// This prevents the visible clear-and-redraw flicker of direct-to-panel drawing.
class PsramCanvas : public Arduino_Canvas {
public:
  using Arduino_Canvas::Arduino_Canvas;

  bool begin(int32_t speed = GFX_NOT_DEFINED) override {
    if ((speed != GFX_SKIP_OUTPUT_BEGIN) && _output && !_output->begin(speed)) {
      return false;
    }
    if (!_framebuffer) {
      const size_t bytes = (size_t)_width * (size_t)_height * sizeof(uint16_t);
      _framebuffer = (uint16_t *)heap_caps_malloc(
          bytes, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
    }
    return _framebuffer != nullptr;
  }

  uint16_t *pixels() { return _framebuffer; }
};

PsramCanvas *framebuffer = new PsramCanvas(LCD_WIDTH, LCD_HEIGHT, display);
Arduino_GFX *gfx = nullptr;
bool framebufferActive = false;
uint16_t *navStaticLayer = nullptr;
bool navStaticLayerReady = false;
static constexpr size_t FRAMEBUFFER_BYTES =
    (size_t)LCD_WIDTH * (size_t)LCD_HEIGHT * sizeof(uint16_t);

SensorQMI8658 imu;
TouchDrvCSTXXX touch;
Preferences prefs;
BLECharacteristic *navCharacteristic = nullptr;

enum Page : uint8_t { PAGE_NAV = 0, PAGE_TELEMETRY = 1, PAGE_CALIBRATION = 2 };
Page currentPage = PAGE_NAV;

struct Point2 { int16_t x, y; };
struct Segment2 { int16_t x1, y1, x2, y2; };
struct NavState {
  int distanceM = 0, turnType = 0, speedKmh = 0, speedLimitKmh = -1;
  float remainingKm = 0, heading = 0;
  bool imperial = false, received = false;
  Point2 route[10]; uint8_t routeCount = 0;
  Segment2 roads[10]; uint8_t roadCount = 0;
  uint32_t lastPacketMs = 0;
} nav;
NavState navTarget;
NavState navFrom;
bool navAnimating = false;
uint32_t navAnimationStartMs = 0;
uint32_t navAnimationDurationMs = 250;
uint32_t lastNavFrameMs = 0;
bool lastRenderedBleConnected = false;
bool lastRenderedNavWaiting = true;
uint32_t lastPacketReceivedMs = 0;

struct ImuState {
  float ax = 0, ay = 0, az = 1, gx = 0, gy = 0, gz = 0;
  float filteredLeanDeg = 0;
  bool online = false;
} motion;

volatile bool touchIRQ = false;
portMUX_TYPE packetMux = portMUX_INITIALIZER_UNLOCKED;
char pendingPacket[1024] = {0};
bool packetPending = false;
volatile bool bleConnected = false;
bool calibrationRunning = false, calibrationValid = false, calibrationUnstable = false;
uint16_t calibrationSamples = 0;
static constexpr uint16_t CALIBRATION_REQUIRED = 200;
double sumAx = 0, sumAy = 0, sumAz = 0, sumGx = 0, sumGy = 0, sumGz = 0;
float gyroBiasZ = 0, referenceAx = 0, referenceAy = 0, referenceAz = 1;
uint32_t lastImuMs = 0, lastDrawMs = 0, lastTouchMs = 0, lastCalibrationSampleMs = 0, lastNotifyMs = 0;

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer *) override { bleConnected = true; }
  void onDisconnect(BLEServer *) override { bleConnected = false; BLEDevice::startAdvertising(); }
};
class CharacteristicCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *characteristic) override {
    String value = characteristic->getValue();
    if (value.length() == 0) return;
    portENTER_CRITICAL(&packetMux);
    size_t n = value.length();
    if (n >= sizeof(pendingPacket)) n = sizeof(pendingPacket) - 1;
    memcpy(pendingPacket, value.c_str(), n);
    pendingPacket[n] = '\0';
    packetPending = true;
    portEXIT_CRITICAL(&packetMux);
  }
};

static void centered(const char *s, int16_t y, uint8_t size, uint16_t color) {
  gfx->setTextSize(size); gfx->setTextColor(color);
  int16_t x1, y1; uint16_t w, h;
  gfx->getTextBounds(s, 0, y, &x1, &y1, &w, &h);
  gfx->setCursor((LCD_WIDTH - (int16_t)w) / 2, y); gfx->print(s);
}
static void header(const char *label) {
  gfx->fillRect(0, 0, LCD_WIDTH, 42, BLACK);
  gfx->setTextSize(2); gfx->setTextColor(GOLD); gfx->setCursor(28, 14); gfx->print("GPX");
  gfx->setTextColor(WHITE); gfx->print(" motoNAV");
  gfx->setTextSize(1); gfx->setTextColor(MUTED); gfx->setCursor(350, 18); gfx->print(label);
}
static void footer() {
  gfx->drawFastHLine(42, 424, 382, 0x2945);
  const char *labels[] = {"NAV", "DATA", "ZERO"};
  for (int i = 0; i < 3; ++i) {
    int x = 100 + i * 133; uint16_t c = (currentPage == i) ? GOLD : MUTED;
    gfx->fillCircle(x, 444, 3, c); gfx->setTextSize(1); gfx->setTextColor(c);
    gfx->setCursor(x - 12, 454); gfx->print(labels[i]);
  }
}
static void turnArrow(int type, int cx, int cy) {
  if (type == 3) { gfx->drawCircle(cx, cy, 27, GOLD); gfx->drawCircle(cx, cy, 20, GOLD); gfx->drawLine(cx-10,cy,cx+10,cy,GOLD); return; }
  if (type == 0) { gfx->drawLine(cx,cy+25,cx,cy-20,GOLD); gfx->drawLine(cx,cy-20,cx-11,cy-7,GOLD); gfx->drawLine(cx,cy-20,cx+11,cy-7,GOLD); return; }
  int d = type == 1 ? -1 : 1;
  gfx->drawLine(cx,cy+24,cx,cy-2,GOLD); gfx->drawLine(cx,cy-2,cx+d*20,cy-2,GOLD);
  gfx->drawLine(cx+d*20,cy-2,cx+d*9,cy-14,GOLD); gfx->drawLine(cx+d*20,cy-2,cx+d*9,cy+10,GOLD);
}
// Fixed navigation chrome is rendered once and kept as a PSRAM snapshot.
// Each frame restores this clean base, then draws only the moving map and values.
static void drawNavigationBase() {
  gfx->fillScreen(BLACK);
  header("RIDE");
  const int cx=233, cy=232, radius=145;
  gfx->fillCircle(cx,cy,radius,0x0861);
  gfx->drawCircle(cx,cy,radius,0x39C7);
  gfx->drawCircle(cx,cy,radius-2,0x2104);

  gfx->fillRoundRect(20,58,126,76,14,PANEL);
  gfx->setTextColor(MUTED); gfx->setTextSize(1);
  gfx->setCursor(34,70); gfx->print("NEXT IN");
  gfx->fillRoundRect(320,58,126,76,14,PANEL);

  gfx->fillRoundRect(54,350,154,60,14,PANEL);
  gfx->setTextSize(1); gfx->setTextColor(MUTED);
  gfx->setCursor(70,361); gfx->print("SPEED");
  gfx->setCursor(155,390); gfx->setTextColor(GOLD); gfx->print("km/h");

  gfx->fillRoundRect(258,350,154,60,14,PANEL);
  gfx->setTextSize(1); gfx->setTextColor(MUTED);
  gfx->setCursor(274,361); gfx->print("SPEED LIMIT");
  gfx->setCursor(360,390); gfx->setTextColor(GOLD); gfx->print("km/h");
  footer();
}

static void ensureNavigationBase() {
  if (!framebufferActive || navStaticLayerReady || !framebuffer->pixels()) return;
  navStaticLayer = (uint16_t *)heap_caps_malloc(
      FRAMEBUFFER_BYTES, MALLOC_CAP_SPIRAM | MALLOC_CAP_8BIT);
  if (!navStaticLayer) {
    Serial.println("Navigation layer cache unavailable; using buffered full-frame rendering");
    return;
  }
  drawNavigationBase();
  memcpy(navStaticLayer, framebuffer->pixels(), FRAMEBUFFER_BYTES);
  navStaticLayerReady = true;
  Serial.println("Navigation static layer cached in PSRAM");
}

static void drawNavigation() {
  ensureNavigationBase();
  if (navStaticLayerReady) {
    memcpy(framebuffer->pixels(), navStaticLayer, FRAMEBUFFER_BYTES);
  } else {
    drawNavigationBase();
  }

  const int cx=233, cy=232;
  for (uint8_t i=0;i<nav.roadCount;i++) {
    auto &s=nav.roads[i];
    gfx->drawLine(cx+s.x1,cy+s.y1,cx+s.x2,cy+s.y2,ROAD);
  }
  for (uint8_t i=1;i<nav.routeCount;i++) {
    gfx->drawLine(cx+nav.route[i-1].x,cy+nav.route[i-1].y,
                  cx+nav.route[i].x,cy+nav.route[i].y,ROUTE);
    gfx->drawLine(cx+nav.route[i-1].x+1,cy+nav.route[i-1].y,
                  cx+nav.route[i].x+1,cy+nav.route[i].y,ROUTE);
  }
  gfx->fillCircle(cx,cy,7,WHITE);
  gfx->fillTriangle(cx,cy-17,cx-7,cy+2,cx+7,cy+2,GOLD);

  // Dynamic turn/distance fields are cleared locally, never by clearing the panel.
  gfx->fillRect(28,84,110,34,PANEL);
  char d[18];
  const bool longDistance = nav.imperial ? nav.distanceM >= 1609 : nav.distanceM >= 1000;
  if(nav.imperial) {
    if(longDistance) snprintf(d,sizeof(d),"%.1f",nav.distanceM/1609.344f);
    else snprintf(d,sizeof(d),"%d",(int)round(nav.distanceM*3.28084f));
  } else {
    if(longDistance) snprintf(d,sizeof(d),"%.1f",nav.distanceM/1000.0f);
    else snprintf(d,sizeof(d),"%d",nav.distanceM);
  }
  gfx->setTextColor(WHITE); gfx->setTextSize(3); gfx->setCursor(34,88); gfx->print(d);
  gfx->fillRect(28,116,112,15,PANEL);
  gfx->setTextSize(1); gfx->setTextColor(GOLD); gfx->setCursor(34,119);
  gfx->print(nav.imperial ? (longDistance ? "mi" : "ft") : (longDistance ? "km" : "metres"));

  gfx->fillRect(326,62,114,54,PANEL);
  turnArrow(nav.turnType,383,88);
  gfx->fillRect(348,115,92,18,PANEL);
  gfx->setTextSize(1); gfx->setTextColor(GOLD); gfx->setCursor(355,119);
  if(nav.imperial && nav.distanceM < 1609) gfx->printf("%d ft",(int)round(nav.distanceM*3.28084f));
  else if(nav.imperial) gfx->printf("%.1f mi",nav.distanceM/1609.344f);
  else if(nav.distanceM >= 1000) gfx->printf("%.1f km",nav.distanceM/1000.0f);
  else gfx->printf("%d m",nav.distanceM);

  gfx->fillRect(66,374,136,31,PANEL);
  gfx->setTextSize(3); gfx->setTextColor(WHITE); gfx->setCursor(70,377);
  gfx->print(nav.imperial ? (int)round(nav.speedKmh*0.621371f) : nav.speedKmh);
  gfx->setTextSize(1); gfx->setTextColor(GOLD); gfx->setCursor(155,390);
  gfx->print(nav.imperial?"mph":"km/h");

  gfx->fillRect(270,374,136,31,PANEL);
  gfx->setTextSize(3); gfx->setTextColor(nav.speedLimitKmh>=0?WHITE:MUTED);
  gfx->setCursor(274,377);
  if(nav.speedLimitKmh<0) gfx->print("--");
  else gfx->print(nav.imperial?(int)round(nav.speedLimitKmh*0.621371f):nav.speedLimitKmh);
  gfx->setTextSize(1); gfx->setTextColor(GOLD); gfx->setCursor(360,390);
  gfx->print(nav.imperial?"mph":"km/h");

  gfx->fillCircle(420,22,4,bleConnected?GREEN:RED);
  gfx->fillRect(150,310,170,20,0x0861);
  const bool waitingForPhone = !nav.received || millis()-nav.lastPacketMs>5000;
  if(waitingForPhone) {
    gfx->setTextSize(1); gfx->setTextColor(MUTED);
    gfx->setCursor(164,318); gfx->print("WAITING FOR PHONE");
  }
  lastRenderedBleConnected = bleConnected;
  lastRenderedNavWaiting = waitingForPhone;
}
static void drawTelemetry() {
  gfx->fillScreen(BLACK); header("LIVE DATA"); gfx->drawCircle(233,230,142,0x39C7); gfx->drawCircle(233,230,140,0x2104);
  gfx->setTextColor(MUTED); gfx->setTextSize(2); gfx->setCursor(65,80); gfx->print("LEAN ANGLE");
  char lean[20]; snprintf(lean,sizeof(lean),"%.1f",motion.filteredLeanDeg); centered(lean,135,5,GOLD); centered("degrees",190,1,MUTED);
  gfx->drawFastHLine(75,225,316,0x4208);
  gfx->setTextSize(1); gfx->setTextColor(MUTED); gfx->setCursor(65,252); gfx->print("ACCELERATION (g)");
  gfx->setCursor(65,273); gfx->setTextColor(WHITE); gfx->printf("X %+.2f  Y %+.2f  Z %+.2f",motion.ax,motion.ay,motion.az);
  gfx->setTextColor(MUTED); gfx->setCursor(65,312); gfx->print("GYROSCOPE (dps)");
  gfx->setCursor(65,333); gfx->setTextColor(WHITE); gfx->printf("X %+.1f  Y %+.1f  Z %+.1f",motion.gx,motion.gy,motion.gz);
  gfx->setTextColor(motion.online?GREEN:RED); gfx->setCursor(65,375); gfx->print(motion.online?"IMU ONLINE":"IMU NOT DETECTED");
  footer();
}
static void drawCalibration() {
  gfx->fillScreen(BLACK); header("IMU ZERO"); centered("SENSOR CALIBRATION",74,2,GOLD);
  centered("Keep the bike upright and still",112,1,MUTED); centered("on level ground.",130,1,MUTED);
  gfx->drawCircle(233,245,82,0x4208); gfx->drawCircle(233,245,76,0x2104);
  if(calibrationRunning) {
    gfx->drawCircle(233,245,82,GOLD);
    char p[16]; snprintf(p,sizeof(p),"%u%%",(unsigned)(100.0f*calibrationSamples/CALIBRATION_REQUIRED));
    centered(p,235,3,WHITE); centered("SAMPLING",274,1,GOLD);
  } else if(calibrationValid) { centered("CALIBRATED",226,2,GREEN); centered("Reference saved",257,1,MUTED); }
  else if(calibrationUnstable) { centered("NOT STABLE",226,2,RED); centered("Try again when still",257,1,MUTED); }
  else { centered("READY",226,2,WHITE); centered("Tap to start",257,1,MUTED); }
  centered("Calibration is a reference only,",355,1,MUTED); centered("not a riding safety system.",371,1,MUTED); footer();
}
static void renderPage() {
  if(currentPage==PAGE_NAV) drawNavigation(); else if(currentPage==PAGE_TELEMETRY) drawTelemetry(); else drawCalibration();
  // The panel only receives the completed raster frame; never expose the clear phase.
  if (gfx) gfx->flush();
}
static void setPage(Page p) { currentPage=p; renderPage(); }

static void startCalibration() {
  if(!motion.online) { calibrationUnstable=true; renderPage(); return; }
  calibrationRunning=true; calibrationValid=false; calibrationUnstable=false; calibrationSamples=0;
  sumAx=sumAy=sumAz=sumGx=sumGy=sumGz=0; lastCalibrationSampleMs=0; renderPage();
}
static void finishCalibration() {
  double n=calibrationSamples; float ax=sumAx/n, ay=sumAy/n, az=sumAz/n;
  float mag=sqrtf(ax*ax+ay*ay+az*az);
  if(mag<0.90f || mag>1.10f) { calibrationRunning=false; calibrationUnstable=true; renderPage(); return; }
  referenceAx=ax/mag; referenceAy=ay/mag; referenceAz=az/mag; gyroBiasZ=sumGz/n;
  prefs.begin("motonav",false);
  prefs.putFloat("gax",referenceAx); prefs.putFloat("gay",referenceAy); prefs.putFloat("gaz",referenceAz);
  prefs.putFloat("gbz",gyroBiasZ); prefs.putBool("calok",true); prefs.end();
  calibrationRunning=false; calibrationValid=true; calibrationUnstable=false; motion.filteredLeanDeg=0; renderPage();
}
static void collectCalibrationSample() {
  if(!calibrationRunning || millis()-lastCalibrationSampleMs<10) return;
  lastCalibrationSampleMs=millis();
  float amag=sqrtf(motion.ax*motion.ax+motion.ay*motion.ay+motion.az*motion.az);
  float gmag=sqrtf(motion.gx*motion.gx+motion.gy*motion.gy+motion.gz*motion.gz);
  if(!isfinite(amag)||!isfinite(gmag)||amag<0.90f||amag>1.10f||gmag>3.0f) {
    calibrationRunning=false; calibrationUnstable=true; calibrationSamples=0; renderPage(); return;
  }
  sumAx+=motion.ax; sumAy+=motion.ay; sumAz+=motion.az;
  sumGx+=motion.gx; sumGy+=motion.gy; sumGz+=motion.gz; calibrationSamples++;
  if(calibrationSamples>=CALIBRATION_REQUIRED) finishCalibration();
}
static void updateImu() {
  if(!motion.online || !imu.getDataReady()) return;
  IMUdata a,g; if(!imu.getAccelerometer(a.x,a.y,a.z)||!imu.getGyroscope(g.x,g.y,g.z)) return;
  motion.ax=a.x; motion.ay=a.y; motion.az=a.z; motion.gx=g.x; motion.gy=g.y; motion.gz=g.z;
  uint32_t now=millis(); float dt=lastImuMs?min(0.05f,(now-lastImuMs)/1000.0f):0.01f; lastImuMs=now;
  if(calibrationValid) {
    float base=atan2f(referenceAy,referenceAx), current=atan2f(motion.ay,motion.ax);
    float accelAngle=(current-base)*180.0f/PI;
    while(accelAngle>180) accelAngle-=360; while(accelAngle< -180) accelAngle+=360;
    float predicted=motion.filteredLeanDeg+(motion.gz-gyroBiasZ)*dt;
    motion.filteredLeanDeg=0.98f*predicted+0.02f*accelAngle;
  }
  collectCalibrationSample();
}
static void parsePacket(const String &packet) {
  JsonDocument doc; auto err=deserializeJson(doc,packet);
  if(err) { Serial.printf("BLE JSON error: %s\n",err.c_str()); return; }

  NavState incoming = navTarget;
  incoming.distanceM=doc["d"]|0; incoming.turnType=doc["t"]|0; incoming.remainingKm=doc["r"]|0.0f;
  incoming.speedKmh=doc["s"]|0; incoming.imperial=(doc["u"]|0)==1; incoming.speedLimitKmh=doc["l"]|-1; incoming.heading=doc["h"]|0.0f;
  incoming.routeCount=0; incoming.roadCount=0;
  for(JsonVariantConst v:doc["p"].as<JsonArrayConst>()) {
    if(incoming.routeCount>=10) break; JsonArrayConst xy=v.as<JsonArrayConst>(); if(xy.size()<2) continue;
    incoming.route[incoming.routeCount++]={(int16_t)constrain((int)(xy[0]|0),-165,165),(int16_t)constrain((int)(xy[1]|0),-140,50)};
  }
  for(JsonVariantConst v:doc["b"].as<JsonArrayConst>()) {
    if(incoming.roadCount>=10) break; JsonArrayConst xy=v.as<JsonArrayConst>(); if(xy.size()<4) continue;
    incoming.roads[incoming.roadCount++]={(int16_t)constrain((int)(xy[0]|0),-170,170),(int16_t)constrain((int)(xy[1]|0),-140,50),(int16_t)constrain((int)(xy[2]|0),-170,170),(int16_t)constrain((int)(xy[3]|0),-140,50)};
  }

  const uint32_t now = millis();
  incoming.received = true;
  incoming.lastPacketMs = now;
  navFrom = nav;
  navTarget = incoming;
  const uint32_t elapsed = lastPacketReceivedMs ? now - lastPacketReceivedMs : 250;
  navAnimationDurationMs = constrain(elapsed, (uint32_t)80, (uint32_t)1000);
  navAnimationStartMs = now;
  lastPacketReceivedMs = now;
  navAnimating = true;
}

static void updateNavAnimation() {
  if (!navAnimating) return;
  const uint32_t now = millis();
  float t = (float)(now - navAnimationStartMs) / (float)navAnimationDurationMs;
  if (t >= 1.0f) {
    nav = navTarget;
    navAnimating = false;
  } else {
    auto lerpFloat = [t](float a, float b) { return a + (b - a) * t; };
    auto lerpInt = [&lerpFloat](int a, int b) { return (int)lroundf(lerpFloat((float)a, (float)b)); };
    nav.distanceM = lerpInt(navFrom.distanceM, navTarget.distanceM);
    nav.speedKmh = lerpInt(navFrom.speedKmh, navTarget.speedKmh);
    nav.remainingKm = lerpFloat(navFrom.remainingKm, navTarget.remainingKm);
    nav.heading = lerpFloat(navFrom.heading, navTarget.heading);
    nav.turnType = (t < 0.65f) ? navFrom.turnType : navTarget.turnType;
    nav.speedLimitKmh = navTarget.speedLimitKmh;
    nav.imperial = navTarget.imperial;
    nav.received = navTarget.received;
    nav.lastPacketMs = navTarget.lastPacketMs;

    nav.routeCount = navTarget.routeCount;
    for (uint8_t i = 0; i < nav.routeCount; ++i) {
      if (i < navFrom.routeCount) {
        nav.route[i].x = (int16_t)lerpInt(navFrom.route[i].x, navTarget.route[i].x);
        nav.route[i].y = (int16_t)lerpInt(navFrom.route[i].y, navTarget.route[i].y);
      } else {
        nav.route[i] = navTarget.route[i];
      }
    }
    nav.roadCount = navTarget.roadCount;
    for (uint8_t i = 0; i < nav.roadCount; ++i) {
      if (i < navFrom.roadCount) {
        nav.roads[i].x1 = (int16_t)lerpInt(navFrom.roads[i].x1, navTarget.roads[i].x1);
        nav.roads[i].y1 = (int16_t)lerpInt(navFrom.roads[i].y1, navTarget.roads[i].y1);
        nav.roads[i].x2 = (int16_t)lerpInt(navFrom.roads[i].x2, navTarget.roads[i].x2);
        nav.roads[i].y2 = (int16_t)lerpInt(navFrom.roads[i].y2, navTarget.roads[i].y2);
      } else {
        nav.roads[i] = navTarget.roads[i];
      }
    }
  }
  if (currentPage == PAGE_NAV) renderPage();
}
static void notifyImu() {
  if (!bleConnected || navCharacteristic == nullptr || millis() - lastNotifyMs < 50) return;
  lastNotifyMs = millis();
  JsonDocument doc;
  doc["v"] = 2;
  doc["type"] = "imu";
  doc["online"] = motion.online;
  doc["calibrated"] = calibrationValid;
  doc["lean"] = motion.filteredLeanDeg;
  doc["ax"] = motion.ax; doc["ay"] = motion.ay; doc["az"] = motion.az;
  doc["gx"] = motion.gx; doc["gy"] = motion.gy; doc["gz"] = motion.gz;
  char payload[256];
  size_t length = serializeJson(doc, payload, sizeof(payload));
  if (length > 0 && length < sizeof(payload)) {
    navCharacteristic->setValue((uint8_t*)payload, length);
    navCharacteristic->notify();
  }
}
static void processPacket() {
  char localPacket[1024] = {0};
  portENTER_CRITICAL(&packetMux);
  if(packetPending) { memcpy(localPacket, pendingPacket, sizeof(localPacket)); pendingPacket[0] = '\0'; packetPending = false; }
  portEXIT_CRITICAL(&packetMux);
  if(localPacket[0]) parsePacket(String(localPacket));
}
static void handleTouch() {
  if(!touchIRQ || millis()-lastTouchMs<250) return; touchIRQ=false; lastTouchMs=millis();
  int16_t x[2]={0},y[2]={0}; if(touch.getPoint(x,y,1)==0) return;
  int px=constrain(x[0],0,465), py=constrain(y[0],0,465);
  if(py>405) { if(px<166)setPage(PAGE_NAV); else if(px<300)setPage(PAGE_TELEMETRY); else setPage(PAGE_CALIBRATION); return; }
  if(currentPage==PAGE_CALIBRATION && !calibrationRunning && py>160 && py<330) startCalibration();
}
static void initBluetooth() {
  BLEDevice::init(DEVICE_NAME); BLEDevice::setMTU(512); BLEServer *server=BLEDevice::createServer(); server->setCallbacks(new ServerCallbacks());
  BLEService *service=server->createService(SERVICE_UUID);
  navCharacteristic=service->createCharacteristic(CHARACTERISTIC_UUID,BLECharacteristic::PROPERTY_WRITE|BLECharacteristic::PROPERTY_WRITE_NR|BLECharacteristic::PROPERTY_READ|BLECharacteristic::PROPERTY_NOTIFY);
  navCharacteristic->setCallbacks(new CharacteristicCallbacks()); navCharacteristic->addDescriptor(new BLE2902()); service->start();
  BLEAdvertising *advertising=BLEDevice::getAdvertising(); advertising->addServiceUUID(SERVICE_UUID); advertising->setScanResponse(true); advertising->start();
}

void setup() {
  Serial.begin(115200); delay(150); Serial.println("\nGPXMotoNAV S3 boot");
  Wire.begin(IIC_SDA,IIC_SCL); pinMode(TP_RESET,OUTPUT); digitalWrite(TP_RESET,LOW); delay(30); digitalWrite(TP_RESET,HIGH); delay(80);
  framebufferActive = framebuffer->begin();
  if (framebufferActive) {
    gfx = framebuffer;
    Serial.printf("PSRAM framebuffer ready: %u bytes\n", (unsigned)(LCD_WIDTH * LCD_HEIGHT * 2));
  } else {
    display->begin();
    gfx = display;
    Serial.println("PSRAM framebuffer unavailable; direct-render fallback active");
  }
  display->setBrightness(180);
  gfx->fillScreen(BLACK); centered("GPX motoNAV",190,3,GOLD); centered("S3 INITIALISING",235,1,MUTED);

  touch.setPins(TP_RESET,TP_INT); bool touchOK=touch.begin(Wire,0x5A,IIC_SDA,IIC_SCL);
  if(touchOK) { touch.setMaxCoordinates(466,466); touch.setMirrorXY(true,true); attachInterrupt(TP_INT,[](){touchIRQ=true;},FALLING); Serial.println("Touch OK"); }
  else Serial.println("Touch not detected");

  motion.online=imu.begin(Wire,QMI8658_L_SLAVE_ADDRESS,IIC_SDA,IIC_SCL);
  if(motion.online) {
    imu.configAccelerometer(SensorQMI8658::ACC_RANGE_4G,SensorQMI8658::ACC_ODR_125Hz,SensorQMI8658::LPF_MODE_1);
    imu.configGyroscope(SensorQMI8658::GYR_RANGE_256DPS,SensorQMI8658::GYR_ODR_112_1Hz,SensorQMI8658::LPF_MODE_1);
    imu.enableAccelerometer(); imu.enableGyroscope(); Serial.println("QMI8658 OK");
  } else Serial.println("QMI8658 not detected");

  prefs.begin("motonav",true); calibrationValid=prefs.getBool("calok",false);
  if(calibrationValid) { referenceAx=prefs.getFloat("gax",0); referenceAy=prefs.getFloat("gay",0); referenceAz=prefs.getFloat("gaz",1); gyroBiasZ=prefs.getFloat("gbz",0); }
  prefs.end();
  initBluetooth(); Serial.println("BLE advertising as GPXMotoNAV-ESP32"); delay(500); renderPage();
}
void loop() {
  updateImu(); notifyImu(); processPacket(); handleTouch();
  if (currentPage == PAGE_NAV) {
    const bool waitingForPhone = !nav.received || millis() - nav.lastPacketMs > 5000;
    if (lastRenderedBleConnected != bleConnected || lastRenderedNavWaiting != waitingForPhone) {
      renderPage();
    }
  }
  if (currentPage == PAGE_NAV && navAnimating && millis() - lastNavFrameMs >= 33) {
    lastNavFrameMs = millis();
    updateNavAnimation();
  }
  if(currentPage==PAGE_TELEMETRY && millis()-lastDrawMs>250) { renderPage(); lastDrawMs=millis(); }
  if(currentPage==PAGE_CALIBRATION && calibrationRunning && millis()-lastDrawMs>250) { renderPage(); lastDrawMs=millis(); }
  delay(5);
}