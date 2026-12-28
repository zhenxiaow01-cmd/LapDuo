#!/usr/bin/env python3
"""
High-Performance Qt Remote Desktop Canvas (`remote_canvas.py`)
==============================================================
- Composites `LDF2` dirty JPEG tiles directly onto a persistent backing `QImage` with zero full-frame flicker.
- Uses native crisp OS cursor (1:1 accurate, ZERO oversized fake arrow!).
- Full native Windows keyboard (down/up + modifiers + Tab capture + IME Chinese direct injection)
  and full mouse (hover, drag, left/right/middle click, double-click, vertical & horizontal wheel).
"""

from __future__ import annotations

from PySide6.QtCore import QEvent, QPointF, QRectF, Qt
from PySide6.QtGui import (
    QColor,
    QInputMethodEvent,
    QImage,
    QKeyEvent,
    QMouseEvent,
    QPainter,
    QWheelEvent,
)
from PySide6.QtWidgets import QWidget

from client_transport import LapDuoDesktopTransport

QT_KEY_MAP: dict[int, str] = {
    Qt.Key.Key_Backspace: "backspace",
    Qt.Key.Key_Tab: "tab",
    Qt.Key.Key_Backtab: "tab",
    Qt.Key.Key_Return: "enter",
    Qt.Key.Key_Enter: "enter",
    Qt.Key.Key_Escape: "esc",
    Qt.Key.Key_Space: "space",
    Qt.Key.Key_PageUp: "pageup",
    Qt.Key.Key_PageDown: "pagedown",
    Qt.Key.Key_End: "end",
    Qt.Key.Key_Home: "home",
    Qt.Key.Key_Left: "left",
    Qt.Key.Key_Up: "up",
    Qt.Key.Key_Right: "right",
    Qt.Key.Key_Down: "down",
    Qt.Key.Key_Insert: "insert",
    Qt.Key.Key_Delete: "delete",
    Qt.Key.Key_CapsLock: "capslock",
    Qt.Key.Key_Pause: "pause",
    Qt.Key.Key_Print: "printscreen",
    Qt.Key.Key_Control: "ctrl",
    Qt.Key.Key_Shift: "shift",
    Qt.Key.Key_Alt: "alt",
    Qt.Key.Key_Meta: "win",
    Qt.Key.Key_F1: "f1",
    Qt.Key.Key_F2: "f2",
    Qt.Key.Key_F3: "f3",
    Qt.Key.Key_F4: "f4",
    Qt.Key.Key_F5: "f5",
    Qt.Key.Key_F6: "f6",
    Qt.Key.Key_F7: "f7",
    Qt.Key.Key_F8: "f8",
    Qt.Key.Key_F9: "f9",
    Qt.Key.Key_F10: "f10",
    Qt.Key.Key_F11: "f11",
    Qt.Key.Key_F12: "f12",
}

MODIFIER_KEYS = {Qt.Key.Key_Control, Qt.Key.Key_Shift, Qt.Key.Key_Alt, Qt.Key.Key_Meta}


def _qt_button_name(btn: Qt.MouseButton) -> str:
    if btn == Qt.MouseButton.RightButton:
        return "right"
    if btn == Qt.MouseButton.MiddleButton:
        return "middle"
    return "left"


def _qt_key_to_wire(event: QKeyEvent) -> tuple[str | None, list[str]]:
    key_code = event.key()
    mods: list[str] = []
    m = event.modifiers()
    if m & Qt.KeyboardModifier.ControlModifier:
        mods.append("ctrl")
    if m & Qt.KeyboardModifier.AltModifier:
        mods.append("alt")
    if m & Qt.KeyboardModifier.ShiftModifier:
        mods.append("shift")
    if m & Qt.KeyboardModifier.MetaModifier:
        mods.append("win")

    if key_code in QT_KEY_MAP:
        name = QT_KEY_MAP[key_code]
        if key_code in MODIFIER_KEYS:
            return name, []
        return name, mods

    if Qt.Key.Key_A <= key_code <= Qt.Key.Key_Z:
        ch = chr(ord("a") + (key_code - Qt.Key.Key_A))
        return ch, mods
    if Qt.Key.Key_0 <= key_code <= Qt.Key.Key_9:
        ch = chr(ord("0") + (key_code - Qt.Key.Key_0))
        return ch, mods

    txt = event.text()
    if txt and len(txt) == 1 and ord(txt) >= 32:
        if ord(txt) > 127:
            return None, mods  # Handled via Unicode direct inject
        return txt, [x for x in mods if x != "shift"]
    return None, mods


