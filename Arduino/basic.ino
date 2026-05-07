#include <WiFiS3.h>           
#include <ArduinoHttpClient.h>

// ===== Wi-Fi =====
const char* WIFI_SSID = "WIFI_SSID";
const char* WIFI_PASS = " ";

// ===== Cloud Functions / Cloud Run (ingestSensorData) =====
// เปลี่ยน HOST/PATH ให้ตรงกับของจริง
const char* HOST = "ingestsensordata-5njwfaybjq-as.a.run.app";
const int   PORT = 443;
const char* PATH = "/";    // ถ้า deploy ไว้ที่ root

WiFiSSLClient ssl;
HttpClient http(ssl, HOST, PORT);

// ===== Pin Mapping =====
const int PIN_TEMP      = A0; // Thermistor
const int PIN_RAINFALL  = A1; // Rain analog (raw)
const int PIN_TURBIDITY = A2; // Turbidity
const int PIN_TDS       = A3; // TDS/EC
const int PIN_PH        = A5; // pH

// ===== Sensor Config =====
float R1 = 10000; // Thermistor series 10K
float c1 = 1.009249522e-03, c2 = 2.378405444e-04, c3 = 2.019202697e-07; // Steinhart–Hart

float V_clear    = 2.853;   // turbidity: water clear voltage
float V_standard =  1.66;

//  ค่าคาลิเบรตจริงจากการวัด (FIT3)
float m = -5.126839;   // pH slope
float C = 23.179207;   // pH intercept

// ===== Timing =====
unsigned long lastRun = 0;
// 5 นาทีต่อรอบ 
const unsigned long LOOP_INTERVAL_MS = 300000UL;     

// ====== Sensor Readers ======
float readTemperatureC() {
  int Vo = analogRead(PIN_TEMP);
  if (Vo <= 0 || Vo >= 1023) return -999.0;
  float R2 = R1 * (1023.0 / (float)Vo - 1.0);
  float logR2 = log(R2);
  float T = 1.0 / (c1 + c2 * logR2 + c3 * logR2 * logR2 * logR2);
  return T - 273.15;
}
float readRainRaw() {
  return (float)analogRead(PIN_RAINFALL); // 0..1023 (ค่อย map เป็น mm ภายหลัง)
}
float readTurbidityNTU() {
  int sensorValue = analogRead(PIN_TURBIDITY);
  float voltage = sensorValue * (5.0 / 1023.0);
  float ntu = (voltage - V_clear) * (100.0 / (V_standard - V_clear));
  if (ntu < 0) ntu = 0;
  return ntu;
}
float readTDSppm() {
  int sensorValue = analogRead(PIN_TDS);
  float voltage = sensorValue * (5.0 / 1023.0);
  return voltage * 0.5 * 1000; // approx ppm
}
float calcECfromTDS(float tds) { return tds / 0.67; }  // approx µS/cm

float readPH() {
  long phTot = 0;
  for (int i = 0; i < 10; i++) { 
    phTot += analogRead(PIN_PH); 
    delay(10); 
  }
  float phAvg = phTot / 10.0;
  float phVoltage = phAvg * (5.0 / 1023.0);
  float phValue = (phVoltage * m) + C;

  // 🔍 Debug แสดงแรงดันและค่า pH
  Serial.print("[pH Debug] Voltage = ");
  Serial.print(phVoltage, 4);
  Serial.print(" V  =>  pH = ");
  Serial.println(phValue, 2);

  return phValue;
}

// ===== HTTP: POST JSON body =====
bool postJson(const String& body) {
  http.beginRequest();
  http.post(PATH, "application/json", body);
  http.sendHeader("Host", HOST);
  http.sendHeader("Connection", "close");
  http.endRequest();

  int statusCode = http.responseStatusCode();
  String response = http.responseBody();

  Serial.print("[HTTP] Status: "); Serial.println(statusCode);
  Serial.print("[HTTP] Body: ");   Serial.println(response);
  return statusCode >= 200 && statusCode < 300;
}

// ===== Build packed payload (NO device_time_ms) =====
String makePackedPayload(
  const char* buoyId,
  float phVal, float tdsPPM, float ecUS, float turbNTU, float tempC, float rainRaw
) {
  String s = "{";
  s += "\"buoy_id\":\""; s += buoyId; s += "\","; 
  s += "\"sensors\":{";
    s += "\"ph\":";          s += String(phVal, 2);      s += ",";
    s += "\"tds\":";         s += String(tdsPPM, 0);     s += ",";
    s += "\"ec\":";          s += String(ecUS, 0);       s += ",";
    s += "\"turbidity\":";   s += String(turbNTU, 2);    s += ",";
    s += "\"temperature\":"; s += String(tempC, 1);      s += ",";
    s += "\"rainfall\":";    s += String(rainRaw, 0);
  s += "}";
  s += "}";
  return s;
}

// ===== Wi-Fi =====
void connectWiFi() {
  Serial.print("Connecting WiFi: "); Serial.println(WIFI_SSID);
  WiFi.begin(WIFI_SSID, WIFI_PASS);
  int tries = 0;
  while (WiFi.status() != WL_CONNECTED && tries < 30) {
    delay(500); Serial.print("."); tries++;
  }
  Serial.println();
  if (WiFi.status() == WL_CONNECTED) {
    Serial.print("WiFi OK. IP: "); Serial.println(WiFi.localIP());
  } else {
    Serial.println("WiFi FAIL");
  }
}

// ===== Setup / Loop =====
void setup() {
  analogReadResolution(10);   //  ตั้ง ADC ให้เป็น 10-bit (0–1023)
  Serial.begin(115200);
  delay(800);
  connectWiFi();
}

void loop() {
  if (millis() - lastRun < LOOP_INTERVAL_MS) return;
  lastRun = millis();

  if (WiFi.status() != WL_CONNECTED) {
    Serial.println("WiFi dropped. Reconnecting...");
    connectWiFi();
  }

  // อ่านค่าจากทุกเซนเซอร์
  float tempC   = readTemperatureC();
  float rainRaw = readRainRaw();
  float turbNTU = readTurbidityNTU();
  float tdsPPM  = readTDSppm();
  float ecUS    = calcECfromTDS(tdsPPM);
  float phVal   = readPH();

  Serial.println("---- New Sample (PACK, no device_time_ms) ----");
  Serial.print("pH: ");          Serial.println(phVal, 2);
  Serial.print("TDS ppm: ");     Serial.println(tdsPPM, 0);
  Serial.print("EC µS/cm: ");    Serial.println(ecUS, 0);
  Serial.print("Turb NTU: ");    Serial.println(turbNTU, 2);
  Serial.print("Temp C: ");      Serial.println(tempC, 1);
  Serial.print("Rain raw: ");    Serial.println(rainRaw, 0);

  const char* BUOY_ID = "buoy_001";
  String body = makePackedPayload(BUOY_ID, phVal, tdsPPM, ecUS, turbNTU, tempC, rainRaw);

  Serial.println("[POST] / (packed sensors)");
  Serial.println(body);  
  postJson(body);

  Serial.println("---- Done ----\n");
}