#!/usr/bin/env python3
"""
折本 LapDuo 独立桌面程序 (`lapduo_desktop.py` v3.0.0)
=====================================================
Sunlogin-style standalone Windows desktop remote controller:
- Tab 1 (主控端): Enter 9-digit Device ID (e.g. `554 310 076`) or click a saved PC card to connect
  anywhere over LAN / Tailscale / Cloudflare HTTP/2 Tunnel / WSS MQTT Relay with LDF2 dirty-tile acceleration.
- Tab 2 (被控本机): Check or start the local LapDuo Host so two PCs can also control each other.
"""

from __future__ import annotations

import json
import os
from pathlib import Path
import subprocess
import sys
import urllib.request

_DESKTOP_DIR = os.path.dirname(os.path.abspath(__file__))
if _DESKTOP_DIR not in sys.path:
    sys.path.insert(0, _DESKTOP_DIR)

from PySide6.QtCore import Qt, QTimer
from PySide6.QtGui import QIcon
from PySide6.QtWidgets import (
    QApplication,
    QComboBox,
    QFrame,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QMainWindow,
    QMessageBox,
    QPushButton,
    QScrollArea,
    QTabWidget,
    QVBoxLayout,
    QWidget,
)

from client_settings import DesktopSettingsStore, format_device_id, normalize_device_id
from client_transport import LapDuoDesktopTransport
from remote_window import RemoteSessionWindow

HUB_QSS = """
QMainWindow, QWidget#HubRoot {
    background-color: #0D0F14;
    color: #F1F5F9;
    font-family: "Microsoft YaHei UI", "Segoe UI", sans-serif;
}
QTabWidget::pane {
    border: 1px solid rgba(255,255,255,0.08);
    border-radius: 14px;
    background-color: #141720;
    top: -1px;
}
QTabBar::tab {
    background-color: #11141C;
    color: #94A3B8;
    padding: 9px 20px;
    border-top-left-radius: 10px;
    border-top-right-radius: 10px;
    margin-right: 4px;
    font-weight: 600;
    font-size: 13px;
}
QTabBar::tab:selected {
    background-color: #141720;
    color: #FF8A00;
    border: 1px solid rgba(255,255,255,0.08);
    border-bottom: none;
}
QFrame#Card {
    background-color: #0E1118;
    border: 1px solid rgba(255,255,255,0.09);
    border-radius: 12px;
}
QLineEdit {
    background-color: #090B10;
    color: #FFFFFF;
    border: 1px solid rgba(255,255,255,0.14);
    border-radius: 10px;
    padding: 10px 14px;
    font-size: 15px;
}
QLineEdit:focus {
    border-color: #FF8A00;
}
QLineEdit#BigIdInput {
    font-family: "Consolas", "Cascadia Mono", monospace;
    font-size: 24px;
    font-weight: 700;
    letter-spacing: 2px;
    padding: 12px 16px;
}
QComboBox {
    background-color: #090B10;
    color: #E2E8F0;
    border: 1px solid rgba(255,255,255,0.14);
    border-radius: 8px;
    padding: 6px 10px;
    font-size: 12.5px;
}
QPushButton#ConnectBtn {
    background-color: #FF8A00;
    color: #090B10;
    font-weight: 700;
    font-size: 15px;
    border: none;
    border-radius: 10px;
    padding: 12px 22px;
}
QPushButton#ConnectBtn:hover {
    background-color: #FFA02E;
}
QPushButton#ConnectBtn:disabled {
    background-color: #475569;
    color: #CBD5E1;
}
QPushButton#SubBtn {
    background-color: #1E2432;
    color: #E2E8F0;
    border: 1px solid rgba(255,255,255,0.10);
    border-radius: 8px;
    padding: 6px 12px;
    font-size: 12px;
}
QPushButton#SubBtn:hover {
    border-color: rgba(255,138,0,0.6);
    background-color: #283044;
}
QPushButton#DeleteBtn {
    background-color: transparent;
    color: #94A3B8;
    border: 1px solid rgba(255,255,255,0.08);
    border-radius: 8px;
    padding: 6px 10px;
    font-size: 12px;
}
QPushButton#DeleteBtn:hover {
    color: #FCA5A5;
    border-color: rgba(239,68,68,0.5);
}
"""


