import random
import threading
import time
from datetime import datetime, timedelta

import protocol

#taklitçi sınıf bu elimizde pic yok o yüzden böyle
#bişey yaptık. Amaç arayüzü test etmek

class MockPIC:
    def __init__(self, on_line_received):
        self.on_line_received = on_line_received
        self._running = False
        self._thread = None

        # Simülasyon iç durumu
        self.adc = 73     # ~5°C civarı başlangıç
        self.door = 0
        self.alarm_condition = False
        self.fan = 40
        self.muted = False

    def connect(self, port=None, baudrate=9600):
        self._running = True
        self._thread = threading.Thread(target=self._loop, daemon=True)
        self._thread.start()
        return True, "Simülasyon (Mock PIC) başlatıldı."

    def disconnect(self):
        self._running = False

    def send(self, command: str):
        cmd = command.strip()
        if cmd.startswith("$F") and cmd.endswith("#"):
            # Fan hızını güncelle
            self.fan = int(cmd[2:-1])
        elif cmd == "$M#" and self.alarm_condition:
            self.muted = True
        elif cmd == "$E#":
            # Sahte EEPROM geçmişi gönder
            threading.Thread(target=self._send_mock_eeprom, daemon=True).start()

    def _send_mock_eeprom(self):
        now = datetime.now()
        for i in range(10, 0, -1):
            t_str = (now - timedelta(minutes=i * 15)).strftime("%H:%M:%S")
            # ADC 66-78 ≈ 3-7.6 °C (normal), 62 ≈ 1.5 °C ve 82 ≈ 9.1 °C (ihlal örneği)
            fake_adc = random.choice([66, 70, 73, 75, 78, 62, 82])
            self.on_line_received(f"$R:{t_str},{fake_adc}#\n")
            time.sleep(0.08)
        self.on_line_received("$END#\n")

    def _loop(self):
        while self._running:
            # Fan hızlıysa ADC düşsün (soğusun), yavaşsa ADC artsın (ısınsın)
            if self.fan >= 60:
                drift = -3
            elif self.fan <= 30:
                drift = 3
            else:
                drift = 0

            self.adc = max(55, min(95, self.adc + random.randint(-1, 1) + drift))

            # Rastgele kapı açılıp kapanma
            if random.random() < 0.08:
                self.door = 1 - self.door

            # 2-8 °C dışı (ADC 64-79 arası normal) veya kapı açıksa alarm
            temp = protocol.adc_to_celsius(self.adc)
            out_of_range = not (protocol.TEMP_MIN <= temp <= protocol.TEMP_MAX)
            self.alarm_condition = out_of_range or self.door == 1
            if not self.alarm_condition:
                self.muted = False

            alarm = int(self.alarm_condition and not self.muted)
            packet = f"$T:{self.adc:03d},D:{self.door},A:{alarm},F:{self.fan:03d},C:{int(self.alarm_condition)}#\n"
            self.on_line_received(packet)
            time.sleep(1.0)
