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

// Javított ST77916 inicializálás az 1.53"-es 360x360 kerek kijelzőhöz
Arduino_DataBus *bus = new Arduino_ESP32QSPI(TFT_CS, TFT_SCK, TFT_D0, TFT_D1, TFT_D2, TFT_D3);
Arduino_GFX *gfx = new Arduino_ST77916(
  bus, TFT_RST, 0 /* rotation */, true /* IPS */, 360 /* width */, 360 /* height */,
  0, 0, 0, 0, st77916_153_init_operations, sizeof(st77916_153_init_operations)
);

// --- BLE UUID-K ---
#define SERVICE_UUID        "4fafc201-1fb5-459e-8fcc-c5c9c331914b"
#define CHARACTERISTIC_UUID "beb5483e-36e1-4688-b7f5-ea07361b26a8"

bool deviceConnected = false;
bool needsRedraw = true;

float turnAngle = 0.0;
int distanceMeters = 0;
int speedKmh = 0;
String statusMsg = "Varakozas a telefonra...";

#define BG_COLOR     0x0000
#define ACCENT_COLOR 0xFD20
#define ROUTE_COLOR  0x07F3
#define TEXT_COLOR   0xFFFF

class MyServerCallbacks: public BLEServerCallbacks {
  void onConnect(BLEServer* pServer) {
    deviceConnected = true;
    statusMsg = "Csatlakozva!";
    needsRedraw = true;
  }
  void onDisconnect(BLEServer* pServer) {
    deviceConnected = false;
    statusMsg = "Kapcsolat megszakadt";
    needsRedraw = true;
    BLEDevice::startAdvertising();
  }
};

class MyCallbacks: public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *pCharacteristic) {
    String rxValue = pCharacteristic->getValue().c_str();
    if (rxValue.length() > 0) {
      StaticJsonDocument<256> doc;
      DeserializationError error = deserializeJson(doc, rxValue);
      if (!error) {
        if (doc.containsKey("angle")) turnAngle = doc["angle"];
        else if (doc.containsKey("bearing")) turnAngle = doc["bearing"];

        if (doc.containsKey("dist")) distanceMeters = doc["dist"];
        else if (doc.containsKey("distance")) distanceMeters = doc["distance"];

        if (doc.containsKey("speed")) speedKmh = doc["speed"];
        needsRedraw = true;
      }
    }
  }
};

void drawNavigationUI() {
  gfx->fillScreen(BG_COLOR);
  gfx->drawCircle(180, 180, 178, ACCENT_COLOR);

  if (!deviceConnected) {
    gfx->setTextColor(ACCENT_COLOR);
    gfx->setTextSize(3);
    gfx->setCursor(70, 140);
    gfx->print("GPXMotoNAV");

    gfx->setTextColor(TEXT_COLOR);
    gfx->setTextSize(2);
    gfx->setCursor(45, 195);
    gfx->print(statusMsg);
    return;
  }

  int cx = 180;
  int cy = 220;
  int straightLen = 70;
  int turnLen = 85;

  gfx->fillRect(cx - 5, cy, 10, straightLen, ROUTE_COLOR);
  gfx->fillCircle(cx, cy, 7, ROUTE_COLOR);

  float rad = (turnAngle - 90.0) * PI / 180.0;
  int ex = cx + cos(rad) * turnLen;
  int ey = cy + sin(rad) * turnLen;

  for (int offset = -4; offset <= 4; offset++) {
    gfx->drawLine(cx + offset, cy, ex + offset, ey, ROUTE_COLOR);
    gfx->drawLine(cx, cy + offset, ex, ey + offset, ROUTE_COLOR);
  }
  gfx->fillCircle(ex, ey, 8, ACCENT_COLOR);

  gfx->setTextColor(TEXT_COLOR);
  gfx->setTextSize(4);
  String distText = (distanceMeters >= 1000) 
    ? String(distanceMeters / 1000.0, 1) + " km" 
    : String(distanceMeters) + " m";
  
  int16_t x1, y1;
  uint16_t w, h;
  gfx->getTextBounds(distText, 0, 0, &x1, &y1, &w, &h);
  gfx->setCursor((360 - w) / 2, 55);
  gfx->print(distText);

  gfx->setTextColor(ACCENT_COLOR);
  gfx->setTextSize(3);
  String spdText = String(speedKmh) + " km/h";
  gfx->getTextBounds(spdText, 0, 0, &x1, &y1, &w, &h);
  gfx->setCursor((360 - w) / 2, 305);
  gfx->print(spdText);
}

void setup() {
  Serial.begin(115200);
  pinMode(TFT_BL, OUTPUT);
  digitalWrite(TFT_BL, HIGH);

  // Stabil 20 MHz QSPI órajel Dupont kábelezéshez
  gfx->begin(20000000);
  gfx->fillScreen(BG_COLOR);

  BLEDevice::init("GPXMotoNAV-ESP32");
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
