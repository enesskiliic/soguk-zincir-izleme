import threading
import serial
import serial.tools.list_ports

#USB portundan gelen ham byte'Ları okucaz ve komut yazcaz

def list_com_ports() -> list[str]:
    ports = serial.tools.list_ports.comports()
    return [p.device for p in ports]


class SerialManager:
    def __init__(self, on_line_received, on_error):
        self.on_line_received = on_line_received
        self.on_error = on_error
        self._ser = None
        self._running = False
        self._thread = None

    def connect(self, port: str, baudrate: int = 9600):
        try:
            self._ser = serial.Serial(port, baudrate, timeout=1)
            self._running = True
            self._thread = threading.Thread(target=self._read_loop, daemon=True)
            self._thread.start()
            return True, f"{port} ({baudrate} baud) bağlandı."
        except Exception as e:
            return False, f"Bağlantı hatası: {e}"

    def disconnect(self):
        self._running = False
        if self._ser and self._ser.is_open:
            try:
                self._ser.close()
            except Exception:
                pass
        self._ser = None

    def send(self, command: str):
        if self._ser and self._ser.is_open:
            try:
                self._ser.write(command.encode("ascii"))
            except Exception as e:
                self.on_error(f"Gönderim hatası: {e}")

    def _read_loop(self):
        while self._running and self._ser and self._ser.is_open:
            try:
                raw = self._ser.readline()
                if raw:
                    line = raw.decode("ascii", errors="ignore")
                    self.on_line_received(line)
            except Exception as e:
                self._running = False
                self.on_error(f"Bağlantı koptu: {e}")
                break