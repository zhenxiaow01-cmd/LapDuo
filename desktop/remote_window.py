#!/usr/bin/env python3
"""
Remote Desktop Session Window (`remote_window.py`)
==================================================
Clean dark titanium remote control viewport with:
- Slim non-intrusive top toolbar (route/FPS/RTT/KBps telemetry, quality preset, 1:1/Fit, quick text send,
  window switcher, clipboard sync, PowerShell terminal drawer, hotkeys, LAN 120fps Edge app button, F11 fullscreen).
- Zero oversized cursor (delegates to native 1:1 cursor inside `RemoteDesktopCanvas`).
"""

from __future__ import annotations

import os
import re
import subprocess
import sys

from PySide6.QtCore import Qt, QTimer, Signal
from PySide6.QtGui import QAction, QCloseEvent, QDragEnterEvent, QDropEvent, QGuiApplication, QKeyEvent
from PySide6.QtWidgets import (
    QComboBox,
    QDialog,
    QFileDialog,
    QHBoxLayout,
    QLabel,
    QLineEdit,
    QListWidget,
    QListWidgetItem,
    QMainWindow,
    QMenu,
    QPlainTextEdit,
    QPushButton,
    QSplitter,
    QVBoxLayout,
    QWidget,
)

from client_transport import LapDuoDesktopTransport
from remote_canvas import RemoteDesktopCanvas
from win_audio_player import WinMMRemoteAudioPlayer

ANSI_RE = re.compile(r"\x1B\[[0-?]*[ -/]*[@-~]")

WINDOW_QSS = """
QMainWindow, QWidget#RootContainer {
    background-color: #0B0D12;
    color: #F1F5F9;
    font-family: "Microsoft YaHei UI", "Segoe UI", sans-serif;
}
QWidget#TopBar {
    background-color: #141720;
    border-bottom: 1px solid rgba(255,255,255,0.08);
}
QLabel#StatusPill {
    background-color: rgba(34, 197, 94, 0.14);
    color: #4ADE80;
    border: 1px solid rgba(34, 197, 94, 0.35);
    border-radius: 11px;
    padding: 3px 10px;
    font-size: 12px;
    font-weight: 600;
}
QPushButton {
    background-color: #1E2330;
    color: #E2E8F0;
    border: 1px solid rgba(255,255,255,0.10);
    border-radius: 6px;
    padding: 4px 10px;
    font-size: 12px;
}
QPushButton:hover {
    background-color: #2A3142;
    border-color: rgba(16, 197, 155, 0.60);
}
QPushButton#PrimaryBtn {
    background-color: #10C59B;
    color: #090B10;
    font-weight: 700;
    border: none;
}
QPushButton#PrimaryBtn:hover {
    background-color: #20DCAD;
}
QPushButton#DangerBtn {
    background-color: rgba(239, 68, 68, 0.16);
    color: #FCA5A5;
    border: 1px solid rgba(239, 68, 68, 0.35);
}
QPushButton#DangerBtn:hover {
    background-color: rgba(239, 68, 68, 0.32);
}
QComboBox, QLineEdit {
    background-color: #0D1017;
    color: #F8FAFC;
    border: 1px solid rgba(255,255,255,0.12);
    border-radius: 6px;
    padding: 3px 8px;
    font-size: 12px;
}
QPlainTextEdit#TermView {
    background-color: #07090E;
    color: #E2E8F0;
    border: none;
    font-family: "Consolas", "Cascadia Mono", monospace;
    font-size: 12px;
}
"""


def _launch_edge_app_window(url: str) -> bool:
    if sys.platform != "win32":
        return False
    candidates = [
        r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe",
        r"C:\Program Files\Microsoft\Edge\Application\msedge.exe",
        r"C:\Program Files\Google\Chrome\Application\chrome.exe",
    ]
    for exe in candidates:
        if os.path.isfile(exe):
            subprocess.Popen([exe, f"--app={url}", "--window-size=1280,800"], close_fds=True)
            return True
    return False


