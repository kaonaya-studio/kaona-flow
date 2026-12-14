import base64
import ctypes
import os
import struct
import subprocess
import time
import zlib
from pathlib import Path
from typing import Any, Dict, Optional

from ctypes import wintypes

user32 = ctypes.windll.user32
gdi32 = ctypes.windll.gdi32

SRCCOPY = 0x00CC0020
CAPTUREBLT = 0x40000000

user32.GetDC.argtypes = [wintypes.HWND]
user32.GetDC.restype = wintypes.HDC
user32.ReleaseDC.argtypes = [wintypes.HWND, wintypes.HDC]
user32.ReleaseDC.restype = ctypes.c_int

gdi32.CreateCompatibleDC.argtypes = [wintypes.HDC]
gdi32.CreateCompatibleDC.restype = wintypes.HDC
gdi32.CreateCompatibleBitmap.argtypes = [wintypes.HDC, ctypes.c_int, ctypes.c_int]
gdi32.CreateCompatibleBitmap.restype = wintypes.HBITMAP
gdi32.SelectObject.argtypes = [wintypes.HDC, wintypes.HGDIOBJ]
gdi32.SelectObject.restype = wintypes.HGDIOBJ
gdi32.BitBlt.argtypes = [
    wintypes.HDC,
    ctypes.c_int,
    ctypes.c_int,
    ctypes.c_int,
    ctypes.c_int,
    wintypes.HDC,
    ctypes.c_int,
    ctypes.c_int,
    wintypes.DWORD,
]
gdi32.BitBlt.restype = wintypes.BOOL
gdi32.GetDIBits.argtypes = [
    wintypes.HDC,
    wintypes.HBITMAP,
    wintypes.UINT,
    wintypes.UINT,
    ctypes.c_void_p,
    ctypes.c_void_p,
    wintypes.UINT,
]
gdi32.GetDIBits.restype = ctypes.c_int
gdi32.DeleteObject.argtypes = [wintypes.HGDIOBJ]
gdi32.DeleteObject.restype = wintypes.BOOL
gdi32.DeleteDC.argtypes = [wintypes.HDC]
gdi32.DeleteDC.restype = wintypes.BOOL


class BITMAPINFOHEADER(ctypes.Structure):
    _fields_ = [
        ("biSize", ctypes.c_uint32),
        ("biWidth", ctypes.c_int32),
        ("biHeight", ctypes.c_int32),
        ("biPlanes", ctypes.c_uint16),
        ("biBitCount", ctypes.c_uint16),
        ("biCompression", ctypes.c_uint32),
        ("biSizeImage", ctypes.c_uint32),
        ("biXPelsPerMeter", ctypes.c_int32),
        ("biYPelsPerMeter", ctypes.c_int32),
        ("biClrUsed", ctypes.c_uint32),
        ("biClrImportant", ctypes.c_uint32),
    ]


def _png_chunk(tag: bytes, data: bytes) -> bytes:
    crc = zlib.crc32(tag + data) & 0xFFFFFFFF
    return struct.pack("!I", len(data)) + tag + data + struct.pack("!I", crc)


def _bgra_to_png_bytes(bgra_bytes: bytes, width: int, height: int) -> bytes:
    raw = bytearray(bgra_bytes)
    rows = bytearray()
    stride = width * 4
    for row_i in range(height):
        rows.append(0)  # PNG filter type 0 (None)
        row = raw[row_i * stride : (row_i + 1) * stride]
        rgb = bytearray(width * 3)
        rgb[0::3] = row[2::4]  # R
        rgb[1::3] = row[1::4]  # G
        rgb[2::3] = row[0::4]  # B
        rows.extend(rgb)

    ihdr = struct.pack("!IIBBBBB", width, height, 8, 2, 0, 0, 0)
    idat = zlib.compress(bytes(rows), 6)
    return (
        b"\x89PNG\r\n\x1a\n"
        + _png_chunk(b"IHDR", ihdr)
        + _png_chunk(b"IDAT", idat)
        + _png_chunk(b"IEND", b"")
    )