class RemoteDesktopCanvas(QWidget):
    def __init__(self, transport: LapDuoDesktopTransport, parent: QWidget | None = None) -> None:
        super().__init__(parent)
        self.transport = transport
        self._canvas: QImage | None = None
        self._remote_screen_w = 1440
        self._remote_screen_h = 900
        self._scale_mode = "fit"  # "fit" | "1:1"
        self._target_rect = QRectF()
        self._status_placeholder = "正在同步远程桌面画面..."

        self.setMouseTracking(True)
        self.setFocusPolicy(Qt.FocusPolicy.StrongFocus)
        self.setAttribute(Qt.WidgetAttribute.WA_InputMethodEnabled, True)
        self.setAttribute(Qt.WidgetAttribute.WA_OpaquePaintEvent, True)
        # Native crisp OS arrow cursor: exact 1:1 visual size, never oversized!
        self.setCursor(Qt.CursorShape.ArrowCursor)

    def set_scale_mode(self, mode: str) -> None:
        self._scale_mode = mode if mode in ("fit", "1:1") else "fit"
        self.update()

    def set_placeholder(self, text: str) -> None:
        self._status_placeholder = text
        self.update()

    def apply_ldf1_frame(self, sw: int, sh: int, _cx: float, _cy: float, img: QImage) -> None:
        if sw > 0 and sh > 0:
            self._remote_screen_w = sw
            self._remote_screen_h = sh
        self._canvas = img.convertToFormat(QImage.Format.Format_RGB32)
        self.update()

    def apply_ldf2_frame(
        self,
        sw: int,
        sh: int,
        fw: int,
        fh: int,
        _cx: float,
        _cy: float,
        is_keyframe: bool,
        patches: list,
    ) -> None:
        if sw > 0 and sh > 0:
            self._remote_screen_w = sw
            self._remote_screen_h = sh
        if fw <= 0 or fh <= 0 or not patches:
            return

        if self._canvas is None or self._canvas.width() != fw or self._canvas.height() != fh:
            self._canvas = QImage(fw, fh, QImage.Format.Format_RGB32)
            self._canvas.fill(QColor(0, 0, 0))

        painter = QPainter(self._canvas)
        if is_keyframe and len(patches) == 1:
            tx, ty, tw, th, qimg = patches[0]
            painter.drawImage(QRectF(tx, ty, tw, th), qimg)
        else:
            for tx, ty, tw, th, qimg in patches:
                painter.drawImage(QRectF(tx, ty, tw, th), qimg)
        painter.end()
        self.update()

    def _compute_target_rect(self) -> QRectF:
        w = float(self.width())
        h = float(self.height())
        if self._canvas is None or self._canvas.isNull() or w <= 1 or h <= 1:
            return QRectF(0, 0, w, h)
        cw = float(self._canvas.width())
        ch = float(self._canvas.height())
        if self._scale_mode == "1:1" and cw <= w and ch <= h:
            return QRectF((w - cw) * 0.5, (h - ch) * 0.5, cw, ch)
        scale = min(w / cw, h / ch)
        dw = cw * scale
        dh = ch * scale
        return QRectF((w - dw) * 0.5, (h - dh) * 0.5, dw, dh)

    def _map_point_to_normalized(self, pos: QPointF) -> tuple[float, float] | None:
        r = self._target_rect
        if r.width() <= 1 or r.height() <= 1:
            return None
        nx = (pos.x() - r.x()) / r.width()
        ny = (pos.y() - r.y()) / r.height()
        if nx < 0.0 or nx > 1.0 or ny < 0.0 or ny > 1.0:
            return None
        return (nx, ny)

    def paintEvent(self, _event) -> None:
        painter = QPainter(self)
        painter.fillRect(self.rect(), QColor(11, 13, 18))
        if self._canvas is not None and not self._canvas.isNull():
            self._target_rect = self._compute_target_rect()
            painter.setRenderHint(QPainter.RenderHint.SmoothPixmapTransform, True)
            painter.drawImage(self._target_rect, self._canvas)
        else:
            painter.setPen(QColor(148, 163, 184))
            painter.drawText(self.rect(), Qt.AlignmentFlag.AlignCenter, self._status_placeholder)
        painter.end()

    # ------------------------------------------------------------------
    # Mouse & Keyboard Input Forwarding
    # ------------------------------------------------------------------
    def mouseMoveEvent(self, event: QMouseEvent) -> None:
        mapped = self._map_point_to_normalized(event.position())
        if mapped is not None:
            self.transport.send_pointer_abs(mapped[0], mapped[1])
        event.accept()

    def mousePressEvent(self, event: QMouseEvent) -> None:
        self.setFocus()
        mapped = self._map_point_to_normalized(event.position())
        if mapped is not None:
            self.transport.send_pointer_abs(mapped[0], mapped[1], button=_qt_button_name(event.button()), action="down")
        event.accept()

    def mouseReleaseEvent(self, event: QMouseEvent) -> None:
        mapped = self._map_point_to_normalized(event.position())
        if mapped is not None:
            self.transport.send_pointer_abs(mapped[0], mapped[1], button=_qt_button_name(event.button()), action="up")
        else:
            self.transport.send_mouse_button(_qt_button_name(event.button()), "up")
        event.accept()

    def mouseDoubleClickEvent(self, event: QMouseEvent) -> None:
        mapped = self._map_point_to_normalized(event.position())
        if mapped is not None:
            self.transport.send_pointer_abs(mapped[0], mapped[1], button=_qt_button_name(event.button()), action="double_click")
        event.accept()

    def wheelEvent(self, event: QWheelEvent) -> None:
        delta = event.angleDelta()
        dx = float(delta.x()) / 3.0
        dy = float(delta.y()) / 3.0
        if abs(dx) > 0.1 or abs(dy) > 0.1:
            self.transport.send_scroll(dx, dy)
        event.accept()

    def event(self, ev: QEvent) -> bool:
        # Capture Tab / Shift+Tab inside remote canvas instead of moving Qt widget focus
        if ev.type() == QEvent.Type.KeyPress:
            ke = ev  # type: ignore[assignment]
            if isinstance(ke, QKeyEvent) and ke.key() in (Qt.Key.Key_Tab, Qt.Key.Key_Backtab):
                self.keyPressEvent(ke)
                return True
        return super().event(ev)

    def keyPressEvent(self, event: QKeyEvent) -> None:
        if event.key() == Qt.Key.Key_F11:
            # Let parent RemoteSessionWindow handle fullscreen toggle
            event.ignore()
            return
        txt = event.text()
        if txt and any(ord(c) > 127 for c in txt):
            self.transport.send_inject_text(txt, submit_enter=False)
            event.accept()
            return
        wire_key, mods = _qt_key_to_wire(event)
        if wire_key:
            self.transport.send_key(wire_key, mods, action="down")
        event.accept()

    def keyReleaseEvent(self, event: QKeyEvent) -> None:
        if event.key() == Qt.Key.Key_F11:
            event.ignore()
            return
        wire_key, mods = _qt_key_to_wire(event)
        if wire_key:
            self.transport.send_key(wire_key, mods, action="up")
        event.accept()

    def inputMethodEvent(self, event: QInputMethodEvent) -> None:
        committed = event.commitString()
        if committed:
            self.transport.send_inject_text(committed, submit_enter=False)
        event.accept()
