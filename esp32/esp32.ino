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

// --- BLE UUID-K ---
#define SERVICE_UUID        "4fafc201-1fb5-459e-8fcc-c5c9c331914b"
#define CHARACTERISTIC_UUID "beb5483e-36e1-4688-b7f5-ea07361b26a8"

bool deviceConnected = false;
bool needsFullClear = true;
bool needsRedraw = true;

int stepDistMeters = 0;
int turnType = 0; // 0=Egyenesen, 1=Balra, 2=Jobbra, 3=Cél
float remKm = 0.0;
int etaMin = 0;
int speedKmh = 0;

// Aktív útvonal pontjai
int routePts[18][2];
int routePtsCount = 0;

// Környező utak szakaszai [x1, y1, x2, y2]
int bgRoads[16][4];
int bgRoadsCount = 0;

// --- SZÍNEK (RGB565) ---
#define BG_COLOR       0x0000 // Koromfekete
#define RING_COLOR     0x2104 // Sötétszürke elválasztó
#define ROAD_OUTLINE   0x6B4D // Környező utak dupla kontúrvonala (acél-szürke)
#define ACCENT_COLOR   0xFD20 // Narancssárga (nyíl + motor)
#define ROUTE_COLOR    0x07F3 // Mentazöld fő útvonal
#define ROUTE_BORDER   0x03E9 // Sötétebb zöld szegély az aktív úthoz
#define TEXT_COLOR     0xFFFF // Fehér
#define MUTED_COLOR    0x9CD3 // Világosszürke
#define SILVER_LIGHT   0xEF7D // Világos ezüst
#define SILVER_DARK    0x8410 // Sötét ezüst árnyék
#define GOLD_COLOR     0xFEA0 // Aranyszín

class MyServerCallbacks: public BLEServerCallbacks {
  void onConnect(BLEServer* pServer) {
    deviceConnected = true;
    needsFullClear = true;
    needsRedraw = true;
  }
  void onDisconnect(BLEServer* pServer) {
    deviceConnected = false;
    routePtsCount = 0;
    bgRoadsCount = 0;
    needsFullClear = true;
    needsRedraw = true;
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
        if (doc.containsKey("d"))     stepDistMeters = doc["d"];
        if (doc.containsKey("t"))     turnType = doc["t"];
        if (doc.containsKey("rem"))   remKm = doc["rem"];
        if (doc.containsKey("eta"))   etaMin = doc["eta"];
        if (doc.containsKey("speed")) speedKmh = doc["speed"];

        if (doc.containsKey("pts")) {
          JsonArray pts = doc["pts"].as<JsonArray>();
          routePtsCount = 0;
          for (JsonArray pt : pts) {
            if (routePtsCount < 18 && pt.size() >= 2) {
              routePts[routePtsCount][0] = pt[0];
              routePts[routePtsCount][1] = pt[1];
              routePtsCount++;
            }
          }
        }

        if (doc.containsKey("bg")) {
          JsonArray bg = doc["bg"].as<JsonArray>();
          bgRoadsCount = 0;
          for (JsonArray seg : bg) {
            if (bgRoadsCount < 16 && seg.size() >= 4) {
              bgRoads[bgRoadsCount][0] = seg[0];
              bgRoads[bgRoadsCount][1] = seg[1];
              bgRoads[bgRoadsCount][2] = seg[2];
              bgRoads[bgRoadsCount][3] = seg[3];
              bgRoadsCount++;
            }
          }
        }
        needsRedraw = true;
      }
    }
  }
};

