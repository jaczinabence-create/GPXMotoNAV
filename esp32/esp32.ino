#include <Arduino_GFX_Library.h>
#include <BLEDevice.h>
#include <BLEServer.h>
#include <BLEUtils.h>
#include <BLE2902.h>
#include <ArduinoJson.h>

// --- KIJELZŐ LÁBKIOSZTÁS (ST77916 QSPI) ---
#define TFT_CS   5
#define TFT_SCK  14
#define TFT_D0   15
#define TFT_D1   2
#define TFT_D2   4
#define TFT_D3   16
#define TFT_RST  17
#define TFT_BL   21

Arduino_DataBus *bus = new Arduino_ESP32QSPI(TFT_CS, TFT_SCK, TFT_D0, TFT_D1, TFT_D2, TFT_D3);
Arduino_GFX *gfx = new Arduino_ST77916(
  bus, TFT_RST, 0, true, 360, 360,
  0, 0, 0, 0, st77916_150_init_operations, sizeof(st77916_150_init_operations)
);

// WROOM-barát, 2 sávos off-screen vászon (360x99 px = csak ~71 KB RAM -> 0 villogás!)
#define STRIP_H 99
Arduino_Canvas *stripCanvas = nullptr;

// --- BLE UUID-K ---
#define SERVICE_UUID        "4fafc201-1fb5-459e-8fcc-c5c9c331914b"
#define CHARACTERISTIC_UUID "beb5483e-36e1-4688-b7f5-ea07361b26a8"

bool deviceConnected = false;
bool needsHeaderFooterRedraw = true;
bool wasConnected = false;

int stepDistMeters = 0;
int turnType = 0;
float remKm = 0.0;
int speedKmh = 0;
int speedLimitKmh = -1;
bool imperialUnits = false;
float targetHeading = 0.0;
float currentHeading = 0.0;

// Célpontok a telefontól + interpolált aktuális koordináták
float curPts[14][2];
float tgtPts[14][2];
int routePtsCount = 0;

float curBg[12][4];
float tgtBg[12][4];
int bgRoadsCount = 0;

unsigned long lastPacketMs = 0;
unsigned long lastFrameMs = 0;

// --- SZÍNEK (RGB565) ---
#define BG_COLOR       0x0000 // Koromfekete
#define RING_COLOR     0x2104 // Sötétszürke elválasztó
#define ROAD_OUTLINE   0x9492 // Világos acélszürke dupla kontúrvonal a környező utakhoz
#define ACCENT_COLOR   0xFD20 // Narancssárga
#define ROUTE_COLOR    0x07F3 // Mentazöld fő útvonal
#define ROUTE_BORDER   0x03E9 // Sötétzöld szegély
#define TEXT_COLOR     0xFFFF // Fehér
#define MUTED_COLOR    0x9CD3 // Világosszürke
#define SILVER_LIGHT   0xEF7D // Ezüst
#define SILVER_DARK    0x8410 // Sötét ezüst
#define GOLD_COLOR     0xFEA0 // Aranyszín

class MyServerCallbacks: public BLEServerCallbacks {
  void onConnect(BLEServer* pServer) {
    deviceConnected = true;
    needsHeaderFooterRedraw = true;
  }
  void onDisconnect(BLEServer* pServer) {
    deviceConnected = false;
    routePtsCount = 0;
    bgRoadsCount = 0;
    needsHeaderFooterRedraw = true;
    BLEDevice::startAdvertising();
  }
};

