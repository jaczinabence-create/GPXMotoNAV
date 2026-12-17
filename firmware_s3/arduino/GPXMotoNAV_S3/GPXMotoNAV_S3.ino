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
#include <WiFi.h>
#include <WebServer.h>
#include <Update.h>
#include <SD_MMC.h>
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

// Wi-Fi OTA is enabled on demand by an authenticated BLE-side command.
static constexpr char OTA_AP_SSID[] = "GPXMotoNAV-UPDATE";
static constexpr char OTA_AP_PASSWORD[] = "GPXnav-OTA-26";
WebServer otaServer(80);
bool otaServerStarted = false;
bool otaUploadOk = false, otaUploadFinished = false;
bool otaRestartPending = false;
uint32_t otaRestartAtMs = 0;

// Offline map upload is separate from firmware OTA and always stages to a
// temporary SD file before replacing the active map.
File mapUploadFile;
bool mapUploadOk = false, mapUploadFinished = false;
uint64_t mapUploadBytes = 0;
static constexpr uint64_t MAX_MAP_UPLOAD_BYTES = 4000000000ULL; // 4 GB decimal, FAT32-safe.

// Native USB CDC map-transfer protocol. The phone sends 16 KB CRC32-framed
// chunks and waits for an acknowledgement before sending the next chunk.
enum UsbMapState : uint8_t { USB_MAP_IDLE, USB_MAP_LENGTH, USB_MAP_PAYLOAD, USB_MAP_CRC };
UsbMapState usbMapState = USB_MAP_IDLE;
char usbMapCommand[48] = {0};
uint8_t usbMapCommandLength = 0;
uint8_t usbMapLengthBytes[2] = {0};
uint8_t usbMapLengthRead = 0;
uint8_t usbMapCrcBytes[4] = {0};
uint8_t usbMapCrcRead = 0;
uint16_t usbMapChunkLength = 0;
uint16_t usbMapChunkRead = 0;
uint8_t usbMapChunk[16384];
uint64_t usbMapExpectedBytes = 0;
bool usbMapReceiving = false;

enum Page : uint8_t { PAGE_NAV = 0, PAGE_TELEMETRY = 1, PAGE_CALIBRATION = 2 };
Page currentPage = PAGE_NAV;

struct Point2 { int16_t x, y; };
struct Segment2 { int16_t x1, y1, x2, y2; uint8_t style = 0; };
#include "hybrid_sd_map.h"
HybridSdRoadMap sdRoadMap;
uint32_t lastSdRoadQueryMs = 0;
uint32_t sdQueryStartedMs = 0;
struct NavState {
  int distanceM = 0, turnType = 0, speedKmh = 0, speedLimitKmh = -1;
  float remainingKm = 0, heading = 0;
  int32_t latitudeE7 = 0, longitudeE7 = 0;
  bool imperial = false, received = false;
  Point2 route[10]; uint8_t routeCount = 0;
  Segment2 roads[96]; uint8_t roadCount = 0;
  uint32_t lastPacketMs = 0;
} nav;
NavState navTarget;
NavState navFrom;
NavState navAssembly;
bool navAssemblyActive = false;
uint8_t navAssemblyChunkCount = 0;
uint8_t navAssemblyMask = 0;
uint32_t navAssemblyStartedMs = 0;
static constexpr uint8_t NAV_ROADS_PER_CHUNK = 30;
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
bool touchTracking = false;
int16_t touchStartX = 0, touchStartY = 0, touchLastX = 0, touchLastY = 0;
uint32_t lastTouchPollMs = 0;
portMUX_TYPE packetMux = portMUX_INITIALIZER_UNLOCKED;
static constexpr uint8_t PACKET_QUEUE_CAPACITY = 4;
uint8_t pendingPackets[PACKET_QUEUE_CAPACITY][512] = {{0}};
uint16_t pendingPacketLengths[PACKET_QUEUE_CAPACITY] = {0};
uint8_t pendingPacketHead = 0, pendingPacketTail = 0, pendingPacketCount = 0;
volatile bool bleConnected = false;
bool calibrationRunning = false, calibrationValid = false, calibrationUnstable = false;
uint16_t calibrationSamples = 0;
static constexpr uint16_t CALIBRATION_REQUIRED = 200;
double sumAx = 0, sumAy = 0, sumAz = 0, sumGx = 0, sumGy = 0, sumGz = 0;
float gyroBiasZ = 0, referenceAx = 0, referenceAy = 0, referenceAz = 1;
uint32_t lastImuMs = 0, lastDrawMs = 0, lastTouchMs = 0, lastCalibrationSampleMs = 0, lastNotifyMs = 0, calibrationStartedMs = 0;

class ServerCallbacks : public BLEServerCallbacks {
  void onConnect(BLEServer *) override { bleConnected = true; }
  void onDisconnect(BLEServer *) override { bleConnected = false; BLEDevice::startAdvertising(); }
};
class CharacteristicCallbacks : public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *characteristic) override {
    // ESP32 Arduino BLE returns Arduino String. Its explicit length preserves
    // embedded zero bytes, so the compact binary frame can be copied safely.
    String value = characteristic->getValue();
    if (value.length() == 0) return;
    portENTER_CRITICAL(&packetMux);
    if (pendingPacketCount < PACKET_QUEUE_CAPACITY) {
      size_t n = value.length();
      if (n > sizeof(pendingPackets[0])) n = sizeof(pendingPackets[0]);
      memcpy(pendingPackets[pendingPacketTail], (const uint8_t *)value.c_str(), n);
      pendingPacketLengths[pendingPacketTail] = (uint16_t)n;
      pendingPacketTail = (pendingPacketTail + 1) % PACKET_QUEUE_CAPACITY;
      pendingPacketCount++;
    } else {
      Serial.println("BLE packet queue full; dropping navigation frame");
    }
    portEXIT_CRITICAL(&packetMux);
  }
};