def _resolve_icon_path() -> Path | None:
    bases = []
    if getattr(sys, "frozen", False) and hasattr(sys, "_MEIPASS"):
        bases.append(Path(sys._MEIPASS))  # type: ignore[attr-defined]
    here = Path(__file__).resolve().parent
    bases.extend([here, here.parent])
    candidates = [
        "assets/lapduo.ico",
        "lapduo.ico",
        "App/Assets.xcassets/AppIcon.appiconset/AppIcon-Default.png",
    ]
    for b in bases:
        for rel in candidates:
            p = b / rel
            if p.is_file():
                return p
    return None


class LapDuoDesktopHub(QMainWindow):
    def __init__(self) -> None:
        super().__init__()
        self.settings = DesktopSettingsStore()
        self.transport = LapDuoDesktopTransport(self)
        self.remote_win: RemoteSessionWindow | None = None
        self._pending_target: dict = {}
        self._formatting_id = False

        self.setWindowTitle("折本 LapDuo 桌面远控端 v3.0.0")
        self.resize(680, 620)
        self.setMinimumSize(620, 540)
        self.setStyleSheet(HUB_QSS)

        icon_p = _resolve_icon_path()
        if icon_p:
            self.setWindowIcon(QIcon(str(icon_p)))

        root = QWidget(objectName="HubRoot")
        self.setCentralWidget(root)
        outer = QVBoxLayout(root)
        outer.setContentsMargins(20, 18, 20, 18)
        outer.setSpacing(14)

        # Header
        hdr = QHBoxLayout()
        title_col = QVBoxLayout()
        title_col.setSpacing(2)
        t_lbl = QLabel("折本 LapDuo · 独立桌面远控端")
        t_lbl.setStyleSheet("font-size: 20px; font-weight: 700; color: #FFFFFF;")
        s_lbl = QLabel("9 位识别码跨网直连 · 国内 UDP P2P 打洞直连 + LDF2 增量加速 · 1:1 原生精致光标")
        s_lbl.setStyleSheet("font-size: 12px; color: #94A3B8;")
        title_col.addWidget(t_lbl)
        title_col.addWidget(s_lbl)
        hdr.addLayout(title_col)
        hdr.addStretch(1)
        ver_badge = QLabel("v3.0.0")
        ver_badge.setStyleSheet(
            "background: rgba(255,138,0,0.16); color: #FF8A00; border: 1px solid rgba(255,138,0,0.4);"
            "border-radius: 10px; padding: 3px 10px; font-weight: 700; font-size: 12px;"
        )
        hdr.addWidget(ver_badge)
        outer.addLayout(hdr)

        # Tabs
        self.tabs = QTabWidget()
        self.tabs.addTab(self._build_control_tab(), "远程控制其他电脑")
        self.tabs.addTab(self._build_host_status_tab(), "本机被控状态")
        outer.addWidget(self.tabs, 1)

        # Status bar text
        self.status_banner = QLabel("就绪：输入对方电脑 9 位识别码即可随时随地远程控制")
        self.status_banner.setStyleSheet("color: #94A3B8; font-size: 12.5px; padding: 2px 4px;")
        outer.addWidget(self.status_banner)

        # Signals
        self.transport.state_changed.connect(self._on_transport_state)
        self.transport.auth_succeeded.connect(self._on_auth_succeeded)

        self._refresh_saved_hosts()
        self._poll_local_host_status()

    def _build_control_tab(self) -> QWidget:
        page = QWidget()
        lay = QVBoxLayout(page)
        lay.setContentsMargins(16, 16, 16, 16)
        lay.setSpacing(14)

        # Quick Connect Card
        card = QFrame(objectName="Card")
        c_lay = QVBoxLayout(card)
        c_lay.setContentsMargins(16, 16, 16, 16)
        c_lay.setSpacing(10)

        lbl_id = QLabel("对方电脑 9 位本机识别码（或直接输入 IP:端口 / wss:// 地址）")
        lbl_id.setStyleSheet("color: #CBD5E1; font-size: 12.5px; font-weight: 600;")
        c_lay.addWidget(lbl_id)

        self.id_input = QLineEdit(objectName="BigIdInput")
        self.id_input.setPlaceholderText("例如：554 310 076")
        if self.settings.last_device_id:
            self.id_input.setText(format_device_id(self.settings.last_device_id))
        self.id_input.textChanged.connect(self._on_id_text_changed)
        self.id_input.returnPressed.connect(self._connect_from_inputs)
        c_lay.addWidget(self.id_input)

        row2 = QHBoxLayout()
        row2.setSpacing(8)
        self.pin_input = QLineEdit()
        self.pin_input.setPlaceholderText("长期访问密码（对方免密直连时留空）")
        self.pin_input.setEchoMode(QLineEdit.EchoMode.Password)
        self.pin_input.returnPressed.connect(self._connect_from_inputs)
        row2.addWidget(self.pin_input, 2)

        self.route_combo = QComboBox()
        self.route_combo.addItem("通道: 智能选路", "")
        self.route_combo.addItem("通道: 强制 UDP P2P", "p2p")
        self.route_combo.addItem("通道: 仅局域网", "lan")
        self.route_combo.addItem("通道: 优先云隧道", "tunnel")
        self.route_combo.addItem("通道: 仅跨网中继", "relay")
        row2.addWidget(self.route_combo, 1)

        self.connect_btn = QPushButton("立即连接", objectName="ConnectBtn")
        self.connect_btn.clicked.connect(self._connect_from_inputs)
        row2.addWidget(self.connect_btn)
        c_lay.addLayout(row2)

        lay.addWidget(card)

        # Saved Devices List
        sec_hdr = QLabel("我的常驻电脑（首次连上自动记住免密令牌，下次一键秒进）")
        sec_hdr.setStyleSheet("color: #94A3B8; font-size: 12px; font-weight: 600;")
        lay.addWidget(sec_hdr)

        scroll = QScrollArea()
        scroll.setWidgetResizable(True)
        scroll.setFrameShape(QFrame.Shape.NoFrame)
        scroll.setStyleSheet("QScrollArea, QWidget#SavedListInner { background: transparent; }")
        self.saved_inner = QWidget(objectName="SavedListInner")
        self.saved_layout = QVBoxLayout(self.saved_inner)
        self.saved_layout.setContentsMargins(0, 0, 0, 0)
        self.saved_layout.setSpacing(8)
        scroll.setWidget(self.saved_inner)
        lay.addWidget(scroll, 1)

        return page

    def _build_host_status_tab(self) -> QWidget:
        page = QWidget()
        lay = QVBoxLayout(page)
        lay.setContentsMargins(16, 16, 16, 16)
        lay.setSpacing(12)

        card = QFrame(objectName="Card")
        c_lay = QVBoxLayout(card)
        c_lay.setContentsMargins(16, 16, 16, 16)
        c_lay.setSpacing(10)

        h = QLabel("本机 LapDuo 被控端实时状态 (http://127.0.0.1:9480)")
        h.setStyleSheet("font-size: 14px; font-weight: 700; color: #FFFFFF;")
        c_lay.addWidget(h)

        self.local_host_info = QLabel("正在探测本机被控端服务...")
        self.local_host_info.setWordWrap(True)
        self.local_host_info.setStyleSheet(
            "font-family: Consolas, monospace; font-size: 12.5px; color: #38BDF8; line-height: 1.5;"
        )
        c_lay.addWidget(self.local_host_info)

        btn_row = QHBoxLayout()
        btn_refresh = QPushButton("刷新本机状态", objectName="SubBtn")
        btn_refresh.clicked.connect(self._poll_local_host_status)
        btn_open_ui = QPushButton("打开本机配对二维码", objectName="SubBtn")
        btn_open_ui.clicked.connect(self._open_local_host_dashboard)
        btn_row.addWidget(btn_refresh)
        btn_row.addWidget(btn_open_ui)
        btn_row.addStretch(1)
        c_lay.addLayout(btn_row)

        lay.addWidget(card)
        tip = QLabel(
            "提示：如果需要让别人控制当前这台电脑，请确保本机运行着 `D:\\LapDuo\\host\\start_host.bat`；"
            "若你在另一台电脑上仅作为主控端使用，无需启动被控端，直接在「远程控制其他电脑」页输入对方 9 位识别码即可。"
        )
        tip.setWordWrap(True)
        tip.setStyleSheet("color: #94A3B8; font-size: 12px;")
        lay.addWidget(tip)
        lay.addStretch(1)
        return page

    def _on_id_text_changed(self, text: str) -> None:
        if self._formatting_id:
            return
        stripped = text.strip()
        # Only auto-format as 3-3-3 when input is purely digits/spaces
        if stripped and all(ch.isdigit() or ch in (" ", "-") for ch in stripped):
            digits = normalize_device_id(stripped)
            formatted = format_device_id(digits)
            if formatted != text:
                self._formatting_id = True
                self.id_input.setText(formatted)
                self.id_input.setCursorPosition(len(formatted))
                self._formatting_id = False

    def _refresh_saved_hosts(self) -> None:
        while self.saved_layout.count():
            child = self.saved_layout.takeAt(0)
            if child.widget():
                child.widget().deleteLater()

        if not self.settings.saved_hosts:
            empty = QLabel("暂无已保存电脑 —— 首次连接成功后将自动出现在这里")
            empty.setStyleSheet("color: #64748B; font-size: 12.5px; padding: 14px;")
            empty.setAlignment(Qt.AlignmentFlag.AlignCenter)
            self.saved_layout.addWidget(empty)
            self.saved_layout.addStretch(1)
            return

        for entry in self.settings.saved_hosts:
            card = QFrame(objectName="Card")
            row = QHBoxLayout(card)
            row.setContentsMargins(14, 10, 14, 10)
            row.setSpacing(10)

            info_col = QVBoxLayout()
            info_col.setSpacing(2)
            name = str(entry.get("hostName") or "Windows 主机")
            code = str(entry.get("deviceCode") or "")
            code_txt = format_device_id(code) if len(code) == 9 else f"{entry.get('host', '')}:{entry.get('port', 9480)}"
            bound_tag = " · 已免密绑定" if entry.get("trustedDeviceToken") else ""
            l1 = QLabel(f"{name}")
            l1.setStyleSheet("font-size: 14px; font-weight: 700; color: #FFFFFF;")
            l2 = QLabel(f"识别码: {code_txt}{bound_tag}")
            l2.setStyleSheet("font-family: Consolas, monospace; font-size: 12px; color: #FF8A00;")
            info_col.addWidget(l1)
            info_col.addWidget(l2)
            row.addLayout(info_col, 1)

            btn_go = QPushButton("一键秒连", objectName="SubBtn")
            btn_go.setStyleSheet(
                "background: rgba(255,138,0,0.16); color: #FFB347; border: 1px solid rgba(255,138,0,0.45);"
                "border-radius: 8px; padding: 6px 14px; font-weight: 700;"
            )
            btn_go.clicked.connect(lambda _=False, e=dict(entry): self._connect_saved(e))
            row.addWidget(btn_go)

            btn_del = QPushButton("删除", objectName="DeleteBtn")
            btn_del.clicked.connect(lambda _=False, k=str(entry.get("key", "")): self._delete_saved(k))
            row.addWidget(btn_del)

            self.saved_layout.addWidget(card)

        self.saved_layout.addStretch(1)

    def _delete_saved(self, key: str) -> None:
        self.settings.remove_host(key)
        self._refresh_saved_hosts()

    def _connect_saved(self, entry: dict) -> None:
        target = dict(entry)
        target["preset"] = self.settings.preferred_preset
        target["forceRoute"] = str(self.route_combo.currentData() or "")
        self._start_connection(target)

    def _connect_from_inputs(self) -> None:
        raw = self.id_input.text().strip()
        if not raw:
            QMessageBox.information(self, "提示", "请输入对方电脑的 9 位本机识别码，或局域网 IP:端口。")
            return
        pin = self.pin_input.text().strip()
        force_route = str(self.route_combo.currentData() or "")

        if all(ch.isdigit() or ch in (" ", "-") for ch in raw) and len(normalize_device_id(raw)) == 9:
            code = normalize_device_id(raw)
            saved = self.settings.find_host(code) or {}
            target = dict(saved)
            target["deviceCode"] = code
            if pin:
                target["pin"] = pin
            target["preset"] = self.settings.preferred_preset
            target["forceRoute"] = force_route
        else:
            host = raw
            port = 9480
            if not (raw.startswith("ws://") or raw.startswith("wss://")) and ":" in raw:
                h_part, p_part = raw.rsplit(":", 1)
                if p_part.isdigit():
                    host = h_part.strip()
                    port = int(p_part)
            target = {
                "host": host,
                "port": port,
                "pin": pin,
                "preset": self.settings.preferred_preset,
                "forceRoute": force_route,
            }
        self._start_connection(target)

    def _start_connection(self, target: dict) -> None:
        self._pending_target = dict(target)
        self.connect_btn.setEnabled(False)
        self.connect_btn.setText("连接中...")
        self.transport.connect_target(target)

    def _on_transport_state(self, state: str, detail: str) -> None:
        self.status_banner.setText(detail)
        if state == "connecting":
            self.status_banner.setStyleSheet("color: #38BDF8; font-size: 12.5px; padding: 2px 4px;")
        elif state == "connected":
            self.status_banner.setStyleSheet("color: #4ADE80; font-size: 12.5px; padding: 2px 4px;")
            self.connect_btn.setEnabled(True)
            self.connect_btn.setText("立即连接")
        elif state == "failed":
            self.status_banner.setStyleSheet("color: #FCA5A5; font-size: 12.5px; padding: 2px 4px;")
            self.connect_btn.setEnabled(True)
            self.connect_btn.setText("立即连接")
        elif state == "idle":
            self.status_banner.setStyleSheet("color: #94A3B8; font-size: 12.5px; padding: 2px 4px;")
            self.connect_btn.setEnabled(True)
            self.connect_btn.setText("立即连接")

    def _on_auth_succeeded(self, info: dict) -> None:
        save_rec = dict(self._pending_target)
        save_rec.update(
            {
                "hostName": info.get("hostName") or save_rec.get("hostName") or "Windows 主机",
                "deviceCode": info.get("deviceCode") or save_rec.get("deviceCode") or "",
                "trustedDeviceToken": info.get("trustedDeviceToken") or save_rec.get("trustedDeviceToken") or "",
                "host": info.get("host") or save_rec.get("host") or "",
                "port": info.get("port") or save_rec.get("port") or 9480,
                "tailscaleHost": info.get("tailscaleHost") or save_rec.get("tailscaleHost") or "",
                "publicWssUrl": info.get("publicWssUrl") or save_rec.get("publicWssUrl") or "",
                "hevcDirectUrl": info.get("hevcDirectUrl") or save_rec.get("hevcDirectUrl") or "",
                "hevcTailscaleUrl": info.get("hevcTailscaleUrl") or save_rec.get("hevcTailscaleUrl") or "",
            }
        )
        self.settings.upsert_host(save_rec)
        self._refresh_saved_hosts()

        if self.remote_win is not None:
            try:
                self.remote_win.close()
            except Exception:
                pass
        self.remote_win = RemoteSessionWindow(self.transport, info)
        self.remote_win.session_closed.connect(self._on_remote_closed)
        self.remote_win.show()
        self.remote_win.raise_()
        self.remote_win.activateWindow()

    def _on_remote_closed(self) -> None:
        self.remote_win = None
        self.raise_()
        self.activateWindow()

    def _poll_local_host_status(self) -> None:
        try:
            with urllib.request.urlopen("http://127.0.0.1:9480/api/status", timeout=1.2) as resp:
                data = json.loads(resp.read().decode("utf-8"))
            tunnel = data.get("publicWssUrl") or "未启动 / 等待中"
            hevc = f"已启用 ({data.get('hevcCodecs', '')})" if data.get("hevcActive") else "未启用"
            txt = (
                f"运行状态   : 在线 ({data.get('hostName')})\n"
                f"本机识别码 : {data.get('formattedId')}\n"
                f"局域网地址 : {data.get('lanIp')}:{data.get('port')}\n"
                f"云高速隧道 : {tunnel}\n"
                f"异地中继   : {data.get('anywhereBroker') or '连接中'}\n"
                f"120fps引擎 : {hevc}\n"
                f"屏幕分辨率 : {data.get('screenWidth')} x {data.get('screenHeight')}"
            )
            self.local_host_info.setText(txt)
        except Exception:
            self.local_host_info.setText("本机尚未启动 LapDuo 被控端（仅作为主控端连接其他电脑时无需启动本机被控端）。")

    def _open_local_host_dashboard(self) -> None:
        if sys.platform == "win32":
            os.startfile("http://127.0.0.1:9480/")  # type: ignore[attr-defined]

    def closeEvent(self, event) -> None:
        if self.remote_win is not None:
            self.remote_win.close()
        self.transport.shutdown()
        super().closeEvent(event)


def main() -> int:
    QApplication.setHighDpiScaleFactorRoundingPolicy(Qt.HighDpiScaleFactorRoundingPolicy.PassThrough)
    app = QApplication(sys.argv)
    app.setApplicationName("折本 LapDuo 桌面端")
    hub = LapDuoDesktopHub()
    hub.show()
    # Optional quick-connect CLI arg: `LapDuoDesktop.exe 554310076`
    if len(sys.argv) >= 2 and sys.argv[1].strip() and not sys.argv[1].startswith("-"):
        hub.id_input.setText(sys.argv[1].strip())
        QTimer.singleShot(250, hub._connect_from_inputs)
    return app.exec()


if __name__ == "__main__":
    sys.exit(main())