class MyCallbacks: public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *pCharacteristic) {
    String rxValue = pCharacteristic->getValue().c_str();
    if (rxValue.length() > 0) {
      StaticJsonDocument<1024> doc;
      DeserializationError error = deserializeJson(doc, rxValue);
      if (!error) {
        int oldDist = stepDistMeters;
        int oldTurn = turnType;
        float oldRem = remKm;
        int oldSpeed = speedKmh;
        bool oldUnits = imperialUnits;
        int oldLimit = speedLimitKmh;

        if (doc.containsKey("d")) stepDistMeters = doc["d"];
        if (doc.containsKey("t")) turnType = doc["t"];
        if (doc.containsKey("r")) remKm = doc["r"];
        if (doc.containsKey("s")) speedKmh = doc["s"];
        if (doc.containsKey("u")) imperialUnits = (doc["u"] == 1);
        if (doc.containsKey("l")) speedLimitKmh = doc["l"];
        if (doc.containsKey("h")) targetHeading = doc["h"];

        lastPacketMs = millis();

        if (oldDist != stepDistMeters || oldTurn != turnType ||
            abs(oldRem - remKm) > 0.05 || oldSpeed != speedKmh || oldUnits != imperialUnits || oldLimit != speedLimitKmh) {
          needsHeaderFooterRedraw = true;
        }

        if (doc.containsKey("p")) {
          JsonArray pts = doc["p"].as<JsonArray>();
          int newCount = 0;
          for (JsonArray pt : pts) {
            if (newCount < 14 && pt.size() >= 2) {
              tgtPts[newCount][0] = (float)pt[0];
              tgtPts[newCount][1] = (float)pt[1];
              if (newCount >= routePtsCount) {
                curPts[newCount][0] = tgtPts[newCount][0];
                curPts[newCount][1] = tgtPts[newCount][1];
              }
              newCount++;
            }
          }
          routePtsCount = newCount;
        }

        if (doc.containsKey("b")) {
          JsonArray bg = doc["b"].as<JsonArray>();
          int newBgCount = 0;
          for (JsonArray seg : bg) {
            if (newBgCount < 12 && seg.size() >= 4) {
              for (int k = 0; k < 4; k++) {
                tgtBg[newBgCount][k] = (float)seg[k];
                if (newBgCount >= bgRoadsCount) {
                  curBg[newBgCount][k] = tgtBg[newBgCount][k];
                }
              }
              newBgCount++;
            }
          }
          bgRoadsCount = newBgCount;
        }
      }
    }
  }
};

void drawGpxMotoNavLogo() {
  gfx->fillScreen(BG_COLOR);
  gfx->drawCircle(180, 180, 178, GOLD_COLOR);
  gfx->drawCircle(180, 180, 177, GOLD_COLOR);

  int ox = 68;
  int oy = 115;

  gfx->fillTriangle(ox + 18, oy, ox + 75, oy, ox + 12, oy + 12, SILVER_LIGHT);
  gfx->fillTriangle(ox + 75, oy, ox + 69, oy + 12, ox + 12, oy + 12, SILVER_LIGHT);
  gfx->fillTriangle(ox + 12, oy + 12, ox + 26, oy + 12, ox + 4, oy + 54, SILVER_DARK);
  gfx->fillTriangle(ox + 26, oy + 12, ox + 18, oy + 54, ox + 4, oy + 54, SILVER_DARK);
  gfx->fillTriangle(ox + 4, oy + 54, ox + 63, oy + 54, ox + 10, oy + 42, SILVER_LIGHT);
  gfx->fillTriangle(ox + 63, oy + 54, ox + 69, oy + 42, ox + 10, oy + 42, SILVER_LIGHT);
  gfx->fillRect(ox + 40, oy + 26, 28, 10, SILVER_LIGHT);
  gfx->fillRect(ox + 54, oy + 26, 13, 24, SILVER_DARK);

  int px = ox + 82;
  gfx->fillTriangle(px + 14, oy, px + 28, oy, px + 2, oy + 54, SILVER_LIGHT);
  gfx->fillTriangle(px + 28, oy, px + 16, oy + 54, px + 2, oy + 54, SILVER_LIGHT);
  gfx->fillRect(px + 16, oy, 46, 12, SILVER_LIGHT);
  gfx->fillRect(px + 50, oy, 14, 32, SILVER_DARK);
  gfx->fillRect(px + 12, oy + 22, 48, 11, SILVER_LIGHT);

  int xx = ox + 152;
  gfx->fillTriangle(xx + 8, oy, xx + 24, oy, xx + 58, oy + 54, SILVER_LIGHT);
  gfx->fillTriangle(xx + 24, oy, xx + 72, oy + 54, xx + 58, oy + 54, SILVER_LIGHT);
  gfx->fillTriangle(xx + 84, oy - 4, xx + 52, oy + 24, xx + 64, oy + 26, SILVER_LIGHT);
  gfx->fillTriangle(xx + 52, oy + 24, xx + 2, oy + 54, xx + 36, oy + 32, SILVER_DARK);
  gfx->fillTriangle(xx + 64, oy + 26, xx + 36, oy + 32, xx + 2, oy + 54, SILVER_LIGHT);

  gfx->setTextColor(GOLD_COLOR);
  gfx->setTextSize(3);
  gfx->setCursor(116, 186);
  gfx->print("motoNAV");

  gfx->setTextColor(MUTED_COLOR);
  gfx->setTextSize(2);
  gfx->setCursor(82, 232);
  gfx->print("Varakozas...");
}

