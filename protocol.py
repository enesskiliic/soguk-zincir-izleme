import math

# PIC ile PC arasındaki verileri işlicez
TEMP_MIN = 2.0
TEMP_MAX = 8.0

# Donanım (malzeme listesi): NTC 10K B3950 + 10 kΩ %1 sabit direnç.
# Bağlantı: VDD -- NTC -- RA0(AN0) -- 10k -- GND  (sıcaklık artınca ADC artar)
# PIC16F877 ADC'si 10 bit; sola dayalı (ADFM=0) okunup sadece ADRESH
# gönderildiği için PC'ye 8 bit (0-255) değer geliyor.
R_FIXED = 10000.0   # Ω, voltaj bölücüdeki sabit direnç
NTC_R0 = 10000.0    # Ω, NTC'nin 25 °C'deki direnci
NTC_B = 3950.0      # NTC B katsayısı
NTC_T0 = 25.0 + 273.15

# pic in adc si sıcaklığı bilmiyomuş. 
# NTC voltaj bölücüden gelen gerilimi,
# 0 ile 255 arasında 8-bitlik bir tam sayıya çeviriyoruz.
def adc_to_celsius(adc_val: int) -> float:
    adc_val = max(1, min(254, adc_val))  
    r_ntc = R_FIXED * (255.0 / adc_val - 1.0)
    steinhart = math.log(r_ntc / NTC_R0) / NTC_B
    steinhart += 1.0 / NTC_T0
    temp_c = (1.0 / steinhart) - 273.15  
    return round(temp_c, 1)

# $ başlangıç, # bitiş bayrağı. 
# İkisi de yoksa paket bozuktur, None dönüp çöpe atarız. 
# line[1:-1] baştaki $ ve sondaki # karakterini kesip atar.
def parse_line(raw_line: str) -> dict | None:
    line = raw_line.strip()
    if not (line.startswith("$") and line.endswith("#")):
        return None

    body = line[1:-1]  # Remove the starting '$' and ending '#'

    if body == "END":
        return {"type": "eeprom_end"}

    if body.startswith("R:"):
        try:
            payload = body[2:]
            timestamp, adc_str = payload.split(",")
            adc_val = int(adc_str)
            temp_c = adc_to_celsius(adc_val)
            return {
                "type": "eeprom_record",
                "time": timestamp,
                "adc": adc_val,
                "temp": temp_c,
                "violation": not (TEMP_MIN <= temp_c <= TEMP_MAX),
            }
        except ValueError:
            return None

    if body.startswith("T:"):
        # Örnek: T:142,D:0,A:1,F:080,C:1
        try:
            parts = dict(item.split(":") for item in body.split(","))
            adc_val = int(parts["T"])
            temp_c = adc_to_celsius(adc_val)
            alarm = int(parts["A"])
            return {
                "type": "telemetry",
                "adc": adc_val,
                "temp": temp_c,
                "door": int(parts["D"]),   # 0: Kapalı, 1: Açık
                "alarm": alarm,            # 1: Buzzer etkin
                "alarm_condition": int(parts.get("C", alarm)),  # Eski firmware yalnızca A gönderir
                "fan": int(parts["F"]),    # 0-100 PWM %
            }
        except (ValueError, KeyError):
            return None

    return None


def cmd_set_fan(percent: int) -> str:
    percent = max(0, min(100, int(percent)))
    return f"$F{percent:03d}#\n" #sayıyı her zaman 3 haneli olarak gönderiyoruz. 0-100 arası fan hızını ayarlamak için.


def cmd_mute_alarm() -> str:
    return "$M#\n"


def cmd_request_eeprom() -> str:
    return "$E#\n"


def cmd_set_time(now=None) -> str:
    # PIC'in DS3231 saatini PC saatine eşitler: $SYYMMDDhhmmss#
    # Arayüz bağlanınca bir kez gönderir.
    from datetime import datetime
    now = now or datetime.now()
    return f"$S{now:%y%m%d%H%M%S}#\n"
