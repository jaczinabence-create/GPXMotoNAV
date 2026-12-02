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
bool needsRedraw = true;

int stepDistMeters = 0;
int turnType = 0; // 0=Egyenesen, 1=Balra, 2=Jobbra, 3=Cél
float remKm = 0.0;
int etaMin = 0;
int speedKmh = 0;

int routePts[16][2];
int routePtsCount = 0;

// --- SZÍNEK (RGB565) ---
#define BG_COLOR     0x0000 // Koromfekete
#define RING_COLOR   0x2104 // Sötétszürke keret
#define ACCENT_COLOR 0xFD20 // Narancssárga
#define ROUTE_COLOR  0x07F3 // Mentazöld útvonal
#define TEXT_COLOR   0xFFFF // Fehér
#define MUTED_COLOR  0x8410 // Szürke

class MyServerCallbacks: public BLEServerCallbacks {
  void onConnect(BLEServer* pServer) {
    deviceConnected = true;
    needsRedraw = true;
  }
  void onDisconnect(BLEServer* pServer) {
    deviceConnected = false;
    routePtsCount = 0;
    needsRedraw = true;
    BLEDevice::startAdvertising();
  }
};

class MyCallbacks: public BLECharacteristicCallbacks {
  void onWrite(BLECharacteristic *pCharacteristic) {
    String rxValue = pCharacteristic->getValue().c_str();
    if (rxValue.length() > 0) {
      StaticJsonDocument<512> doc;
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
            if (routePtsCount < 16 && pt.size() >= 2