void drawTurnArrow(int cx, int cy, int type) {
  gfx->fillRect(cx - 4, cy - 8, 8, 24, ACCENT_COLOR);
  if (type == 1) {
    gfx->fillRect(cx - 22, cy - 12, 26, 7, ACCENT_COLOR);
    gfx->fillTriangle(cx - 30, cy - 8, cx - 19, cy - 19, cx - 19, cy + 3, ACCENT_COLOR);
  } else if (type == 2) {
    gfx->fillRect(cx - 4, cy - 12, 26, 7, ACCENT_COLOR);
    gfx->fillTriangle(cx + 30, cy - 8, cx + 19, cy - 19, cx + 19, cy + 3, ACCENT_COLOR);
  } else if (type == 3) {
    gfx->fillCircle(cx, cy - 10, 12, ROUTE_COLOR);
    gfx->fillCircle(cx, cy - 10, 5, BG_COLOR);
  } else {
    gfx->fillRect(cx - 4, cy - 20, 8, 14, ACCENT_COLOR);
    gfx->fillTriangle(cx, cy - 29, cx - 11, cy - 16, cx + 11, cy - 16, ACCENT_COLOR);
  }
}

void drawHeaderAndFooter() {
  gfx->fillRect(60, 18, 240, 68, BG_COLOR);
  drawTurnArrow(125, 56, turnType);

  String distText;
  if (imperialUnits) {
    float feet = stepDistMeters * 3.28084f;
    distText = feet >= 528.0f
      ? String(feet / 5280.0f, 1) + "mi"
      : String((int)round(feet)) + "ft";
  } else {
    distText = (stepDistMeters >= 1000)
      ? String(stepDistMeters / 1000.0f, 1) + "km"
      : String(stepDistMeters) + "m";
  }

  gfx->setTextColor(TEXT_COLOR);
  gfx->setTextSize(4);
  gfx->setCursor(168, 42);
  gfx->print(distText);
  gfx->drawFastHLine(40, 88, 280, RING_COLOR);

  gfx->drawFastHLine(55, 288, 250, RING_COLOR);
  gfx->fillRect(60, 296, 240, 34, BG_COLOR);

  float displaySpeed = imperialUnits ? speedKmh * 0.621371f : speedKmh;
  float displayRemaining = imperialUnits ? remKm * 0.621371f : remKm;
  String footerText = String((int)round(displaySpeed)) +
      (imperialUnits ? " mph | " : " km/h | ") +
      String(displayRemaining, 1) + (imperialUnits ? " mi" : " km");
  int16_t x1, y1;
  uint16_t w, h;
  gfx->setTextSize(2);
  gfx->getTextBounds(footerText, 0, 0, &x1, &y1, &w, &h);
  gfx->setTextColor(MUTED_COLOR);
  gfx->setCursor((360 - w) / 2, 304);
  gfx->print(footerText);

  gfx->drawCircle(180, 180, 178, GOLD_COLOR);
  gfx->drawCircle(180, 180, 177, GOLD_COLOR);
}

void drawSpeedLimitBadge() {
  int shown = speedLimitKmh < 0 ? -1 :
    (imperialUnits ? (int)round(speedLimitKmh * 0.621371f) : speedLimitKmh);
  gfx->fillCircle(307, 116, 25, 0xE8E8);
  gfx->drawCircle(307, 116, 25, 0xF800);
  gfx->drawCircle(307, 116, 23, 0xF800);
  gfx->setTextColor(0x0000);
  gfx->setTextSize(shown >= 100 ? 2 : 3);
  String value = shown < 0 ? "-" : String(shown);
  int16_t x1, y1;
  uint16_t w, h;
  gfx->getTextBounds(value, 0, 0, &x1, &y1, &w, &h);
  gfx->setCursor(307 - (int)w / 2, 116 - (int)h / 2);
  gfx->print(value);
}