static void centered(const char *s, int16_t y, uint8_t size, uint16_t color) {
  gfx->setTextSize(size); gfx->setTextColor(color);
  int16_t x1, y1; uint16_t w, h;
  gfx->getTextBounds(s, 0, y, &x1, &y1, &w, &h);
  gfx->setCursor((LCD_WIDTH - (int16_t)w) / 2, y); gfx->print(s);
}

static uint8_t bootEase(float t) {
  t = constrain(t, 0.0f, 1.0f);
  const float eased = t * t * (3.0f - 2.0f * t);
  return (uint8_t)(eased * 255.0f);
}

// Standalone ESP32 version of the Android startup identity animation:
// left-to-right logo reveal, warm gold light bar, then the tagline.
static void playBootAnimation() {
  if (!gfx) return;
  const char *brandLeft = "GPX";
  const char *brandRight = "motoNAV";
  const char *tagline = "RIDE  •  EXPLORE  •  NAVIGATE";
  int16_t x1, y1; uint16_t leftW, leftH, rightW, rightH;
  gfx->setTextSize(3);
  gfx->getTextBounds(brandLeft, 0, 0, &x1, &y1, &leftW, &leftH);
  gfx->getTextBounds(brandRight, 0, 0, &x1, &y1, &rightW, &rightH);
  const int titleWidth = leftW + rightW + 8;
  const int titleX = (LCD_WIDTH - titleWidth) / 2;
  const int titleY = 192;
  const int totalFrames = 56;

  for (int frame = 0; frame <= totalFrames; ++frame) {
    const float t = (float)frame / totalFrames;
    const float reveal = t < 0.70f ? t / 0.70f : 1.0f;
    const int revealX = titleX + (int)(titleWidth * bootEase(reveal) / 255.0f);

    gfx->fillScreen(BLACK);
    gfx->setTextSize(3);
    gfx->setTextColor(GOLD);
    gfx->setCursor(titleX, titleY);
    gfx->print(brandLeft);
    gfx->setTextColor(WHITE);
    gfx->print(brandRight);

    if (revealX < LCD_WIDTH) {
      gfx->fillRect(revealX, titleY - 8, LCD_WIDTH - revealX, 48, BLACK);
    }

    const float light = constrain((t - 0.42f) / 0.24f, 0.0f, 1.0f);
    const uint8_t glow = bootEase(light);
    const uint16_t lineColor = (uint16_t)(
      (((uint16_t)(glow >> 3)) << 11) |
      (((uint16_t)((glow * 175 / 255) >> 2)) << 5) |
      ((uint16_t)(glow >> 3))
    );
    const int lineWidth = (int)(190.0f * bootEase(light) / 255.0f);
    if (lineWidth > 0) {
      const int lineX = (LCD_WIDTH - lineWidth) / 2;
      gfx->drawFastHLine(lineX, 254, lineWidth, lineColor);
      if (glow > 100) gfx->drawFastHLine(lineX, 253, lineWidth, lineColor);
    }

    const float taglineProgress = constrain((t - 0.62f) / 0.30f, 0.0f, 1.0f);
    const size_t visibleChars = (size_t)(strlen(tagline) * taglineProgress);
    gfx->setTextSize(1);
    gfx->setTextColor(MUTED);
    const int tagX = (LCD_WIDTH - (int)strlen(tagline) * 6) / 2;
    gfx->setCursor(tagX, 278);
    for (size_t i = 0; i < visibleChars; ++i) {
      if (tagline[i] == '•') gfx->setTextColor(GOLD);
      else if (tagline[i] != ' ') gfx->setTextColor((i % 2) ? GOLD : MUTED);
      gfx->write((uint8_t)tagline[i]);
    }
    gfx->flush();
    delay(50);
  }
  delay(350);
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
static void thickLine(int x1, int y1, int x2, int y2, uint16_t color, int thickness=3) {
  const float dx = x2 - x1, dy = y2 - y1;
  const float length = sqrtf(dx*dx + dy*dy);
  if (length < 0.5f) { gfx->fillCircle(x1, y1, thickness/2, color); return; }
  for (int i=0; i<thickness; i++) {
    const float shift = i - (thickness-1) * 0.5f;
    const int sx = (int)roundf((-dy / length) * shift);
    const int sy = (int)roundf((dx / length) * shift);
    gfx->drawLine(x1+sx,y1+sy,x2+sx,y2+sy,color);
  }
}
static void turnArrow(int type, int cx, int cy) {
  if (type == 3) {
    gfx->drawCircle(cx, cy, 28, GOLD); gfx->drawCircle(cx, cy, 22, GOLD);
    thickLine(cx-12,cy,cx+12,cy,GOLD,4); return;
  }
  if (type == 0) {
    thickLine(cx,cy+27,cx,cy-22,GOLD,4);
    thickLine(cx,cy-22,cx-13,cy-7,GOLD,4);
    thickLine(cx,cy-22,cx+13,cy-7,GOLD,4); return;
  }
  int d = type == 1 ? -1 : 1;
  thickLine(cx,cy+26,cx,cy-2,GOLD,4);
  thickLine(cx,cy-2,cx+d*22,cy-2,GOLD,4);
  thickLine(cx+d*22,cy-2,cx+d*10,cy-15,GOLD,4);
  thickLine(cx+d*22,cy-2,cx+d*10,cy+11,GOLD,4);
}
// Fixed navigation chrome is rendered once and kept as a PSRAM snapshot.
// Each frame restores this clean base, then draws only the moving map and values.
static void drawNavigationBase() {
  gfx->fillScreen(BLACK);
  // Navigation is intentionally chrome-free: reclaim the header strip.
  // The navigation map uses the entire 466x466 square framebuffer.
  // The physical AMOLED is round; its black corners naturally disappear into the bezel.
  // Keep the map background pure black and avoid an inset circular map window.

  // Compact, complete manoeuvre panels above the map.
  // Values are drawn directly over the black map; no opaque info cards.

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

  // Rider anchor sits lower to prioritize the road ahead.
  const int cx=233, cy=265;
  // Quiet Beeline-style road context: background streets stay thin and
  // subdued so the active route remains the unmistakable visual priority.
  // Phone-owned map context: Android selects and projects the connected
  // roads. The S3 only draws this compact screen-space geometry. A legacy
  // microSD map, if present, must not replace the live phone road selection.
  for (uint8_t i=0;i<nav.roadCount;i++) {
    const auto &s=nav.roads[i];
    const uint16_t roadColor = s.style >= 3 ? 0x6B4D :
                               s.style == 2 ? 0x4A69 :
                               s.style == 1 ? 0x3186 : 0x2104;
    // Background/local roads need to remain clearly visible on the 466px
    // AMOLED. Keep the route itself visually dominant at 12px.
    constexpr uint8_t roadWidth = 6;
    thickLine(cx+s.x1,cy+s.y1,cx+s.x2,cy+s.y2,roadColor,roadWidth);
  }
  // Beeline-inspired route: a single solid white stroke with rounded joins.
  // The phone keeps the rider at the origin, so this line starts beneath the marker.
  for (uint8_t i=1;i<nav.routeCount;i++) {
    const int x1=cx+nav.route[i-1].x, y1=cy+nav.route[i-1].y;
    const int x2=cx+nav.route[i].x, y2=cy+nav.route[i].y;
    thickLine(x1,y1,x2,y2,WHITE,12);
    gfx->fillCircle(x1,y1,6,WHITE);
    gfx->fillCircle(x2,y2,6,WHITE);
  }
  // A single forward-pointing rider chevron; remove the old combined circle/arrow.
  // Dark outer silhouette keeps the white marker readable over the route.
  gfx->fillTriangle(cx,cy-29,cx-17,cy+13,cx+17,cy+13,BLACK);
  gfx->fillTriangle(cx,cy-24,cx-11,cy+8,cx+11,cy+8,WHITE);

  // The data provider credit is shown in the app's map information instead
  // of occupying the bottom edge of this compact riding display.

  // Distance is self-explanatory; omit the redundant heading label.
  char d[18];
  const bool longDistance = nav.imperial ? nav.distanceM >= 1609 : nav.distanceM >= 1000;
  if(nav.imperial) {
    if(longDistance) snprintf(d,sizeof(d),"%.1f",nav.distanceM/1609.344f);
    else snprintf(d,sizeof(d),"%d",(int)round(nav.distanceM*3.28084f));
  } else {
    if(longDistance) snprintf(d,sizeof(d),"%.1f",nav.distanceM/1000.0f);
    else snprintf(d,sizeof(d),"%d",nav.distanceM);
  }
  int16_t dx,dy; uint16_t dw,dh;
  gfx->setTextSize(3); gfx->getTextBounds(d,0,0,&dx,&dy,&dw,&dh);
  gfx->setTextColor(WHITE); gfx->setCursor(80+(148-(int)dw)/2,84); gfx->print(d);
  const char *distanceUnit = nav.imperial ? (longDistance ? "mi" : "ft") : (longDistance ? "km" : "m");
  gfx->setTextSize(1); gfx->setTextColor(GOLD);
  gfx->getTextBounds(distanceUnit,0,0,&dx,&dy,&dw,&dh);
  gfx->setCursor(80+(148-(int)dw)/2,116); gfx->print(distanceUnit);

  turnArrow(nav.turnType,312,85);
  gfx->setTextSize(1); gfx->setTextColor(GOLD); gfx->setCursor(252,114);
  if(nav.imperial && nav.distanceM < 1609) gfx->printf("%d ft",(int)round(nav.distanceM*3.28084f));
  else if(nav.imperial) gfx->printf("%.1f mi",nav.distanceM/1609.344f);
  else if(nav.distanceM >= 1000) gfx->printf("%.1f km",nav.distanceM/1000.0f);
  else gfx->printf("%d m",nav.distanceM);

  char speedText[8]; snprintf(speedText,sizeof(speedText),"%d",nav.imperial?(int)round(nav.speedKmh*0.621371f):nav.speedKmh);
  gfx->setTextSize(4); gfx->setTextColor(WHITE);
  int16_t sx,sy; uint16_t sw,sh; gfx->getTextBounds(speedText,0,0,&sx,&sy,&sw,&sh);
  gfx->setCursor(48+(160-(int)sw)/2,369); gfx->print(speedText);
  gfx->setTextSize(1); gfx->setTextColor(GOLD);
  gfx->getTextBounds(nav.imperial?"mph":"km/h",0,0,&sx,&sy,&sw,&sh);
  gfx->setCursor(48+(160-(int)sw)/2,405); gfx->print(nav.imperial?"mph":"km/h");

  // UK-style speed-limit sign: white face, red border, large black number.
  gfx->fillCircle(338,392,27,0xF800);
  gfx->fillCircle(338,392,21,WHITE);
  gfx->setTextColor(BLACK); gfx->setTextSize(3);
  if(nav.speedLimitKmh<0) gfx->setCursor(325,382), gfx->print("--");
  else {
    char lim[8]; snprintf(lim,sizeof(lim),"%d",nav.imperial?(int)round(nav.speedLimitKmh*0.621371f):nav.speedLimitKmh);
    int16_t x1,y1; uint16_t w,h; gfx->getTextBounds(lim,0,0,&x1,&y1,&w,&h);
    gfx->setCursor(338-(int)w/2,382); gfx->print(lim);
  }

  gfx->fillCircle(420,22,4,bleConnected?GREEN:RED);
  const bool waitingForPhone = !nav.received || millis()-nav.lastPacketMs>5000;
  if(waitingForPhone) {
    gfx->setTextSize(1); gfx->setTextColor(MUTED);
    gfx->setCursor(164,318); gfx->print("WAITING FOR PHONE");
  }
  lastRenderedBleConnected = bleConnected;
  lastRenderedNavWaiting = waitingForPhone;
}
static void drawTelemetry() {
  gfx->fillScreen(BLACK);
  gfx->setTextColor(GOLD); gfx->setTextSize(2); centered("LEAN ANGLE",38,2,GOLD);
  char lean[20]; snprintf(lean,sizeof(lean),"%.1f",motion.filteredLeanDeg);
  centered(lean,190,7,GOLD);
  centered("DEGREES",285,1,MUTED);
  gfx->setTextColor(motion.online?GREEN:RED); gfx->setTextSize(1);
  centered(motion.online?(calibrationValid?"CALIBRATED":"NOT CALIBRATED"):"IMU NOT DETECTED",345,1,motion.online?GREEN:RED);
  const char *mapStatus = !sdRoadMap.cardOnline() ? "SD CARD NOT MOUNTED" :
      (sdRoadMap.mapValid() ? "UK OFFLINE MAP READY" : "UK MAP NOT FOUND / INVALID");
  centered(mapStatus,390,1,sdRoadMap.mapValid()?GREEN:(sdRoadMap.cardOnline()?RED:MUTED));
 }
static void drawCalibration() {
  gfx->fillScreen(BLACK);
  gfx->setTextColor(GOLD); gfx->setTextSize(2); centered("CALIBRATION",38,2,GOLD);
  centered("SENSOR REFERENCE",78,2,GOLD);
  centered("Keep the bike upright and still",112,1,MUTED); centered("on level ground.",130,1,MUTED);
  gfx->drawCircle(233,245,82,0x4208); gfx->drawCircle(233,245,76,0x2104);
  if(calibrationRunning) {
    gfx->drawCircle(233,245,82,GOLD);
    char p[16]; snprintf(p,sizeof(p),"%u%%",(unsigned)(100.0f*calibrationSamples/CALIBRATION_REQUIRED));
    centered(p,235,3,WHITE); centered("SAMPLING",274,1,GOLD);
  } else if(calibrationValid) { centered("CALIBRATED",226,2,GREEN); centered("Reference saved",257,1,MUTED); }
  else if(calibrationUnstable) { centered("NOT STABLE",226,2,RED); centered("Try again when still",257,1,MUTED); }
  else { centered("READY",226,2,WHITE); centered("Tap to start",257,1,MUTED); }
  centered("Calibration is a reference only,",355,1,MUTED); centered("not a riding safety system.",371,1,MUTED);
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
  calibrationStartedMs=millis();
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
  // Ignore occasional sensor noise/movement instead of aborting the whole calibration.
  // A wider tolerance is appropriate for a board resting on a normal tabletop.
  const bool sampleStable=isfinite(amag)&&isfinite(gmag)&&amag>=0.80f&&amag<=1.20f&&gmag<=8.0f;
  if(!sampleStable) {
    if(millis()-calibrationStartedMs>20000 && calibrationSamples<CALIBRATION_REQUIRED) {
      calibrationRunning=false; calibrationUnstable=true; renderPage();
    }
    return;
  }
  sumAx+=motion.ax; sumAy+=motion.ay; sumAz+=motion.az;
  sumGx+=motion.gx; sumGy+=motion.gy; sumGz+=motion.gz; calibrationSamples++;
  if(calibrationSamples>=CALIBRATION_REQUIRED) finishCalibration();
  else if(millis()-calibrationStartedMs>20000) {
    calibrationRunning=false; calibrationUnstable=true; renderPage();
  }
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
    incoming.route[incoming.routeCount++]={(int16_t)constrain((int)(xy[0]|0),-205,205),(int16_t)constrain((int)(xy[1]|0), -210,160)};
  }
  for(JsonVariantConst v:doc["b"].as<JsonArrayConst>()) {
    if(incoming.roadCount>=48) break; JsonArrayConst xy=v.as<JsonArrayConst>(); if(xy.size()<4) continue;
    incoming.roads[incoming.roadCount++]={(int16_t)constrain((int)(xy[0]|0),-205,205),(int16_t)constrain((int)(xy[1]|0), -210,160),(int16_t)constrain((int)(xy[2]|0),-205,205),(int16_t)constrain((int)(xy[3]|0), -210,160),0};
  }

  const uint32_t now = millis();
  if (p[4] == 3) {
    const uint8_t chunkIndex = p[26];
    const uint8_t chunkCount = p[27];
    if (chunkCount == 0 || chunkCount > 3 || chunkIndex >= chunkCount) return;
    if (!navAssemblyActive || chunkIndex == 0 ||
        now - navAssemblyStartedMs > 750 ||
        navAssemblyChunkCount != chunkCount) {
      navAssembly = incoming;
      navAssembly.roadCount = 0;
      navAssemblyActive = true;
      navAssemblyChunkCount = chunkCount;
      navAssemblyMask = 0;
      navAssemblyStartedMs = now;
    } else {
      // Keep the newest navigation values while retaining roads received
      // in earlier chunks of this same map frame.
      navAssembly.distanceM = incoming.distanceM;
      navAssembly.turnType = incoming.turnType;
      navAssembly.speedKmh = incoming.speedKmh;
      navAssembly.speedLimitKmh = incoming.speedLimitKmh;
      navAssembly.remainingKm = incoming.remainingKm;
      navAssembly.heading = incoming.heading;
      navAssembly.latitudeE7 = incoming.latitudeE7;
      navAssembly.longitudeE7 = incoming.longitudeE7;
      navAssembly.imperial = incoming.imperial;
      navAssembly.routeCount = incoming.routeCount;
      for (uint8_t i = 0; i < incoming.routeCount; ++i)
        navAssembly.route[i] = incoming.route[i];
    }
    const uint8_t roadOffset = chunkIndex * NAV_ROADS_PER_CHUNK;
    if (roadOffset + roadCount > 96) { navAssemblyActive = false; return; }
    for (uint8_t i = 0; i < roadCount; ++i)
      navAssembly.roads[roadOffset + i] = incoming.roads[i];
    navAssembly.roadCount = max(navAssembly.roadCount, (uint8_t)(roadOffset + roadCount));
    navAssemblyMask |= (uint8_t)(1U << chunkIndex);
    const uint8_t completeMask = (uint8_t)((1U << chunkCount) - 1U);
    if (navAssemblyMask != completeMask) return;
    incoming = navAssembly;
    navAssemblyActive = false;
  }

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
    nav.latitudeE7 = navTarget.latitudeE7;
    nav.longitudeE7 = navTarget.longitudeE7;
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
    // Road segments are re-selected and re-ordered by the phone on every
    // navigation update. Interpolating them by array index morphs unrelated
    // streets into each other, producing crossing/jumping lines. Apply the
    // latest road geometry as a coherent set; keep smooth interpolation for
    // the route and navigation values above.
    nav.roadCount = navTarget.roadCount;
    for (uint8_t i = 0; i < nav.roadCount; ++i) {
      nav.roads[i] = navTarget.roads[i];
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
static uint16_t readU16LE(const uint8_t *p) {
  return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}
static int16_t readI16LE(const uint8_t *p) {
  return (int16_t)readU16LE(p);
}
static int32_t readI32LE(const uint8_t *p) {
  return (int32_t)((uint32_t)p[0] | ((uint32_t)p[1] << 8) |
                   ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24));
}

// Version 1 remains supported for compatibility. Version 2 adds the
// authoritative phone GPS position used by the local microSD road layer.
static void parseBinaryPacket(const uint8_t *p, uint16_t length) {
  if (length < 18 || (p[4] < 1 || p[4] > 3)) return;
  const uint16_t headerSize = p[4] == 3 ? 28 : (p[4] == 2 ? 26 : 18);
  if (length < headerSize) return;
  const uint8_t routeCount = min((uint8_t)10, p[16]);
  const uint8_t roadCount = min((uint8_t)30, p[17]);
  const uint16_t expected = headerSize + routeCount * 4 + roadCount * 9;
  if (length < expected) return;

  NavState incoming = navTarget;
  incoming.distanceM = readU16LE(p + 5);
  incoming.turnType = min((uint8_t)3, p[7]);
  incoming.speedKmh = p[8];
  incoming.speedLimitKmh = readI16LE(p + 9);
  incoming.remainingKm = readU16LE(p + 11) / 10.0f;
  incoming.heading = readU16LE(p + 13);
  incoming.imperial = (p[15] & 1) != 0;
  if (p[4] >= 2) {
    incoming.latitudeE7 = readI32LE(p + 18);
    incoming.longitudeE7 = readI32LE(p + 22);
  }
  incoming.routeCount = routeCount;
  incoming.roadCount = roadCount;

  uint16_t offset = headerSize;
  for (uint8_t i = 0; i < routeCount; ++i) {
    incoming.route[i] = {
      (int16_t)constrain((int)readI16LE(p + offset), -205, 205),
      (int16_t)constrain((int)readI16LE(p + offset + 2), -210, 160)
    };
    offset += 4;
  }
  for (uint8_t i = 0; i < roadCount; ++i) {
    const uint8_t style = min((uint8_t)3, p[offset]);
    incoming.roads[i] = {
      (int16_t)constrain((int)readI16LE(p + offset + 1), -205, 205),
      (int16_t)constrain((int)readI16LE(p + offset + 3), -210, 160),
      (int16_t)constrain((int)readI16LE(p + offset + 5), -205, 205),
      (int16_t)constrain((int)readI16LE(p + offset + 7), -210, 160),
      style
    };
    offset += 9;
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

static int8_t base64Value(uint8_t c) {
  if (c >= 'A' && c <= 'Z') return c - 'A';
  if (c >= 'a' && c <= 'z') return c - 'a' + 26;
  if (c >= '0' && c <= '9') return c - '0' + 52;
  if (c == '+') return 62;
  if (c == '/') return 63;
  return -1;
}

static uint16_t decodeBase64(
  const uint8_t *input, uint16_t inputLength,
  uint8_t *output, uint16_t outputCapacity
) {
  uint32_t accumulator = 0;
  uint8_t bits = 0;
  uint16_t written = 0;
  for (uint16_t i = 0; i < inputLength; ++i) {
    if (input[i] == '=') break;
    const int8_t value = base64Value(input[i]);
    if (value < 0) return 0;
    accumulator = (accumulator << 6) | (uint8_t)value;
    bits += 6;
    if (bits >= 8) {
      bits -= 8;
      if (written >= outputCapacity) return 0;
      output[written++] = (uint8_t)(accumulator >> bits);
    }
  }
  return written;
}


static uint32_t gpmCrc32(const uint8_t *data, size_t length) {
  uint32_t crc = 0xFFFFFFFFUL;
  for (size_t i = 0; i < length; ++i) {
    crc ^= data[i];
    for (uint8_t bit = 0; bit < 8; ++bit)
      crc = (crc >> 1) ^ (0xEDB88320UL & (-(int32_t)(crc & 1)));
  }
  return ~crc;
}

static bool finalizeMapUpload() {
  if (mapUploadFile) { mapUploadFile.flush(); mapUploadFile.close(); }
  File check = SD_MMC.open("/GPXMotoNAV-UK.gpm.tmp", FILE_READ);
  uint8_t h[64] = {0};
  bool valid = mapUploadOk && check && mapUploadBytes >= 64 &&
               check.size() == mapUploadBytes &&
               check.read(h, sizeof(h)) == sizeof(h) &&
               memcmp(h, "GPMUKMAP", 8) == 0 &&
               h[8] == 1 && h[9] == 0 && h[10] == 64 && h[11] == 0;
  if (valid) {
    auto u16 = [](const uint8_t *p) -> uint16_t {
      return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
    };
    auto u32 = [](const uint8_t *p) -> uint32_t {
      return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
             ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
    };
    float bounds[4];
    memcpy(bounds, h + 12, sizeof(bounds));
    const uint64_t cells = (uint64_t)u16(h + 30) * u16(h + 32);
    const uint64_t refsOffset = u32(h + 42);
    const uint64_t recordsOffset = u32(h + 46);
    const uint64_t expectedRefs = 64ULL + cells * 8ULL;
    const uint64_t expectedRecords = refsOffset + (uint64_t)u32(h + 38) * 4ULL;
    const uint64_t expectedSize = recordsOffset + (uint64_t)u32(h + 34) * 20ULL;
    valid = u16(h + 28) == 10 && cells > 0 && cells <= 2000000ULL &&
            isfinite(bounds[0]) && isfinite(bounds[1]) &&
            isfinite(bounds[2]) && isfinite(bounds[3]) &&
            bounds[0] < bounds[1] && bounds[2] < bounds[3] &&
            refsOffset == expectedRefs && recordsOffset == expectedRecords &&
            expectedSize == mapUploadBytes;
  }
  if (check) check.close();
  if (valid) {
    SD_MMC.remove("/GPXMotoNAV-UK.gpm.bak");
    const bool hadOld = SD_MMC.exists("/GPXMotoNAV-UK.gpm");
    if (!hadOld || SD_MMC.rename("/GPXMotoNAV-UK.gpm", "/GPXMotoNAV-UK.gpm.bak")) {
      if (SD_MMC.rename("/GPXMotoNAV-UK.gpm.tmp", "/GPXMotoNAV-UK.gpm")) {
        SD_MMC.remove("/GPXMotoNAV-UK.gpm.bak");
        mapUploadFinished = true;
      } else if (hadOld) {
        SD_MMC.rename("/GPXMotoNAV-UK.gpm.bak", "/GPXMotoNAV-UK.gpm");
      }
    }
  }
  if (!mapUploadFinished) {
    SD_MMC.remove("/GPXMotoNAV-UK.gpm.tmp");
    mapUploadOk = false;
  }
  return mapUploadFinished;
}

static void resetUsbMapTransfer(bool removeTemp) {
  if (mapUploadFile) mapUploadFile.close();
  if (removeTemp) SD_MMC.remove("/GPXMotoNAV-UK.gpm.tmp");
  usbMapReceiving = false;
  usbMapState = USB_MAP_IDLE;
  usbMapCommandLength = 0;
  usbMapLengthRead = usbMapCrcRead = 0;
  usbMapChunkLength = usbMapChunkRead = 0;
}

static void handleUsbMapTransfer() {
  while (Serial.available() > 0) {
    if (!usbMapReceiving) {
      const char c = (char)Serial.read();
      if (c == '\n' || c == '\r') {
        usbMapCommand[usbMapCommandLength] = 0;
        if (strncmp(usbMapCommand, "GPM_BEGIN:", 10) == 0) {
          const uint64_t requested = strtoull(usbMapCommand + 10, nullptr, 10);
          const uint64_t freeBytes = SD_MMC.totalBytes() > SD_MMC.usedBytes()
              ? SD_MMC.totalBytes() - SD_MMC.usedBytes() : 0;
          mapUploadBytes = 0;
          mapUploadFinished = false;
          mapUploadOk = SD_MMC.cardType() != CARD_NONE &&
                        requested >= 64 && requested <= MAX_MAP_UPLOAD_BYTES &&
                        freeBytes >= requested + 1024ULL * 1024ULL;
          if (mapUploadOk) {
            SD_MMC.remove("/GPXMotoNAV-UK.gpm.tmp");
            mapUploadFile = SD_MMC.open("/GPXMotoNAV-UK.gpm.tmp", FILE_WRITE);
            mapUploadOk = (bool)mapUploadFile;
          }
          if (mapUploadOk) {
            usbMapExpectedBytes = requested;
            usbMapReceiving = true;
            usbMapState = USB_MAP_LENGTH;
            Serial.println("GPM_READY");
          } else {
            Serial.println("GPM_ERROR:SD card, free space, or map size check failed");
          }
        } else if (strcmp(usbMapCommand, "GPM_CANCEL") == 0) {
          resetUsbMapTransfer(true);
          Serial.println("GPM_CANCELLED");
        }
        usbMapCommandLength = 0;
      } else if (usbMapCommandLength < sizeof(usbMapCommand) - 1) {
        usbMapCommand[usbMapCommandLength++] = c;
      } else {
        usbMapCommandLength = 0;
      }
      continue;
    }

    if (usbMapState == USB_MAP_LENGTH) {
      while (Serial.available() && usbMapLengthRead < 2)
        usbMapLengthBytes[usbMapLengthRead++] = (uint8_t)Serial.read();
      if (usbMapLengthRead < 2) return;
      usbMapChunkLength = (uint16_t)usbMapLengthBytes[0] |
                          ((uint16_t)usbMapLengthBytes[1] << 8);
      usbMapLengthRead = 0;
      if (usbMapChunkLength == 0) {
        const bool sizeMatches = mapUploadBytes == usbMapExpectedBytes;
        const bool success = sizeMatches && finalizeMapUpload();
        usbMapReceiving = false;
        usbMapState = USB_MAP_IDLE;
        Serial.println(success ? "GPM_DONE" : "GPM_ERROR:map validation failed");
        if (success) { otaRestartPending = true; otaRestartAtMs = millis(); }
        else SD_MMC.remove("/GPXMotoNAV-UK.gpm.tmp");
        return;
      }
      if (usbMapChunkLength > sizeof(usbMapChunk) ||
          mapUploadBytes + usbMapChunkLength > usbMapExpectedBytes) {
        resetUsbMapTransfer(true);
        Serial.println("GPM_ERROR:invalid chunk length");
        return;
      }
      usbMapChunkRead = 0;
      usbMapState = USB_MAP_PAYLOAD;
    }

    if (usbMapState == USB_MAP_PAYLOAD) {
      while (Serial.available() && usbMapChunkRead < usbMapChunkLength)
        usbMapChunk[usbMapChunkRead++] = (uint8_t)Serial.read();
      if (usbMapChunkRead < usbMapChunkLength) return;
      usbMapCrcRead = 0;
      usbMapState = USB_MAP_CRC;
    }

    if (usbMapState == USB_MAP_CRC) {
      while (Serial.available() && usbMapCrcRead < 4)
        usbMapCrcBytes[usbMapCrcRead++] = (uint8_t)Serial.read();
      if (usbMapCrcRead < 4) return;
      const uint32_t receivedCrc = (uint32_t)usbMapCrcBytes[0] |
          ((uint32_t)usbMapCrcBytes[1] << 8) |
          ((uint32_t)usbMapCrcBytes[2] << 16) |
          ((uint32_t)usbMapCrcBytes[3] << 24);
      if (receivedCrc != gpmCrc32(usbMapChunk, usbMapChunkLength) ||
          mapUploadFile.write(usbMapChunk, usbMapChunkLength) != usbMapChunkLength) {
        resetUsbMapTransfer(true);
        mapUploadOk = false;
        Serial.println("GPM_ERROR:chunk CRC or SD write failed");
        return;
      }
      mapUploadBytes += usbMapChunkLength;
      Serial.printf("GPM_ACK:%llu\n", (unsigned long long)mapUploadBytes);
      usbMapCrcRead = 0;
      usbMapChunkLength = usbMapChunkRead = 0;
      usbMapState = USB_MAP_LENGTH;
    }
  }
}

static void startOtaAccessPoint() {
  if (otaServerStarted) return;
  WiFi.mode(WIFI_AP);
  if (!WiFi.softAP(OTA_AP_SSID, OTA_AP_PASSWORD)) {
    Serial.println("OTA access point failed to start");
    return;
  }

  otaServer.on("/", HTTP_GET, []() {
    otaServer.send(200, "text/plain", "GPXMotoNAV OTA READY");
  });
  otaServer.on("/update", HTTP_POST,
    []() {
      const bool success = otaUploadOk && otaUploadFinished;
      otaServer.sendHeader("Connection", "close");
      otaServer.send(success ? 200 : 500, "text/plain",
                     success ? "Firmware accepted. Device restarting."
                             : "Firmware update failed.");
      if (success) {
        otaRestartPending = true;
        otaRestartAtMs = millis();
      }
    },
    []() {
      HTTPUpload &upload = otaServer.upload();
      if (upload.status == UPLOAD_FILE_START) {
        otaUploadOk = Update.begin(UPDATE_SIZE_UNKNOWN);
        otaUploadFinished = false;
        Serial.printf("OTA upload started: %s\n", upload.filename.c_str());
        if (!otaUploadOk) Serial.printf("OTA begin failed: %s\n", Update.errorString());
      } else if (upload.status == UPLOAD_FILE_WRITE) {
        if (otaUploadOk && Update.write(upload.buf, upload.currentSize) != upload.currentSize) {
          otaUploadOk = false;
          Update.abort();
          Serial.printf("OTA write failed: %s\n", Update.errorString());
        }
      } else if (upload.status == UPLOAD_FILE_END) {
        if (otaUploadOk) otaUploadOk = Update.end(true);
        otaUploadFinished = otaUploadOk;
        Serial.printf("OTA upload finished: %u bytes, success=%s\n",
                      upload.totalSize, otaUploadFinished ? "yes" : "no");
        if (!otaUploadFinished) Serial.printf("OTA end failed: %s\n", Update.errorString());
      } else if (upload.status == UPLOAD_FILE_ABORTED) {
        Update.abort();
        otaUploadOk = false;
        otaUploadFinished = false;
        Serial.println("OTA upload aborted");
      }
    }
  );
  otaServer.on("/map-upload", HTTP_POST,
    []() {
      const bool success = mapUploadOk && mapUploadFinished;
      otaServer.sendHeader("Connection", "close");
      otaServer.send(success ? 200 : 400, "text/plain",
                     success ? "Map installed. Device restarting."
                             : "Map upload or validation failed.");
      if (success) {
        otaRestartPending = true;
        otaRestartAtMs = millis();
      }
    },
    []() {
      HTTPUpload &upload = otaServer.upload();
      if (upload.status == UPLOAD_FILE_START) {
        otaServer.client().setTimeout(4UL * 60UL * 60UL * 1000UL);
        if (mapUploadFile) mapUploadFile.close();
        SD_MMC.remove("/GPXMotoNAV-UK.gpm.tmp");
        mapUploadBytes = 0;
        mapUploadFinished = false;
        mapUploadOk = SD_MMC.cardType() != CARD_NONE;
        if (mapUploadOk) {
          mapUploadFile = SD_MMC.open("/GPXMotoNAV-UK.gpm.tmp", FILE_WRITE);
          mapUploadOk = (bool)mapUploadFile;
        }
      } else if (upload.status == UPLOAD_FILE_WRITE) {
        if (mapUploadOk) {
          if (mapUploadBytes + upload.currentSize > MAX_MAP_UPLOAD_BYTES ||
              mapUploadFile.write(upload.buf, upload.currentSize) != upload.currentSize) {
            mapUploadOk = false;
            mapUploadFile.close();
            SD_MMC.remove("/GPXMotoNAV-UK.gpm.tmp");
          } else {
            mapUploadBytes += upload.currentSize;
          }
        }
      } else if (upload.status == UPLOAD_FILE_END) {
        mapUploadFinished = finalizeMapUpload();
      } else if (upload.status == UPLOAD_FILE_ABORTED) {
        if (mapUploadFile) mapUploadFile.close();
        SD_MMC.remove("/GPXMotoNAV-UK.gpm.tmp");
        mapUploadOk = false;
        mapUploadFinished = false;
      }
    }
  );
  otaServer.begin();
  otaServerStarted = true;
  Serial.printf("OTA ready. Connect to %s, then POST firmware to http://%s/update\n",
                OTA_AP_SSID, WiFi.softAPIP().toString().c_str());
}

static void processPacket() {
  uint8_t localPacket[513] = {0};
  uint16_t localLength = 0;
  portENTER_CRITICAL(&packetMux);
  if (pendingPacketCount > 0) {
    localLength = pendingPacketLengths[pendingPacketHead];
    memcpy(localPacket, pendingPackets[pendingPacketHead], localLength);
    pendingPacketLengths[pendingPacketHead] = 0;
    pendingPacketHead = (pendingPacketHead + 1) % PACKET_QUEUE_CAPACITY;
    pendingPacketCount--;
  }
  portEXIT_CRITICAL(&packetMux);
  if (localLength == 0) return;

  // The Android app requests OTA mode over the existing BLE characteristic.
  if (localLength == 9 && memcmp(localPacket, "OTA_START", 9) == 0) {
    startOtaAccessPoint();
    return;
  }

  // Binary frames arrive as an ASCII Base64 envelope so Arduino String never
  // truncates the embedded zero bytes in the compact payload.
  if (localPacket[0] == '!') {
    uint8_t decoded[512] = {0};
    const uint16_t decodedLength = decodeBase64(
      localPacket + 1, localLength - 1, decoded, sizeof(decoded)
    );
    if (decodedLength >= 5 && decoded[0] == 0x47 &&
        decoded[1] == 0x50 && decoded[2] == 0x58 &&
        decoded[3] == 0x4E) {
      parseBinaryPacket(decoded, decodedLength);
    }
  } else if (localLength >= 5 && localPacket[0] == 0x47 &&
             localPacket[1] == 0x50 && localPacket[2] == 0x58 &&
             localPacket[3] == 0x4E) {
    parseBinaryPacket(localPacket, localLength);
  } else {
    localPacket[localLength] = 0;
    parsePacket(String((const char *)localPacket));
  }
}
static void handleTouch() {
  const uint32_t now=millis();
  int16_t x[2]={0},y[2]={0};
  if(touchIRQ && !touchTracking && now-lastTouchMs>250) {
    touchIRQ=false;
    if(touch.getPoint(x,y,1)>0) {
      touchTracking=true; touchStartX=touchLastX=constrain(x[0],0,465);
      touchStartY=touchLastY=constrain(y[0],0,465); lastTouchPollMs=now;
    }
  }
  if(!touchTracking || now-lastTouchPollMs<20) return;
  lastTouchPollMs=now;
  if(touch.getPoint(x,y,1)>0) {
    touchLastX=constrain(x[0],0,465); touchLastY=constrain(y[0],0,465);
    return;
  }
  touchTracking=false; lastTouchMs=now;
  int dx=touchLastX-touchStartX, dy=touchLastY-touchStartY;
  if(abs(dx)>65 && abs(dx)>abs(dy)*1.3f) {
    if(dx<0 && currentPage==PAGE_NAV) setPage(PAGE_TELEMETRY);
    else if(dx>0 && currentPage==PAGE_TELEMETRY) setPage(PAGE_NAV);
    else if(dx<0 && currentPage==PAGE_TELEMETRY) setPage(PAGE_CALIBRATION);
    else if(dx>0 && currentPage==PAGE_CALIBRATION) setPage(PAGE_TELEMETRY);
    return;
  }
  int px=touchLastX, py=touchLastY;
  if(currentPage==PAGE_CALIBRATION && py>160 && py<330 && !calibrationRunning) { startCalibration(); return; }
  if(py>405) { if(px<166)setPage(PAGE_NAV); else if(px<300)setPage(PAGE_TELEMETRY); else setPage(PAGE_CALIBRATION); }
}

static void initBluetooth() {
  BLEDevice::init(DEVICE_NAME); BLEDevice::setMTU(512); BLEServer *server=BLEDevice::createServer(); server->setCallbacks(new ServerCallbacks());
  BLEService *service=server->createService(SERVICE_UUID);
  navCharacteristic=service->createCharacteristic(CHARACTERISTIC_UUID,BLECharacteristic::PROPERTY_WRITE|BLECharacteristic::PROPERTY_WRITE_NR|BLECharacteristic::PROPERTY_READ|BLECharacteristic::PROPERTY_NOTIFY);
  navCharacteristic->setCallbacks(new CharacteristicCallbacks()); navCharacteristic->addDescriptor(new BLE2902()); service->start();
  BLEAdvertising *advertising=BLEDevice::getAdvertising(); advertising->addServiceUUID(SERVICE_UUID); advertising->setScanResponse(true); advertising->start();
}

void setup() {
  Serial.setRxBufferSize(32768);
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
  sdRoadMap.begin(SDMMC_CLK, SDMMC_CMD, SDMMC_DATA);
  initBluetooth(); Serial.println("BLE advertising as GPXMotoNAV-ESP32"); delay(250);
  playBootAnimation();
  renderPage();
}
void loop() {
  handleUsbMapTransfer();
  updateImu(); notifyImu(); processPacket(); handleTouch();
  // Start a new SD lookup only when the previous one has finished. Road
  // records are then evaluated in tiny batches across successive loop passes,
  // keeping BLE, IMU and the 30 FPS turn animation responsive.
  if (sdRoadMap.mapValid() && navTarget.received && !sdRoadMap.queryBusy() &&
      millis() - lastSdRoadQueryMs >= 1500) {
    lastSdRoadQueryMs = millis();
    const bool changedImmediately = sdRoadMap.query(
        navTarget.latitudeE7, navTarget.longitudeE7,
        navTarget.heading, navTarget.route, navTarget.routeCount);
    if (changedImmediately && !sdRoadMap.queryBusy() && currentPage == PAGE_NAV)
      renderPage();
    if (sdRoadMap.queryBusy()) sdQueryStartedMs = millis();
  }
  if (sdRoadMap.queryBusy()) {
    const bool roadsChanged = sdRoadMap.processQueryStep(2);
    if (!sdRoadMap.queryBusy()) {
      const uint32_t elapsed = millis() - sdQueryStartedMs;
      if (elapsed > 100) {
        Serial.printf("SD map query completed in %lu ms (%u roads)\\n",
                      (unsigned long)elapsed, sdRoadMap.roadCount());
      }
    }
    if (roadsChanged && currentPage == PAGE_NAV) renderPage();
  }
  if (otaServerStarted) otaServer.handleClient();
  if (otaRestartPending && millis() - otaRestartAtMs > 1500) ESP.restart();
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