def run_windows_native_ocr(image_path: Path, timeout_sec: float = 3.5) -> str:
    """
    Runs Windows built-in WinRT `Windows.Media.Ocr.OcrEngine` on the captured PNG file
    to extract visible UI text, code lines, filenames, and error messages inside the
    selected Vision-Aware rectangle.
    """
    if not image_path.exists():
        return ""
    win_path = os.path.normpath(str(image_path.resolve())).replace("'", "''")
    ps_script = f"""
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Runtime.WindowsRuntime
$null = [Windows.Storage.StorageFile,Windows.Storage,ContentType=WindowsRuntime]
$null = [Windows.Storage.FileAccessMode,Windows.Storage,ContentType=WindowsRuntime]
$null = [Windows.Storage.Streams.IRandomAccessStream,Windows.Storage.Streams,ContentType=WindowsRuntime]
$null = [Windows.Media.Ocr.OcrEngine,Windows.Foundation,ContentType=WindowsRuntime]
$null = [Windows.Media.Ocr.OcrResult,Windows.Foundation,ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.BitmapDecoder,Windows.Foundation,ContentType=WindowsRuntime]
$null = [Windows.Graphics.Imaging.SoftwareBitmap,Windows.Foundation,ContentType=WindowsRuntime]
$null = [Windows.Globalization.Language,Windows.Foundation,ContentType=WindowsRuntime]

$asTaskGeneric = ([System.WindowsRuntimeSystemExtensions].GetMethods() | Where-Object {{ $_.Name -eq 'AsTask' -and $_.GetParameters().Count -eq 1 -and $_.GetParameters()[0].ParameterType.Name -like 'IAsyncOperation*' }})[0]
Function Await($WinRtTask, $ResultType) {{
    $asTask = $asTaskGeneric.MakeGenericMethod($ResultType)
    $netTask = $asTask.Invoke($null, @($WinRtTask))
    $netTask.Wait(2500) | Out-Null
    $netTask.Result
}}

$file = Await ([Windows.Storage.StorageFile]::GetFileFromPathAsync('{win_path}')) ([Windows.Storage.StorageFile])
$stream = Await ($file.OpenAsync([Windows.Storage.FileAccessMode]::Read)) ([Windows.Storage.Streams.IRandomAccessStream])
$decoder = Await ([Windows.Graphics.Imaging.BitmapDecoder]::CreateAsync($stream)) ([Windows.Graphics.Imaging.BitmapDecoder])
$bitmap = Await ($decoder.GetSoftwareBitmapAsync()) ([Windows.Graphics.Imaging.SoftwareBitmap])
$engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromUserProfileLanguages()
if (-not $engine) {{
    $engine = [Windows.Media.Ocr.OcrEngine]::TryCreateFromLanguage([Windows.Globalization.Language]::new('fr-FR'))
}}
$result = Await ($engine.RecognizeAsync($bitmap)) ([Windows.Media.Ocr.OcrResult])
$stream.Dispose()
foreach ($line in $result.Lines) {{
    Write-Output $line.Text
}}
"""
    try:
        creationflags = getattr(subprocess, "CREATE_NO_WINDOW", 0x08000000)
        res = subprocess.run(
            ["powershell.exe", "-NoProfile", "-NonInteractive", "-Command", ps_script],
            capture_output=True,
            text=True,
            encoding="utf-8",
            errors="ignore",
            timeout=timeout_sec,
            creationflags=creationflags,
        )
        lines = [ln.strip() for ln in (res.stdout or "").splitlines() if ln.strip()]
        return "\n".join(lines)
    except Exception:
        return ""


def capture_screen_rectangle(
    x: int,
    y: int,
    width: int,
    height: int,
    scale_factor: float = 1.0,
    save_dir: Optional[Path] = None,
    run_ocr: bool = True,
) -> Dict[str, Any]:
    """
    Captures the screen region (x, y, width, height) using Win32 GDI BitBlt in < 3 ms,
    saves a PNG file to `save_dir`, and optionally runs Windows native OCR on the region.
    """
    t0 = time.perf_counter()
    sf = max(1.0, float(scale_factor or 1.0))
    px_x = int(round(x * sf))
    px_y = int(round(y * sf))
    px_w = max(32, min(3840, int(round(width * sf))))
    px_h = max(32, min(2160, int(round(height * sf))))

    hdc_screen = user32.GetDC(0)
    if not hdc_screen:
        return {"ok": False, "error": "GetDC failed"}

    try:
        hdc_mem = gdi32.CreateCompatibleDC(hdc_screen)
        hbmp = gdi32.CreateCompatibleBitmap(hdc_screen, px_w, px_h)
        old_obj = gdi32.SelectObject(hdc_mem, hbmp)
        gdi32.BitBlt(hdc_mem, 0, 0, px_w, px_h, hdc_screen, px_x, px_y, SRCCOPY)

        bmi = BITMAPINFOHEADER(
            ctypes.sizeof(BITMAPINFOHEADER),
            px_w,
            -px_h,  # top-down DIB
            1,
            32,
            0,
            px_w * px_h * 4,
            0,
            0,
            0,
            0,
        )
        buf = ctypes.create_string_buffer(px_w * px_h * 4)
        gdi32.GetDIBits(hdc_mem, hbmp, 0, px_h, buf, ctypes.byref(bmi), 0)

        gdi32.SelectObject(hdc_mem, old_obj)
        gdi32.DeleteObject(hbmp)
        gdi32.DeleteDC(hdc_mem)
    finally:
        user32.ReleaseDC(0, hdc_screen)

    png_bytes = _bgra_to_png_bytes(buf.raw, px_w, px_h)
    png_b64 = base64.b64encode(png_bytes).decode("ascii")

    rel_path = None
    full_path: Optional[Path] = None
    if save_dir is not None:
        save_dir.mkdir(parents=True, exist_ok=True)
        ts_ms = int(time.time() * 1000)
        fname = f"vision_{ts_ms}.png"
        full_path = save_dir / fname
        full_path.write_bytes(png_bytes)
        rel_path = f"vision_captures/{fname}"

    ocr_text = ""
    if run_ocr and full_path is not None:
        ocr_text = run_windows_native_ocr(full_path)

    elapsed_ms = int((time.perf_counter() - t0) * 1000)
    return {
        "ok": True,
        "bounds": {"x": x, "y": y, "width": width, "height": height, "scale_factor": sf},
        "pixel_size": {"width": px_w, "height": px_h},
        "png_b64": png_b64,
        "image_rel_path": rel_path,
        "ocr_text": ocr_text,
        "capture_ms": elapsed_ms,
    }