class WindowSwitcherDialog(QDialog):
    def __init__(self, windows: list[dict], transport: LapDuoDesktopTransport, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.transport = transport
        self.setWindowTitle("远程电脑活跃窗口切换")
        self.resize(480, 420)
        self.setStyleSheet(
            "QDialog { background: #141720; color: #F1F5F9; }"
            "QListWidget { background: #0B0D12; color: #E2E8F0; border: 1px solid rgba(255,255,255,0.1); border-radius: 8px; padding: 4px; }"
            "QListWidget::item { padding: 8px; border-radius: 6px; }"
            "QListWidget::item:selected { background: rgba(255,138,0,0.22); color: #FFB347; }"
            "QPushButton { background: #FF8A00; color: #000; font-weight: 700; border: none; border-radius: 6px; padding: 7px 14px; }"
        )
        layout = QVBoxLayout(self)
        tip = QLabel("双击或点击下方按钮，一键将目标窗口置顶到最前：")
        tip.setStyleSheet("color: #94A3B8; font-size: 12px;")
        layout.addWidget(tip)

        self.list_widget = QListWidget()
        for w in windows:
            prefix = "★ " if w.get("isForeground") else "   "
            label = f"{prefix}[{w.get('processName', 'app.exe')}]  {w.get('title', '')}"
            item = QListWidgetItem(label)
            item.setData(Qt.ItemDataRole.UserRole, w)
            self.list_widget.addItem(item)
        self.list_widget.itemDoubleClicked.connect(self._focus_selected)
        layout.addWidget(self.list_widget)

        btn_row = QHBoxLayout()
        btn_refresh = QPushButton("刷新列表")
        btn_refresh.setStyleSheet("background: #1E2330; color: #E2E8F0;")
        btn_refresh.clicked.connect(self.transport.list_windows)
        btn_focus = QPushButton("置顶选中窗口")
        btn_focus.clicked.connect(self._focus_selected)
        btn_row.addWidget(btn_refresh)
        btn_row.addStretch(1)
        btn_row.addWidget(btn_focus)
        layout.addLayout(btn_row)

    def _focus_selected(self) -> None:
        item = self.list_widget.currentItem()
        if item is None:
            return
        w = item.data(Qt.ItemDataRole.UserRole)
        if isinstance(w, dict):
            self.transport.focus_window(hwnd=w.get("hwnd"), title_query=w.get("title"))
            self.accept()


class RemoteSessionWindow(QMainWindow):
    session_closed = Signal()

    def __init__(self, transport: LapDuoDesktopTransport, auth_info: dict, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.transport = transport
        self.auth_info = dict(auth_info)
        self._windows_cache: list[dict] = []
        self._hevc_url = str(auth_info.get("hevcDirectUrl") or auth_info.get("hevcTailscaleUrl") or "")
        self._route_label = str(auth_info.get("routeLabel") or "LDF2")

        host_name = str(auth_info.get("hostName") or "远程电脑")
        code = str(auth_info.get("deviceCode") or "")
        code_disp = f"{code[:3]} {code[3:6]} {code[6:]}" if len(code) == 9 else code
        self.setWindowTitle(f"折本 LapDuo V3.0 远控 — {host_name} ({code_disp})")
        self.resize(1280, 820)
        self.setMinimumSize(860, 540)
        self.setAcceptDrops(True)
        self.setStyleSheet(WINDOW_QSS)
        self._audio_enabled = False
        self._audio_player = WinMMRemoteAudioPlayer()

        root = QWidget(objectName="RootContainer")
        self.setCentralWidget(root)
        main_layout = QVBoxLayout(root)
        main_layout.setContentsMargins(0, 0, 0, 0)
        main_layout.setSpacing(0)

        # Top Control Bar
        self.top_bar = QWidget(objectName="TopBar")
        self.top_bar.setFixedHeight(42)
        bar = QHBoxLayout(self.top_bar)
        bar.setContentsMargins(10, 4, 10, 4)
        bar.setSpacing(8)

        self.status_pill = QLabel(f"● {self._route_label} · 同步中...", objectName="StatusPill")
        bar.addWidget(self.status_pill)

        self.preset_combo = QComboBox()
        self.preset_combo.addItem("画质: 智能自适应", "auto")
        self.preset_combo.addItem("画质: 流畅优先", "smooth")
        self.preset_combo.addItem("画质: 超清原画", "hd")
        self.preset_combo.currentIndexChanged.connect(self._on_preset_changed)
        bar.addWidget(self.preset_combo)

        self.scale_btn = QPushButton("比例: 自适应")
        self.scale_btn.clicked.connect(self._toggle_scale_mode)
        bar.addWidget(self.scale_btn)

        self.quick_text = QLineEdit()
        self.quick_text.setPlaceholderText("中文/指令直输电脑 (回车发送)...")
        self.quick_text.setFixedWidth(210)
        self.quick_text.returnPressed.connect(self._send_quick_text)
        bar.addWidget(self.quick_text)

        btn_send_txt = QPushButton("直输")
        btn_send_txt.clicked.connect(self._send_quick_text)
        bar.addWidget(btn_send_txt)

        bar.addStretch(1)

        self.audio_btn = QPushButton("声音: 关")
        self.audio_btn.setToolTip("实时回传远程电脑系统声音（微信语音/视频/提示音）")
        self.audio_btn.clicked.connect(self._toggle_audio)
        bar.addWidget(self.audio_btn)

        btn_send_file = QPushButton("传文件")
        btn_send_file.setToolTip("选择文件/图片直传到电脑并写入剪贴板（也支持直接拖入窗口）")
        btn_send_file.clicked.connect(self._pick_and_send_file)
        bar.addWidget(btn_send_file)

        btn_apps = QPushButton("应用直达 ▾")
        apps_menu = QMenu(btn_apps)
        for label, query in (("微信 (WeChat)", "wechat"), ("浏览器 (Chrome/Edge)", "chrome"), ("Antigravity", "antigravity")):
            act = QAction(label, apps_menu)
            act.triggered.connect(lambda _checked=False, q=query: self.transport.focus_window(title_query=q))
            apps_menu.addAction(act)
        apps_menu.addSeparator()
        act_all = QAction("查看全部活跃窗口...", apps_menu)
        act_all.triggered.connect(self._open_window_switcher)
        apps_menu.addAction(act_all)
        btn_apps.setMenu(apps_menu)
        bar.addWidget(btn_apps)

        btn_hotkeys = QPushButton("快捷键 ▾")
        hk_menu = QMenu(btn_hotkeys)
        self._add_hotkey_action(hk_menu, "显示桌面 (Win + D)", "d", ["win"])
        self._add_hotkey_action(hk_menu, "切换窗口 (Alt + Tab)", "tab", ["alt"])
        self._add_hotkey_action(hk_menu, "任务管理器 (Ctrl + Shift + Esc)", "esc", ["ctrl", "shift"])
        self._add_hotkey_action(hk_menu, "资源管理器 (Win + E)", "e", ["win"])
        self._add_hotkey_action(hk_menu, "一键置顶 Antigravity", "__focus_ag__", [])
        hk_menu.addSeparator()
        act_push_clip = QAction("推送本机剪贴板 → 远程电脑", hk_menu)
        act_push_clip.triggered.connect(self._push_clipboard)
        hk_menu.addAction(act_push_clip)
        act_pull_clip = QAction("拉取远程剪贴板 → 本机", hk_menu)
        act_pull_clip.triggered.connect(self.transport.pull_clipboard)
        hk_menu.addAction(act_pull_clip)
        hk_menu.addSeparator()
        act_kf = QAction("强制刷新清晰画面 (Keyframe)", hk_menu)
        act_kf.triggered.connect(self.transport.request_keyframe)
        hk_menu.addAction(act_kf)
        btn_hotkeys.setMenu(hk_menu)
        bar.addWidget(btn_hotkeys)

        self.term_btn = QPushButton("终端")
        self.term_btn.clicked.connect(self._toggle_terminal_drawer)
        bar.addWidget(self.term_btn)

        if self._hevc_url and ("局域网" in self._route_label or "Tailscale" in self._route_label):
            btn_hevc = QPushButton("120fps 极速窗", objectName="PrimaryBtn")
            btn_hevc.setToolTip("局域网可用：使用 TailRemote 硬件 120fps WebRTC 无边框窗")
            btn_hevc.clicked.connect(self._open_hevc_window)
            bar.addWidget(btn_hevc)

        self.fs_btn = QPushButton("全屏 (F11)")
        self.fs_btn.clicked.connect(self._toggle_fullscreen)
        bar.addWidget(self.fs_btn)

        btn_disc = QPushButton("断开", objectName="DangerBtn")
        btn_disc.clicked.connect(self.close)
        bar.addWidget(btn_disc)

        main_layout.addWidget(self.top_bar)

        # Main Splitter: Remote Desktop Canvas + Optional PowerShell Drawer
        self.splitter = QSplitter(Qt.Orientation.Horizontal)
        self.canvas = RemoteDesktopCanvas(self.transport)
        self.splitter.addWidget(self.canvas)

        self.term_panel = QWidget()
        self.term_panel.setFixedWidth(400)
        self.term_panel.setVisible(False)
        t_lay = QVBoxLayout(self.term_panel)
        t_lay.setContentsMargins(6, 6, 6, 6)
        t_lay.setSpacing(6)
        t_hdr = QLabel("远程 PowerShell 终端 (独立通道)")
        t_hdr.setStyleSheet("color: #FF8A00; font-weight: 700; font-size: 12px;")
        t_lay.addWidget(t_hdr)

        self.term_view = QPlainTextEdit(objectName="TermView")
        self.term_view.setReadOnly(True)
        t_lay.addWidget(self.term_view, 1)

        t_in_row = QHBoxLayout()
        self.term_input = QLineEdit()
        self.term_input.setPlaceholderText("输入 PowerShell 命令后回车...")
        self.term_input.returnPressed.connect(self._send_term_cmd)
        t_send = QPushButton("执行", objectName="PrimaryBtn")
        t_send.clicked.connect(self._send_term_cmd)
        t_in_row.addWidget(self.term_input, 1)
        t_in_row.addWidget(t_send)
        t_lay.addLayout(t_in_row)

        self.splitter.addWidget(self.term_panel)
        main_layout.addWidget(self.splitter, 1)

        # Toast overlay label
        self.toast_label = QLabel("", self)
        self.toast_label.setStyleSheet(
            "background: #FF8A00; color: #000; font-weight: 700; font-size: 12px;"
            "padding: 5px 14px; border-radius: 12px;"
        )
        self.toast_label.setVisible(False)
        self._toast_timer = QTimer(self)
        self._toast_timer.setSingleShot(True)
        self._toast_timer.timeout.connect(lambda: self.toast_label.setVisible(False))

        # Bind transport signals
        self.transport.ldf2_frame.connect(self.canvas.apply_ldf2_frame)
        self.transport.ldf1_frame.connect(self.canvas.apply_ldf1_frame)
        self.transport.audio_frame.connect(self._audio_player.enqueue)
        self.transport.stats_updated.connect(self._on_stats_updated)
        self.transport.windows_updated.connect(self._on_windows_updated)
        self.transport.terminal_output.connect(self._on_terminal_output)
        self.transport.clipboard_received.connect(self._on_clipboard_received)
        self.transport.toast_received.connect(self.show_toast)
        self.transport.state_changed.connect(self._on_state_changed)

        self.canvas.setFocus()

    def _add_hotkey_action(self, menu: QMenu, title: str, key: str, mods: list[str]) -> None:
        act = QAction(title, menu)
        if key == "__focus_ag__":
            act.triggered.connect(lambda: self.transport.focus_window(title_query="Antigravity"))
        else:
            act.triggered.connect(lambda: self.transport.send_key(key, mods, action="tap"))
        menu.addAction(act)

    def _on_preset_changed(self) -> None:
        preset = str(self.preset_combo.currentData() or "auto")
        self.transport.send_stream_config(preset=preset, mode="desktop")
        self.show_toast(f"已切换画质档位: {self.preset_combo.currentText().replace('画质: ', '')}")
        self.canvas.setFocus()

    def _toggle_scale_mode(self) -> None:
        if "自适应" in self.scale_btn.text():
            self.canvas.set_scale_mode("1:1")
            self.scale_btn.setText("比例: 1:1")
        else:
            self.canvas.set_scale_mode("fit")
            self.scale_btn.setText("比例: 自适应")
        self.canvas.setFocus()

    def _send_quick_text(self) -> None:
        txt = self.quick_text.text()
        if txt:
            self.transport.send_inject_text(txt, submit_enter=True)
            self.quick_text.clear()
            self.show_toast("已发送中文指令并回车")
            self.canvas.setFocus()

    def _push_clipboard(self) -> None:
        cb = QGuiApplication.clipboard()
        txt = cb.text() if cb else ""
        if txt:
            self.transport.push_clipboard(txt)
            self.show_toast(f"已同步剪贴板 ({len(txt)} 字)")
        else:
            self.show_toast("本机剪贴板为空")

    def _toggle_audio(self) -> None:
        self._audio_enabled = not self._audio_enabled
        if self._audio_enabled:
            self._audio_player.start()
            self.transport.set_audio_enabled(True)
            self.audio_btn.setText("声音: 开")
            self.audio_btn.setObjectName("PrimaryBtn")
        else:
            self.transport.set_audio_enabled(False)
            self._audio_player.stop()
            self.audio_btn.setText("声音: 关")
            self.audio_btn.setObjectName("")
        self.audio_btn.style().unpolish(self.audio_btn)
        self.audio_btn.style().polish(self.audio_btn)
        self.canvas.setFocus()

    def _pick_and_send_file(self) -> None:
        paths, _ = QFileDialog.getOpenFileNames(self, "选择要隔空发送到远程电脑的文件或图片")
        for p in paths[:5]:
            self.transport.send_file_path(p, auto_clipboard=True)
        self.canvas.setFocus()

    def dragEnterEvent(self, event: QDragEnterEvent) -> None:
        if event.mimeData().hasUrls():
            event.acceptProposedAction()
        else:
            super().dragEnterEvent(event)

    def dropEvent(self, event: QDropEvent) -> None:
        urls = event.mimeData().urls()
        sent = 0
        for u in urls[:5]:
            local = u.toLocalFile()
            if local and os.path.isfile(local):
                self.transport.send_file_path(local, auto_clipboard=True)
                sent += 1
        if sent:
            event.acceptProposedAction()
        else:
            super().dropEvent(event)

    def _open_window_switcher(self) -> None:
        self.transport.list_windows()
        dlg = WindowSwitcherDialog(self._windows_cache, self.transport, self)
        dlg.exec()
        self.canvas.setFocus()

    def _toggle_terminal_drawer(self) -> None:
        visible = not self.term_panel.isVisible()
        self.term_panel.setVisible(visible)
        if visible:
            self.transport.send_terminal_input("Write-Output 'LapDuo PowerShell Ready'\r\n")
            self.term_input.setFocus()
        else:
            self.canvas.setFocus()

    def _send_term_cmd(self) -> None:
        cmd = self.term_input.text().strip()
        if cmd:
            self.transport.send_terminal_input(cmd + "\r\n")
            self.term_input.clear()

    def _open_hevc_window(self) -> None:
        if self._hevc_url and _launch_edge_app_window(self._hevc_url):
            self.show_toast("已启动局域网 120fps 硬件流独立窗")
        else:
            self.show_toast("未找到 Edge/Chrome 浏览器")

    def _toggle_fullscreen(self) -> None:
        if self.isFullScreen():
            self.showNormal()
            self.fs_btn.setText("全屏 (F11)")
        else:
            self.showFullScreen()
            self.fs_btn.setText("退出全屏 (F11)")

    def _on_stats_updated(self, fps: int, rtt_ms: int, kbps: float, route_label: str) -> None:
        rtt_txt = f"{rtt_ms} ms" if rtt_ms > 0 else "-- ms"
        self.status_pill.setText(f"● {route_label} · {fps} FPS · {rtt_txt} · {kbps:.0f} KB/s")

    def _on_windows_updated(self, windows: list) -> None:
        self._windows_cache = windows

    def _on_terminal_output(self, chunk: str) -> None:
        clean = ANSI_RE.sub("", chunk).replace("\r\n", "\n")
        self.term_view.moveCursor(self.term_view.textCursor().MoveOperation.End)
        self.term_view.insertPlainText(clean)
        self.term_view.verticalScrollBar().setValue(self.term_view.verticalScrollBar().maximum())

    def _on_clipboard_received(self, text: str) -> None:
        cb = QGuiApplication.clipboard()
        if cb:
            cb.setText(text)
            self.show_toast(f"已拉取远程剪贴板 ({len(text)} 字)")

    def _on_state_changed(self, state: str, detail: str) -> None:
        if state == "failed":
            self.canvas.set_placeholder(detail)
            self.status_pill.setText("● 连接已中断")
            self.status_pill.setStyleSheet(
                "background: rgba(239,68,68,0.18); color: #FCA5A5; border: 1px solid rgba(239,68,68,0.4);"
                "border-radius: 11px; padding: 3px 10px; font-size: 12px; font-weight: 600;"
            )
            self.show_toast(detail)

    def show_toast(self, msg: str) -> None:
        self.toast_label.setText(msg)
        self.toast_label.adjustSize()
        x = max(12, (self.width() - self.toast_label.width()) // 2)
        y = self.height() - self.toast_label.height() - 22
        self.toast_label.move(x, y)
        self.toast_label.setVisible(True)
        self.toast_label.raise_()
        self._toast_timer.start(2200)

    def keyPressEvent(self, event: QKeyEvent) -> None:
        if event.key() == Qt.Key.Key_F11:
            self._toggle_fullscreen()
            event.accept()
            return
        super().keyPressEvent(event)

    def closeEvent(self, event: QCloseEvent) -> None:
        if self._audio_enabled:
            self.transport.set_audio_enabled(False)
        self._audio_player.stop()
        self.transport.disconnect_session()
        self.session_closed.emit()
        super().closeEvent(event)
