# Soğuk Zincir İzleme Sistemi · Breadboard şeması

18–19 Aralık 2026 gecesi kurulan prototipin bağlantıları. Ayrı ek dosya çalışma alanında görünmediği için şema, istek mesajındaki ayrıntılı bağlantı listesi esas alınarak hazırlandı. KiCad 10.0.8 ile [projeyi](soguk-zincir-breadboard.kicad_pro) açın. Yerel sembolleri bulabilmesi için `Breadboard.kicad_sym` ve `sym-lib-table` dosyalarını proje klasöründe tutun. [BOM](BOM.csv) içindeki J1–J3 satırları işlevsel bağlantı noktalarını gösterir.

## Çalışma ve bağlantılar

| Blok | Breadboard bağlantısı |
| --- | --- |
| Besleme, reset ve saat | Harici 5 V, U1 pin 11 ve 32’ye gider. Pin 12 ve 31 GND’dedir. C1 11/12, C2 32/31 besleme çiftine ait 100 nF kondansatörlerdir. MCLR (pin 1) 10 kΩ ile +5 V’a çekilir. 16 MHz kristal pin 13 ile 14 arasındadır. |
| Sıcaklık | +5 V → 10 kΩ NTC → RA0/AN0 (pin 2) → 10 kΩ → GND. |
| RTC ve kayıt | RC3/pin 18 SCL, RC4/pin 23 SDA. Hatlar DS3231 modülü ile 24LC256 arasında ortaktır. EEPROM’un A0, A1, A2, VSS ve WP uçları GND’dedir. 7 bit adresi `0x50`’dir. |
| Fan ve buzzer | RC2/pin 17, 330 Ω üzerinden IRL530N’i sürer. Gate’de 10 kΩ pull-down vardır. RD3/pin 22, 1 kΩ üzerinden BC337’yi sürer. Her iki yükün pozitif ucu +5 V’a, negatif ucu ilgili transistöre gider. 1N5819 diyotların katotları +5 V’a, anotları ilgili Drain veya Collector düğümüne bağlıdır. Aktif buzzer tam devrede gösterilir. Test sonunda sökülmüştür. |
| LED’ler ve girişler | RD1/pin 20 kırmızı, RD2/pin 21 yeşil LED’i ayrı 330 Ω dirençler üzerinden sürer. RB0/pin 33 kapı switch’inin NO ucuna gider. COM GND’de, NC boştadır. RB1/pin 34 ile GND arasındaki susturma butonunun dört bacağı iki elektriksel kontak grubudur. RB0 ve RB1 dahili PORTB pull-up kullanır. RD0/pin 19 bağlantısızdır. |

Güncel PIC-AS firmware’i 16 MHz’de çalışır. Normal sıcaklık aralığı **2–8 °C**’dir. Kapı açılırsa veya sıcaklık aralık dışına çıkarsa kırmızı LED yanar. Kapı kapanıp sıcaklık aralığa döndüğünde yeşil LED yaklaşık 1 saniye içinde yanar. Susturma yalnızca buzzeri kapatır. Alarm koşulu sürerken kırmızı LED yanmaya devam eder.

## Programlama ve bilgisayar bağlantısı

- **ZEPPP, J3.** Arduino UNO D6 → MCLR (pin 1), D7 → PGD (40), D8 → PGC (39), D9 → PGM (36). PGM’de 10 kΩ pull-down vardır. UNO ile hedefin GND’sini ortaklayın ve hedefi harici 5 V ile besleyin. UNO’nun 5 V ucu boş kalır. ZEPPP’de **PIC16F877** hedefini seçip [güncel HEX’i](../firmware/hex/soguk_zincir.hex) kullanın. Firmware’de LVP açıktır.
- **UART, J2.** PIC TX (RC6/pin 25) → CH340 RXD, CH340 TXD → PIC RX (RC7/pin 26), GND → GND. CH340 VCC boş kalır. Prototipin ilk UART ayarı 38400 baud idi. Güncel firmware için **9600 baud, 8N1** kullanın ve bilgisayar arayüzünde **Simülasyon Modu**’nu kapatın.

## Doğrulama

U1’in DIP-40 pinleri bağlantı listesine ve Microchip’in DS30292C Tablo 1-2 pin tablosuna göre karşılaştırıldı. Dışa aktarılan KiCad netlistinde 25 bağlı ağ ile 22 No Connect ucu kontrol edildi. [Microchip PIC16F87X veri sayfası](https://ww1.microchip.com/downloads/en/DeviceDoc/30292c.pdf)

| Eleman | Üretici verisine göre sembol pini → footprint pad’i | KiCad footprint’i |
| --- | --- | --- |
| IRL530N | Gate → 1, Drain → 2, Source → 3. Metal tab da Drain’dir. | `Package_TO_SOT_THT:TO-220-3_Vertical` |
| BC337 | Collector → 1, Base → 2, Emitter → 3 | `Package_TO_SOT_THT:TO-92_Inline` |

[Infineon IRL530N, TO-220AB uç tablosu](https://www.infineon.com/assets/row/public/documents/24/49/infineon-irl530n-datasheet-en.pdf#page=8) · [onsemi BC337, TO-92 pin tablosu](https://www.onsemi.com/pdf/datasheet/bc337-fsc-d.pdf#page=1)

[ERC raporu](ERC.rpt) **0 hata, 0 uyarı** gösterir. ERC ihlali hariç tutulmadı. Harici kaynağın +5 V ve GND ağları J1’deki `PWR_FLAG` işaretleriyle tanımlandı.

## Açık noktalar

- Simülasyon testleri geçti. Güncel HEX’in fiziksel PIC’e yüklenmesi ve gerçek NTC ölçümü henüz doğrulanmadı. Yazılım B3950 varsayar. Fiziksel NTC’nin beta değeri bilinmiyor.
- DS3231’in VCC, GND, SDA ve SCL uçları işlevleriyle gösterildi. Modülün fiziksel başlık sırası ve üzerindeki pull-up dirençlerinin değerleri doğrulanmadı. SQW ve 32K boş, pil takılı değil. Breadboard’a harici I²C pull-up eklenmedi.
- Kristale yük kondansatörü takılmadı. EEPROM için önerilen 100 nF bypass kondansatörünün takıldığı doğrulanmadı. Bu kontroller şemanın ayrı not bölümünde yer alır. Mekanik tipi doğrulanmamış modül, konnektör ve diğer parçaların footprint alanları boş bırakıldı.