void drawGpxMotoNavLogo() {
  int ox = 68;
  int oy = 115;

  // 'G' betű
  gfx->fillTriangle(ox + 18, oy, ox + 75, oy, ox + 12, oy + 12, SILVER_LIGHT);
  gfx->fillTriangle(ox + 75, oy, ox + 69, oy + 12, ox + 12, oy + 12, SILVER_LIGHT);
  gfx->fillTriangle(ox + 12, oy + 12, ox + 26, oy + 12, ox + 4, oy + 54, SILVER_DARK);
  gfx->fillTriangle(ox + 26, oy + 12, ox + 18, oy + 54, ox + 4, oy + 54, SILVER_DARK);
  gfx->fillTriangle(ox + 4, oy + 54, ox + 63, oy + 54, ox + 10, oy + 42, SILVER_LIGHT);
  gfx->fillTriangle(ox + 63, oy + 54, ox + 69, oy + 42, ox + 10, oy + 42, SILVER_LIGHT);
  gfx->fillRect(ox + 40, oy + 26, 28, 10, SILVER_LIGHT);
  gfx->fillRect(ox + 54, oy + 26, 13, 24, SILVER_DARK);

  // 'P' betű
  int px = ox + 82;
  gfx->fillTriangle(px + 14, oy, px + 28, oy, px + 2, oy + 54, SILVER_LIGHT);
  gfx->fillTriangle(px + 28, oy, px + 16, oy + 54, px + 2, oy + 54, SILVER_LIGHT);
  gfx->fillRect(px + 16, oy, 46, 12, SILVER_LIGHT);
  gfx->fillRect(px + 50, oy, 14, 32, SILVER_DARK);
  gfx->fillRect(px + 12, oy + 22, 48, 11, SILVER_LIGHT);

  // 'X' betű + villám-kanyar szárny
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
  if (type == 1) { // Balra
    gfx->fillRect(cx - 22, cy - 12, 26, 7, ACCENT_COLOR);
    gfx->fillTriangle(cx - 30, cy - 8, cx - 19, cy - 19, cx - 19, cy + 3, ACCENT_COLOR);
  } else if (type == 2) { // Jobbra
    gfx->fillRect(cx - 4, cy - 12, 26, 7, ACCENT_COLOR);
    gfx->fillTriangle(cx + 30, cy - 8, cx + 19, cy - 19, cx + 19, cy + 3, ACCENT_COLOR);
  } else if (type == 3) { // Cél
    gfx->fillCircle(cx, cy - 10, 12, ROUTE_COLOR);
    gfx->fillCircle(cx, cy - 10, 5, BG_COLOR);
  } else { // Egyenesen
    gfx->fillRect(cx - 4, cy - 20, 8, 14, ACCENT_COLOR);
    gfx->fillTriangle(cx, cy - 29, cx - 11, cy - 16, cx + 11, cy - 16, ACCENT_COLOR);
  }
}

// Környező út rajzolása: két vékony kontúrvonallal (párhuzamos útszegélyek)
void drawDoubleContourRoad(int x1, int y1, int x2, int y2, int halfWidth, uint16_t color) {
  float dx = (float)(x2 - x1);
  float dy = (float)(y2 - y1);
  float len = sqrt(dx * dx + dy * dy);
  if (len < 1.0) return;

  // Merőleges egységvektor az út két széléhez
  int nx = (int)round((-dy / len) * halfWidth);
  int ny = (int)round((dx / len) * halfWidth);

  gfx->drawLine(x1 + nx, y1 + ny, x2 + nx, y2 + ny, color);
  gfx->drawLine(x1 - nx, y1 - ny, x2 - nx, y2 - ny, color);
}

// Vastag, lekerekített fő útvonal rajzolása
void drawThickRouteSegment(int x1, int y1, int x2, int y2, int radius, uint16_t color) {
  for (int ox = -radius; ox <= radius; ox++) {
    for (int oy = -radius; oy <= radius; oy++) {
      if (ox * ox + oy * oy <= radius * radius) {
        gfx->drawLine(x1 + ox, y1 + oy, x2 + ox, y2 + oy, color);
      }
    }
  }
  gfx->fillCircle(x1, y1, radius, color);
  gfx->fillCircle(x2, y2, radius, color);
}