void drawDoubleContourCanvas(Arduino_GFX *c, int x1, int y1, int x2, int y2, int halfWidth, uint16_t color) {
  float dx = (float)(x2 - x1);
  float dy = (float)(y2 - y1);
  float len = sqrt(dx * dx + dy * dy);
  if (len < 1.0f) return;

  int nx = (int)round((-dy / len) * halfWidth);
  int ny = (int)round((dx / len) * halfWidth);

  c->drawLine(x1 + nx, y1 + ny, x2 + nx, y2 + ny, color);
  c->drawLine(x1 - nx, y1 - ny, x2 - nx, y2 - ny, color);
}

void drawThickRouteCanvas(Arduino_GFX *c, int x1, int y1, int x2, int y2, int radius, uint16_t color) {
  for (int ox = -radius; ox <= radius; ox++) {
    for (int oy = -radius; oy <= radius; oy++) {
      if (ox * ox + oy * oy <= radius * radius) {
        c->drawLine(x1 + ox, y1 + oy, x2 + ox, y2 + oy, color);
      }
    }
  }
  c->fillCircle(x1, y1, radius, color);
  c->fillCircle(x2, y2, radius, color);
}

// Egy 360x99-es vízszintes sáv kirajzolása és villogásmentes kitolása QSPI-n
void renderMapStrip(int stripIndex) {
  int stripTopY = 89 + stripIndex * STRIP_H; // strip 0: Y=89..187, strip 1: Y=188..286
  int mapCx = 180;
  int mapCyLocal = 231 - stripTopY; // Motor pozíciója a sáv koordinátarendszerében

  stripCanvas->fillScreen(BG_COLOR);

  // A) Környező utak: vékony dupla kontúrvonalak (útszegélyek)
  for (int i = 0; i < bgRoadsCount; i++) {
    int bx1 = mapCx + (int)round(curBg[i][0]);
    int by1 = mapCyLocal + (int)round(curBg[i][1]);
    int bx2 = mapCx + (int)round(curBg[i][2]);
    int by2 = mapCyLocal + (int)round(curBg[i][3]);
    drawDoubleContourCanvas(stripCanvas, bx1, by1, bx2, by2, 5, ROAD_OUTLINE);
  }

  // B) Aktív útvonal: vastag mentazöld vonal sötétzöld kerettel
  if (routePtsCount >= 2) {
    for (int i = 0; i < routePtsCount - 1; i++) {
      drawThickRouteCanvas(stripCanvas,
        mapCx + (int)round(curPts[i][0]), mapCyLocal + (int)round(curPts[i][1]),
        mapCx + (int)round(curPts[i + 1][0]), mapCyLocal + (int)round(curPts[i + 1][1]),
        6, ROUTE_BORDER);
    }
    for (int i = 0; i < routePtsCount - 1; i++) {
      drawThickRouteCanvas(stripCanvas,
        mapCx + (int)round(curPts[i][0]), mapCyLocal + (int)round(curPts[i][1]),
        mapCx + (int)round(curPts[i + 1][0]), mapCyLocal + (int)round(curPts[i + 1][1]),
        4, ROUTE_COLOR);
    }
  } else {
    drawThickRouteCanvas(stripCanvas, mapCx, mapCyLocal, mapCx, mapCyLocal - 95, 4, ROUTE_COLOR);
  }

  // C) Motor nyíl (a 2. sávban van, Y=231 körül)
  stripCanvas->fillTriangle(mapCx, mapCyLocal - 14, mapCx - 12, mapCyLocal + 11, mapCx + 12, mapCyLocal + 11, BG_COLOR);
  stripCanvas->fillTriangle(mapCx, mapCyLocal - 11, mapCx - 9, mapCyLocal + 8, mapCx + 9, mapCyLocal + 8, ACCENT_COLOR);

  // D) Külső arany gyűrű ívei ebben a sávban
  stripCanvas->drawCircle(180, 180 - stripTopY, 178, GOLD_COLOR);
  stripCanvas->drawCircle(180, 180 - stripTopY, 177, GOLD_COLOR);

  // Az egész sáv kitolása egyetlen QSPI DMA transzferrel a kijelzőre!
  gfx->draw16bitRGBBitmap(0, stripTopY, stripCanvas->getFramebuffer(), 360, STRIP_H);
}

