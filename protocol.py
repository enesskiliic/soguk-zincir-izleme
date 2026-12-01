import math

# PIC ile PC arasındaki verileri işlicez
TEMP_MIN = 2.0
TEMP_MAX = 8.0

# pic in adc si sıcaklığı bilmiyomuş. 
# NTC voltaj bölücüden gelen gerilimi,
# 0 ile 255 arasında 8-bitlik bir tam sayıya çeviriyoruz.
def adc_to_celsius(adc_val: int) -> float:
    adc_val = max(1, min(254, adc_val))  
    r_ntc = 10000.0 * (255.0 / adc_val - 1.0)  
    steinhart = math.log(r_ntc / 10000.0) / 3950.0  
    steinhart += 1.0 / (25.0 + 273.15)  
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
        # Örnek: T:142,D:0,A:1,F:080
        try:
            parts = dict(item.split(":") for item in body.split(","))
            adc_val = int(parts["T"])
            temp_c = adc_to_celsius(adc_val)
            return {
                "type": "telemetry",
                "adc": adc_val,
                "temp": temp_c,
                "door": int(parts["D"]),   # 0: Kapalı, 1: Açık
                "alarm": int(parts["A"]),  # 0: Yok, 1: Aktif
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