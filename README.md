# Micro Dönem Projesi: Soğuk Zincir (Aşı Dolabı) İzleme

- `firmware/` : PIC16F877A assembly kodu (MPLAB X projesi). Pin listesi `firmware/README.md`
  içinde ("Pin map").
- Kök klasör: Python arayüzü (`main.py`, `protocol.py`, `serial_manager.py`, `mock_pic.py`,
  `history_export.py`). Çalıştırma: `python main.py` (donanım yoksa "Simülasyon" anahtarı).
- `docs/` : PC ↔ PIC paket tablosu (`packet_protocol.md`)
