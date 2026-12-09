"""history_export.py -- $E# ile gelen EEPROM gecmisini toplar ve CSV'ye yazar.

protocol.parse_line() ve protocol.cmd_request_eeprom() aynen kullanilir;
bu dosya protokolu degistirmez.

GUI baglantisi (Bil-2 ile):
    collector = HistoryCollector()

    # seri/mock satir geri cagrisinda:
    collector.feed_line(raw_line)

    # "Gecmisi indir" butonunda:
    collector.reset()
    serial_or_mock.send(cmd_request_eeprom())

    # bittiginde (collector.done True) veya takildiginda (collector.idle_for() > 3):
    save_csv(collector.records, "gecmis.csv")
"""
import csv
import re
import time

from protocol import parse_line, cmd_request_eeprom  # noqa: F401  (butondan kullanilir)


_TIME_RE = re.compile(r"^([01]\d|2[0-3]):[0-5]\d:[0-5]\d$")


class HistoryCollector:
    """$R: satirlarini biriktirir, $END# gelince done=True olur."""

    def __init__(self):
        self.reset()

    def reset(self):
        self.records = []
        self.done = False
        self._last = time.monotonic()

    def feed(self, msg):
        """parse_line() sonucunu (dict veya None) besle. Geciste True doner."""
        if not msg:
            return False
        kind = msg.get("type")
        if kind == "eeprom_record":
            if not _TIME_RE.match(str(msg.get("time", ""))):
                return False  # protocol.parse_line saati dogrulamiyor: bozuk satiri ele
            self.records.append(msg)
            self._last = time.monotonic()
            return True
        if kind == "eeprom_end":
            self.done = True
            self._last = time.monotonic()
            return True
        return False  # telemetry vb. yok sayilir

    def feed_line(self, raw_line):
        """Ham satiri ayristirip besler. parse_line sonucunu dondurur."""
        msg = parse_line(raw_line)
        self.feed(msg)
        return msg

    def idle_for(self):
        """Son gecmis paketinden beri gecen saniye (takilma kontrolu icin)."""
        return time.monotonic() - self._last


def save_csv(records, path="gecmis.csv", delimiter=","):
    """Kayitlari CSV'ye yazar. Turkce Excel tek sutun gosterirse delimiter=';' kullan."""
    with open(path, "w", newline="", encoding="utf-8-sig") as f:
        w = csv.writer(f, delimiter=delimiter)
        w.writerow(["sira", "saat", "adc", "sicaklik_c", "limit_ihlali"])
        for i, r in enumerate(records, start=1):
            w.writerow([i, r["time"], r["adc"], r["temp"], int(r["violation"])])
    return len(records)


if __name__ == "__main__":
    # Donanimsiz kendi kendine test
    sample = [
        "$T:073,D:0,A:0,F:040#\n",   # telemetri: yok sayilmali
        "$R:14:30:05,073#\n",        # ~5 C normal
        "$R:14:31:05,090#\n",        # limit disi
        "$R:14:32:0X,073#\n",        # bozuk satir: atlanmali
        "garbage\n",                 # bozuk: atlanmali
        "$R:14:33:05,060#\n",        # limit disi (soguk)
        "$END#\n",
    ]
    col = HistoryCollector()
    for line in sample:
        col.feed_line(line)
    n = save_csv(col.records, "gecmis_test.csv")
    print(f"done={col.done}  kayit={n}")
    for r in col.records:
        print(r["time"], r["adc"], r["temp"], "IHLAL" if r["violation"] else "ok")
