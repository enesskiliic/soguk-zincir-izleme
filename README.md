# Micro Dönem Projesi: Soğuk Zincir (Aşı Dolabı) İzleme

- `firmware/` : PIC16F877 için 16 MHz assembly kodu (MPLAB X projesi). Pin listesi `firmware/README.md`
  içinde ("Pin map").
- Kök klasör: Python arayüzü (`main.py`, `protocol.py`, `serial_manager.py`, `mock_pic.py`,
  `history_export.py`). Çalıştırma: `python main.py` (donanım yoksa "Simülasyon" anahtarı).
- `docs/` : PC ↔ PIC paket tablosu (`packet_protocol.md`)

[soguk_zincir.hex](firmware/hex/soguk_zincir.hex) dosyasını ZEPPP'de **PIC16F877**
hedefiyle yükleyin. Kristal ayarı HS, LVP açık. CH340 ile bağlanırken arayüzde
Simülasyon Modu'nu kapatın ve **9600 baud** seçin.

Sıcaklık aralığı **2–8 °C**. Kapı açık olduğunda veya sıcaklık bu aralığın
dışına çıktığında alarm devreye girer. Kapı kapalı ve sıcaklık aralık içindeyse
gösterge bir sonraki ölçümde yeşile döner.