void update30FpsPhysics(float dtSec) {
  // 1. Mozgás-extrapoláció a sebesség (km/h) alapján két GPS csomag között -> valódi 30 FPS-es előrehaladás!
  if (speedKmh > 2 && (millis() - lastPacketMs) < 1200) {
    // 210m = 140px -> 1 m = 0.666 px
    float pxPerSec = (speedKmh / 3.6f) * (140.0f / 210.0f);
    float dyStep = pxPerSec * dtSec;

    for (int i = 0; i < routePtsCount; i++) {
      tgtPts[i][1] += dyStep;
      curPts[i][1] += dyStep * 0.6f;
    }
    for (int i = 0; i < bgRoadsCount; i++) {
      tgtBg[i][1] += dyStep;
      tgtBg[i][3] += dyStep;
      curBg[i][1] += dyStep * 0.6f;
      curBg[i][3] += dyStep * 0.6f;
    }
  }

  // 2. Sima rugós közelítés a telefon által küldött pontos koordinátákhoz
  for (int i = 0; i < routePtsCount; i++) {
    curPts[i][0] += (tgtPts[i][0] - curPts[i][0]) * 0.25f;
    curPts[i][1] += (tgtPts[i][1] - curPts[i][1]) * 0.25f;
  }
  for (int i = 0; i < bgRoadsCount; i++) {
    for (int k = 0; k < 4; k++) {
      curBg[i][k] += (tgtBg[i][k] - curBg[i][k]) * 0.25f;
    }
  }
}

void setup() {
  Serial.begin(115200);
  pinMode(TFT_BL, OUTPUT);
  digitalWrite(TFT_BL, HIGH);

  gfx->begin(40000000); // 40 MHz QSPI a villámgyors 30 FPS-hez
  gfx->invertDisplay(false);
  gfx->fillScreen(BG_COLOR);

  // 360x99-es sávpuffer (elfér a WROOM belső SRAM-jában!)
  stripCanvas = new Arduino_Canvas(360, STRIP_H, gfx);
  stripCanvas->begin(GFX_SKIP_OUTPUT_BEGIN);

  BLEDevice::init("GPXMotoNAV-ESP32");
  BLEDevice::setMTU(512);
  BLEServer *pServer = BLEDevice::createServer();
  pServer->setCallbacks(new MyServerCallbacks());

  BLEService *pService = pServer->createService(SERVICE_UUID);
  BLECharacteristic *pCharacteristic = pService->createCharacteristic(
    CHARACTERISTIC_UUID,
    BLECharacteristic::PROPERTY_READ |
    BLECharacteristic::PROPERTY_WRITE |
    BLECharacteristic::PROPERTY_WRITE_NR
  );

  pCharacteristic->setCallbacks(new MyCallbacks());
  pCharacteristic->addDescriptor(new BLE2902());
  pService->start();

  BLEAdvertising *pAdvertising = BLEDevice::getAdvertising();
  pAdvertising->addServiceUUID(SERVICE_UUID);
  BLEDevice::startAdvertising();

  drawGpxMotoNavLogo();
}

void loop() {
  if (!deviceConnected) {
    if (wasConnected || needsHeaderFooterRedraw) {
      drawGpxMotoNavLogo();
      wasConnected = false;
      needsHeaderFooterRedraw = false;
    }
    delay(50);
    return;
  }

  if (!wasConnected) {
    gfx->fillScreen(BG_COLOR);
    wasConnected = true;
    needsHeaderFooterRedraw = true;
  }

  if (needsHeaderFooterRedraw) {
    drawHeaderAndFooter();
    needsHeaderFooterRedraw = false;
  }

  // 30 FPS (33 ms / képkocka) folyamatos mozgás és villogásmentes sávrajzolás
  unsigned long now = millis();
  if (now - lastFrameMs >= 33) {
    float dt = (now - lastFrameMs) / 1000.0f;
    lastFrameMs = now;

    update30FpsPhysics(dt);
    renderMapStrip(0);
    renderMapStrip(1);
    drawSpeedLimitBadge();
  }
}