void drawNavigationUI() {
  if (needsFullClear) {
    gfx->fillScreen(BG_COLOR);
    needsFullClear = false;
  }

  if (!deviceConnected) {
    gfx->drawCircle(180, 180, 178, GOLD_COLOR);
    drawGpxMotoNavLogo();
    return;
  }

  // --- 1. TELJES KÉPERNYŐS KÖZÉPSŐ TÉRKÉPMEZŐ (Y: 88 .. 288) ---
  int mapTop = 88;
  int mapBottom = 288;
  gfx->fillRect(0, mapTop, 360, mapBottom - mapTop, BG_COLOR);

  int mapCx = 180;
  int mapCy = 232; // Motor pozíciója alulról kb. 1/3-nál, hogy előre messzire lásson

  // A) Környező utak: vékony dupla kontúrvonalak (útszegélyek)
  for (int i = 0; i < bgRoadsCount; i++) {
    int bx1 = mapCx + bgRoads[i][0];
    int by1 = mapCy + bgRoads[i][1];
    int bx2 = mapCx + bgRoads[i][2];
    int by2 = mapCy + bgRoads[i][3];
    drawDoubleContourRoad(bx1, by1, bx2, by2, 5, ROAD_OUTLINE);
  }

  // B) Aktív útvonal: vastag mentazöld vonal (alatta sötétzöld keret a kontrasztért)
  if (routePtsCount >= 2) {
    for (int i = 0; i < routePtsCount - 1; i++) {
      int x1 = mapCx + routePts[i][0];
      int y1 = mapCy + routePts[i][1];
      int x2 = mapCx + routePts[i + 1][0];
      int y2 = mapCy + routePts[i + 1][1];
      drawThickRouteSegment(x1, y1, x2, y2, 6, ROUTE_BORDER);
    }
    for (int i = 0; i < routePtsCount - 1; i++) {
      int x1 = mapCx + routePts[i][0];
      int y1 = mapCy + routePts[i][1];
      int x2 = mapCx + routePts[i + 1][0];
      int y2 = mapCy + routePts[i + 1][1];
      drawThickRouteSegment(x1, y1, x2, y2, 4, ROUTE_COLOR);
    }
  } else {
    drawThickRouteSegment(mapCx, mapCy, mapCx, mapCy - 95, 4, ROUTE_COLOR);
  }

  // C) Motor pozíció-ikon (kontrasztos fekete keret + narancs nyíl)
  gfx->fillTriangle(mapCx, mapCy - 14, mapCx - 12, mapCy + 11, mapCx + 12, mapCy + 11, BG_COLOR);
  gfx->fillTriangle(mapCx, mapCy - 11, mapCx - 9, mapCy + 8, mapCx + 9, mapCy + 8, ACCENT_COLOR);

  // --- 2. FELSŐ LEVEGŐS MANŐVER SÁV (lecsippentve: Y: 0 .. 88) ---
  gfx->fillRect(0, 0, 360, mapTop, BG_COLOR);
  drawTurnArrow(125, 56, turnType);

  String distText = (stepDistMeters >= 1000)
    ? String(stepDistMeters / 1000.0, 1) + "km"
    : String(stepDistMeters) + "m";

  gfx->setTextColor(TEXT_COLOR);
  gfx->setTextSize(4);
  gfx->setCursor(168, 42);
  gfx->print(distText);
  gfx->drawFastHLine(40, mapTop, 280, RING_COLOR);

  // --- 3. ALSÓ KOMPAKT ADATSÁV (lecsippentve: Y: 288 .. 360) ---
  gfx->fillRect(0, mapBottom, 360, 360 - mapBottom, BG_COLOR);
  gfx->drawFastHLine(55, mapBottom, 250, RING_COLOR);

  String footerText = String(speedKmh) + " km/h | " + String(remKm, 1) + " km";
  int16_t x1, y1;
  uint16_t w, h;
  gfx->setTextSize(2);
  gfx->getTextBounds(footerText, 0, 0, &x1, &y1, &w, &h);
  gfx->setTextColor(MUTED_COLOR);
  gfx->setCursor((360 - w) / 2, 304);
  gfx->print(footerText);

  // Külső kerek arany keret
  gfx->drawCircle(180, 180, 178, GOLD_COLOR);
  gfx->drawCircle(180, 180, 177, GOLD_COLOR);
}

void setup() {
  Serial.begin(115200);
  pinMode(TFT_BL, OUTPUT);
  digitalWrite(TFT_BL, HIGH);

  gfx->begin(20000000);
  gfx->invertDisplay(false); // Koromfekete háttér!
  gfx->fillScreen(BG_COLOR);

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

  drawNavigationUI();
}

void loop() {
  if (needsRedraw) {
    drawNavigationUI();
    needsRedraw = false;
  }
  delay(20);
}
