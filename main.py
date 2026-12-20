from collections import deque
from tkinter import filedialog, messagebox
import customtkinter as ctk
from matplotlib.backends.backend_tkagg import FigureCanvasTkAgg
from matplotlib.figure import Figure

import protocol
from history_export import HistoryCollector, save_csv
from mock_pic import MockPIC
from serial_manager import SerialManager, list_com_ports

ctk.set_appearance_mode("dark")
ctk.set_default_color_theme("blue")


class ColdChainApp(ctk.CTk):
    def __init__(self):
        super().__init__()
        self.title("Soğuk Zincir (Aşı Dolabı) İzleme ve Kontrol Sistemi")
        self.geometry("1080x720")

        self.device = None
        self.is_connected = False
        self.temp_history = deque(maxlen=60)
        self.collector = HistoryCollector()   # $E# geçmişini toplar (history_export.py)
        self.history_waiting = False           # geçmiş aktarımı sürüyor mu

        self._build_ui()
        self._refresh_ports()

    def _build_ui(self):
        # --- 1. ÜST BAĞLANTI ÇUBUĞU ---
        top_bar = ctk.CTkFrame(self)
        top_bar.pack(fill="x", padx=12, pady=(12, 6))

        self.port_menu = ctk.CTkOptionMenu(top_bar, values=["Port Yok"], width=130)
        self.port_menu.pack(side="left", padx=6, pady=8)

        ctk.CTkButton(top_bar, text="Yenile", width=70, command=self._refresh_ports).pack(side="left", padx=4)

        # 16 MHz firmware 9600 baud kullanır.
        self.baud_menu = ctk.CTkOptionMenu(top_bar, values=["9600", "19200", "38400"], width=100)
        self.baud_menu.set("9600")
        self.baud_menu.pack(side="left", padx=6)

        self.mock_switch = ctk.CTkSwitch(top_bar, text="Simülasyon Modu (Mock)")
        self.mock_switch.select()  # Donanım yokken varsayılan açık
        self.mock_switch.pack(side="left", padx=14)

        self.btn_connect = ctk.CTkButton(top_bar, text="Bağlan", width=110, command=self._toggle_connection)
        self.btn_connect.pack(side="left", padx=6)

        self.status_label = ctk.CTkLabel(top_bar, text="Durum: Bağlı değil", text_color="gray")
        self.status_label.pack(side="right", padx=12)

        # --- 2. CANLI DURUM KARTLARI ---
        cards = ctk.CTkFrame(self)
        cards.pack(fill="x", padx=12, pady=6)
        for i in range(4):
            cards.columnconfigure(i, weight=1)

        self.lbl_temp = self._make_card(cards, 0, "Anlık Sıcaklık", "--.- °C")
        self.lbl_door = self._make_card(cards, 1, "Kapı Durumu", "-")
        self.lbl_alarm = self._make_card(cards, 2, "Alarm Durumu", "-")
        self.lbl_fan = self._make_card(cards, 3, "Fan Hızı (PWM)", "-- %")

        # --- 3. ORTA BÖLÜM: GRAFİK + KONTROL PANELİ ---
        middle = ctk.CTkFrame(self)
        middle.pack(fill="both", expand=True, padx=12, pady=6)
        middle.columnconfigure(0, weight=3)
        middle.columnconfigure(1, weight=1)
        middle.rowconfigure(0, weight=1)

        # Sol: Matplotlib Canlı Grafik
        graph_frame = ctk.CTkFrame(middle)
        graph_frame.grid(row=0, column=0, sticky="nsew", padx=(6, 4), pady=6)

        self.fig = Figure(figsize=(6, 3.2), dpi=100, facecolor="#2b2b2b")
        self.ax = self.fig.add_subplot(111)
        self._style_axes()

        self.canvas = FigureCanvasTkAgg(self.fig, master=graph_frame)
        self.canvas.get_tk_widget().pack(fill="both", expand=True, padx=6, pady=6)

        # Sağ: Uzaktan Kontrol Paneli
        ctrl = ctk.CTkFrame(middle)
        ctrl.grid(row=0, column=1, sticky="nsew", padx=(4, 6), pady=6)

        ctk.CTkLabel(ctrl, text="Uzaktan Kontrol", font=("Segoe UI", 16, "bold")).pack(pady=(14, 10))

        self.lbl_slider = ctk.CTkLabel(ctrl, text="Hedef Fan Hızı: 50%")
        self.lbl_slider.pack(pady=(6, 2))

        self.fan_slider = ctk.CTkSlider(
            ctrl, from_=0, to=100, number_of_steps=20,
            command=lambda v: self.lbl_slider.configure(text=f"Hedef Fan Hızı: {int(v)}%")
        )
        self.fan_slider.set(50)
        self.fan_slider.pack(fill="x", padx=16, pady=6)

        ctk.CTkButton(ctrl, text="Fan Hızını Gönder", command=self._send_fan).pack(fill="x", padx=16, pady=8)
        ctk.CTkButton(
            ctrl, text="Alarmı Sustur (Mute)", fg_color="#c0392b", hover_color="#962d22",
            command=self._send_mute
        ).pack(fill="x", padx=16, pady=8)

        # --- 4. ALT BÖLÜM: EEPROM GEÇMİŞ KAYITLARI ---
        bottom = ctk.CTkFrame(self)
        bottom.pack(fill="both", expand=True, padx=12, pady=(6, 12))

        eeprom_bar = ctk.CTkFrame(bottom, fg_color="transparent")
        eeprom_bar.pack(fill="x", padx=8, pady=(8, 4))

        ctk.CTkLabel(eeprom_bar, text="EEPROM Geçmiş Kayıtları (RTC Saat Damgalı)", font=("Segoe UI", 14, "bold")).pack(side="left")
        ctk.CTkButton(eeprom_bar, text="CSV Olarak Kaydet", width=140, command=self._export_csv).pack(side="right", padx=4)
        ctk.CTkButton(eeprom_bar, text="Geçmişi PIC'ten Çek", width=150, command=self._request_eeprom).pack(side="right", padx=4)

        self.log_box = ctk.CTkTextbox(bottom, height=140, font=("Consolas", 12))
        self.log_box.pack(fill="both", expand=True, padx=8, pady=(0, 8))
        self.log_box.insert("end", "Kayıtları görmek için 'Geçmişi PIC'ten Çek' butonuna basın.\n")
        self.log_box.configure(state="disabled")

    def _make_card(self, parent, col, title, initial):
        frame = ctk.CTkFrame(parent)
        frame.grid(row=0, column=col, sticky="ew", padx=6, pady=8)
        ctk.CTkLabel(frame, text=title, font=("Segoe UI", 12), text_color="gray").pack(pady=(8, 2))
        val_lbl = ctk.CTkLabel(frame, text=initial, font=("Segoe UI", 22, "bold"))
        val_lbl.pack(pady=(2, 10))
        return val_lbl

    def _style_axes(self):
        self.ax.clear()
        self.ax.set_facecolor("#1e1e1e")
        self.ax.set_title("Canlı Sıcaklık Takibi (Son 60 sn)", color="white", fontsize=11)
        self.ax.set_ylabel("Sıcaklık (°C)", color="white")
        self.ax.tick_params(colors="white")
        self.ax.axhline(protocol.TEMP_MIN, color="#e74c3c", linestyle="--", linewidth=1, label="Alt Limit (2°C)")
        self.ax.axhline(protocol.TEMP_MAX, color="#e74c3c", linestyle="--", linewidth=1, label="Üst Limit (8°C)")
        self.ax.grid(True, alpha=0.2)

    def _refresh_ports(self):
        ports = list_com_ports()
        if ports:
            self.port_menu.configure(values=ports)
            self.port_menu.set(ports[0])
        else:
            self.port_menu.configure(values=["Port Yok"])
            self.port_menu.set("Port Yok")

    def _toggle_connection(self):
        if self.is_connected:
            self.device.disconnect()
            self.is_connected = False
            self.btn_connect.configure(text="Bağlan")
            self.status_label.configure(text="Durum: Bağlantı kesildi", text_color="gray")
            return

        if self.mock_switch.get() == 1:
            self.device = MockPIC(on_line_received=self._on_serial_line)
            ok, msg = self.device.connect()
        else:
            port = self.port_menu.get()
            if port == "Port Yok":
                messagebox.showwarning("Uyarı", "Geçerli bir COM port bulunamadı.")
                return
            baud = int(self.baud_menu.get())
            self.device = SerialManager(
                on_line_received=self._on_serial_line,
                on_error=lambda err: self.after(0, self._handle_error, err)
            )
            ok, msg = self.device.connect(port, baud)

        if ok:
            self.is_connected = True
            self.btn_connect.configure(text="Bağlantıyı Kes")
            self.status_label.configure(text=f"Durum: {msg}", text_color="#2ecc71")
            # PIC'in saatini (DS3231) PC saatine eşitle; kayıtlar doğru saatle tutulsun
            self.after(1000, self._sync_time)
        else:
            messagebox.showerror("Bağlantı Hatası", msg)

    def _sync_time(self):
        if self.is_connected:
            self.device.send(protocol.cmd_set_time())

    def _on_serial_line(self, line: str):
        # Arka plan thread'inden GUI'yi güvenli güncelle
        self.after(0, self._process_line, line)

    def _process_line(self, line: str):
        data = protocol.parse_line(line)
        if not data:
            return

        # Geçmiş paketlerini (R/END) toplayıcı karar verir; saati bozuk kayıtları eler
        accepted = self.collector.feed(data)

        if data["type"] == "telemetry":
            temp = data["temp"]
            in_range = protocol.TEMP_MIN <= temp <= protocol.TEMP_MAX
            self.lbl_temp.configure(
                text=f"{temp:.1f} °C",
                text_color="#2ecc71" if in_range else "#e74c3c"
            )
            self.lbl_door.configure(
                text="AÇIK" if data["door"] else "KAPALI",
                text_color="#e67e22" if data["door"] else "#2ecc71"
            )
            if data["alarm_condition"]:
                alarm_text = "ALARM AKTİF!" if data["alarm"] else "ALARM SUSTURULDU"
                self.lbl_alarm.configure(text=alarm_text, text_color="#e74c3c")
            else:
                self.lbl_alarm.configure(text="NORMAL", text_color="#2ecc71")
            self.lbl_fan.configure(text=f"{data['fan']} %")

            self.temp_history.append(temp)
            self._update_graph()

        elif data["type"] == "eeprom_record" and accepted:
            status = "LİMİT İHLALİ" if data["violation"] else "Normal"
            row = f"[{data['time']}]  Sıcaklık: {data['temp']:5.1f} °C  (ADC: {data['adc']:3d})  |  {status}\n"
            self._append_log(row)

        elif data["type"] == "eeprom_end":
            self._finish_history(f"--- Toplam {len(self.collector.records)} kayıt aktarıldı ---\n")

    def _update_graph(self):
        self._style_axes()
        self.ax.plot(list(self.temp_history), color="#3498db", linewidth=2)
        self.canvas.draw_idle()

    def _append_log(self, text: str):
        self.log_box.configure(state="normal")
        self.log_box.insert("end", text)
        self.log_box.see("end")
        self.log_box.configure(state="disabled")

    def _send_fan(self):
        if self.is_connected:
            self.device.send(protocol.cmd_set_fan(self.fan_slider.get()))

    def _send_mute(self):
        if self.is_connected:
            self.device.send(protocol.cmd_mute_alarm())

    def _request_eeprom(self):
        if not self.is_connected:
            messagebox.showinfo("Bilgi", "Önce cihaza veya simülasyona bağlanın.")
            return
        self.collector.reset()
        self.log_box.configure(state="normal")
        self.log_box.delete("1.0", "end")
        self.log_box.insert("end", "EEPROM kayıtları isteniyor...\n")
        self.log_box.configure(state="disabled")
        self.device.send(protocol.cmd_request_eeprom())
        if not self.history_waiting:
            self.history_waiting = True
            self.after(500, self._check_history_timeout)

    def _check_history_timeout(self):
        # $END# hiç gelmezse (paket kaybı, kablo) 3 sn sessizlikten sonra aktarımı bitir
        if not self.history_waiting:
            return
        if self.collector.idle_for() > 3:
            self._finish_history(
                f"--- Zaman aşımı: $END# gelmedi, {len(self.collector.records)} kayıt alındı ---\n"
            )
        else:
            self.after(500, self._check_history_timeout)

    def _finish_history(self, msg: str):
        if not self.history_waiting:
            return  # istenmeden gelen $END# veya ikinci kez bitirme
        self.history_waiting = False
        self._append_log(msg)
        if self.collector.records:
            self._export_csv()  # aktarım bitince kaydetme penceresi açılır

    def _export_csv(self):
        if not self.collector.records:
            messagebox.showinfo("Bilgi", "Kaydedilecek EEPROM verisi yok.")
            return
        path = filedialog.asksaveasfilename(defaultextension=".csv", filetypes=[("CSV Dosyası", "*.csv")])
        if not path:
            return
        try:
            n = save_csv(self.collector.records, path)
        except OSError as e:  # dosya Excel'de açıksa vb.
            messagebox.showerror("Hata", f"CSV yazılamadı:\n{e}")
            return
        messagebox.showinfo("Başarılı", f"{n} kayıt kaydedildi:\n{path}")

    def _handle_error(self, err_msg: str):
        self.is_connected = False
        self.btn_connect.configure(text="Bağlan")
        self.status_label.configure(text=f"Durum: {err_msg}", text_color="#e74c3c")


if __name__ == "__main__":
    app = ColdChainApp()
    app.mainloop()
