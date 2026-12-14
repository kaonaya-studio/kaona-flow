import struct
import subprocess
import time
import winreg
from typing import Any, Dict, List, Optional

import sounddevice as sd


def inspect_windows_mmdevice_rate(target_substring: str = "M-Audio") -> Dict[str, Any]:
    """
    Reads Windows MMDevices Capture registry in read-only mode to inspect the active
    capture endpoint GUID, its current format sample rate (48000 Hz vs 44100 Hz),
    and whether the M-Audio AIR 192|4 is currently active (State=1) or unplugged/crashed on USB (State=4).
    """
    base_key_path = r"SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture"
    prop_device_desc = "{a45c254e-df1c-4efd-8020-67d146a850e0},2"
    prop_friendly_tag = "{b3f8fa53-0004-438e-9003-51a46e139bFC},6"
    prop_format = "{f19f064d-082c-4e27-bc73-6882a1bb8e4c},0"

    result: Dict[str, Any] = {
        "found": False,
        "maudio_present": False,
        "maudio_disconnected": False,
        "endpoint_guid": None,
        "name": None,
        "interface_name": None,
        "full_name": None,
        "sample_rate_hz": None,
        "bits_per_sample": None,
        "channels": None,
        "is_48k_optimal": True,
        "warning": None,
        "all_endpoints": [],
    }

    sub_low = (target_substring or "M-Audio").lower()
    if sub_low in ("auto", "default", ""):
        sub_low = "m-audio"

    try:
        with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, base_key_path, 0, winreg.KEY_READ) as capture_key:
            num_subkeys, _, _ = winreg.QueryInfoKey(capture_key)
            for i in range(num_subkeys):
                guid = winreg.EnumKey(capture_key, i)
                with winreg.OpenKey(capture_key, guid, 0, winreg.KEY_READ) as ep_key:
                    try:
                        state, _ = winreg.QueryValueEx(ep_key, "DeviceState")
                    except OSError:
                        continue

                    try:
                        with winreg.OpenKey(ep_key, "Properties", 0, winreg.KEY_READ) as prop_key:
                            desc = ""
                            iface = ""
                            try:
                                desc, _ = winreg.QueryValueEx(prop_key, prop_device_desc)
                            except OSError:
                                pass
                            try:
                                iface, _ = winreg.QueryValueEx(prop_key, prop_friendly_tag)
                            except OSError:
                                pass

                            combined = f"{desc} ({iface})".strip()
                            is_maudio = "m-audio" in combined.lower() or "air 192" in combined.lower()

                            if is_maudio and state != 1:
                                result["maudio_disconnected"] = True

                            # Record active (1) or notable known microphones (M-Audio, Bose, Realtek, NVIDIA)
                            if state == 1 or is_maudio or any(
                                k in combined.lower() for k in ("bose", "realtek", "nvidia broadcast")
                            ):
                                result["all_endpoints"].append(
                                    {
                                        "guid": guid,
                                        "name": desc or combined,
                                        "interface_name": iface,
                                        "full_name": combined,
                                        "state": state,
                                        "active": state == 1,
                                        "is_maudio": is_maudio,
                                    }
                                )

                            if state != 1:
                                continue

                            if is_maudio:
                                result["maudio_present"] = True
                                result["maudio_disconnected"] = False

                            if sub_low in combined.lower() or is_maudio or not result["found"]:
                                sample_rate = None
                                bits = None
                                channels = None
                                try:
                                    fmt_blob, _ = winreg.QueryValueEx(prop_key, prop_format)
                                    if isinstance(fmt_blob, bytes) and len(fmt_blob) >= 24:
                                        channels = struct.unpack_from("<H", fmt_blob, 10)[0]
                                        sample_rate = struct.unpack_from("<I", fmt_blob, 12)[0]
                                        bits = struct.unpack_from("<H", fmt_blob, 22)[0]
                                except OSError:
                                    pass

                                is_48k = (sample_rate in (48000, 96000, 192000)) if sample_rate else True
                                warning = None
                                if is_maudio and sample_rate and sample_rate not in (48000, 96000, 192000):
                                    warning = (
                                        f"Windows a mis l'entrée M-Audio en {sample_rate} Hz au lieu d'un multiple de 48 kHz (48 000 / 192 000 Hz). "
                                        "Kaona Speech synchronise et ré-échantillonne automatiquement."
                                    )

                                result.update(
                                    {
                                        "found": True,
                                        "endpoint_guid": guid,
                                        "name": desc or combined,
                                        "interface_name": iface,
                                        "full_name": combined,
                                        "sample_rate_hz": sample_rate,
                                        "bits_per_sample": bits,
                                        "channels": channels,
                                        "is_48k_optimal": is_48k,
                                        "warning": warning,
                                    }
                                )
                                if sub_low in combined.lower() or is_maudio:
                                    break
                    except OSError:
                        continue
    except Exception:
        pass

    if not result["maudio_present"] and result["maudio_disconnected"]:
        result["warning"] = (
            "Ta carte son M-Audio AIR 192|4 est actuellement déconnectée du bus USB Windows "
            "(erreur USB 'Device Descriptor Request Failed' ou câble/alimentation USB en veille). "
            "Débranche/rebranche le câble USB de la M-Audio (ou clique sur 'Réinitialiser le port USB M-Audio'), "
            "ou sélectionne un autre microphone ci-dessous."
        )
        result["is_48k_optimal"] = False

    return result


def list_input_devices(refresh_portaudio: bool = False) -> List[Dict[str, Any]]:
    """
    Lists active audio input devices without relying on volatile hashes.
    Deduplicates across HostAPIs (preferring Windows WASAPI, then MME/DirectSound)
    so the user gets a clean, readable list of microphones in the UI selector.
    """
    if refresh_portaudio:
        try:
            sd._terminate()
            sd._initialize()
        except Exception:
            pass

    devices = sd.query_devices()
    hostapis = sd.query_hostapis()
    default_in = sd.default.device[0]

    raw_inputs: List[Dict[str, Any]] = []

    for idx, dev in enumerate(devices):
        max_in = int(dev.get("max_input_channels", 0))
        if max_in <= 0:
            continue
        name = str(dev.get("name", "")).strip()
        if not name or name.lower() in ("microsoft sound mapper - input", "primary sound capture driver"):
            continue

        hostapi_idx = int(dev.get("hostapi", 0))
        hostapi_name = str(hostapis[hostapi_idx].get("name", "")) if hostapi_idx < len(hostapis) else ""

        # Skip raw WDM-KS kernel pins (they often lock exclusively or have truncated names)
        if "WDM-KS" in hostapi_name:
            continue

        is_maudio = ("m-audio" in name.lower() or "air 192" in name.lower() or "line 1/2" in name.lower())
        is_virtual = ("vb-audio" in name.lower() or "cable output" in name.lower() or "virtual" in name.lower())
        host_rank = 0 if "WASAPI" in hostapi_name.upper() else (1 if "DIRECTSOUND" in hostapi_name.upper() else 2)

        raw_inputs.append(
            {
                "index": idx,
                "name": name,
                "hostapi": hostapi_name,
                "channels": max_in,
                "default_samplerate": int(dev.get("default_samplerate", 48000)),
                "is_default": idx == default_in,
                "is_maudio": is_maudio,
                "is_virtual": is_virtual,
                "_rank": host_rank,
            }
        )

    # Sort so WASAPI comes first, M-Audio comes first, and deduplicate by base name
    raw_inputs.sort(key=lambda d: (0 if d["is_maudio"] else 1, d["_rank"], 0 if not d["is_virtual"] else 1))
    deduped: List[Dict[str, Any]] = []
    seen_keys = set()
    for item in raw_inputs:
        # Normalize truncated MME 31-char names against full WASAPI/DirectSound names
        norm_key = item["name"][:24].lower().strip()
        if norm_key in seen_keys:
            continue
        seen_keys.add(norm_key)
        clean_item = {k: v for k, v in item.items() if k != "_rank"}
        deduped.append(clean_item)

    return deduped


def resolve_best_input_device(
    preferred_substring: str = "M-Audio AIR 192",
    refresh_portaudio: bool = False,
) -> Dict[str, Any]:
    """
    Resolves the physical audio input dynamically using stable Windows aliases and substring matching.
    Priority:
      1. Exact user-selected microphone substring (`preferred_substring`)
      2. If 'Auto' or 'M-Audio', any active M-Audio AIR 192|4 device
      3. First available non-virtual physical microphone (Realtek, Bose, Webcam, etc.)
      4. Default Windows input (e.g. VB-Audio Cable if nothing else is plugged in)
    """
    inputs = list_input_devices(refresh_portaudio=refresh_portaudio)
    if not inputs:
        raise RuntimeError("Aucune entrée audio active détectée dans Windows.")

    sub_low = (preferred_substring or "M-Audio AIR 192").strip().lower()

    # 1. If user explicitly selected a specific device name in the dropdown, match it first
    if sub_low and sub_low not in ("auto", "default"):
        exact_matches = [d for d in inputs if sub_low in d["name"].lower() or d["name"].lower() in sub_low]
        if exact_matches:
            return exact_matches[0]

    # 2. M-Audio AIR 192|4 match
    maudio_matches = [d for d in inputs if d["is_maudio"]]
    if maudio_matches:
        return maudio_matches[0]

    # 3. Prefer a real physical microphone over VB-Audio Virtual Cable if available
    non_virtual = [d for d in inputs if not d.get("is_virtual")]
    if non_virtual:
        return non_virtual[0]

    # 4. Windows Default Input
    defaults = [d for d in inputs if d["is_default"]]
    if defaults:
        return defaults[0]

    return inputs[0]


def set_maudio_endpoint_samplerate(target_sr: int = 192000) -> bool:
    """
    Uses Windows COM `IPolicyConfig::SetDeviceFormat` (no Administrator privileges required)
    to synchronize the Shared Mode sample rate of both the active M-Audio AIR 192|4 Capture (`Line 1/2`)
    and Render (`Speakers`) endpoints to `target_sr` (e.g. 192000 Hz or 48000 Hz) so that
    `audiodg.exe` matches the hardware ASIO/USB crystal clock and never stalls at 0 callbacks.
    """
    try:
        import ctypes
        from ctypes import wintypes

        ole32 = ctypes.windll.ole32
        ole32.CoInitialize(None)

        class GUID(ctypes.Structure):
            _fields_ = [
                ("Data1", wintypes.DWORD),
                ("Data2", wintypes.WORD),
                ("Data3", wintypes.WORD),
                ("Data4", ctypes.c_ubyte * 8),
            ]

            @classmethod
            def from_str(cls, s: str) -> "GUID":
                g = cls()
                ole32.CLSIDFromString(ctypes.c_wchar_p(s), ctypes.byref(g))
                return g

        prop_device_desc = "{a45c254e-df1c-4efd-8020-67d146a850e0},2"
        prop_friendly_tag = "{b3f8fa53-0004-438e-9003-51a46e139bFC},6"
        prop_format = "{f19f064d-082c-4e27-bc73-6882a1bb8e4c},0"

        endpoints_to_update = []
        for flow_prefix, sub_path in (
            ("{0.0.1.00000000}.", r"SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Capture"),
            ("{0.0.0.00000000}.", r"SOFTWARE\Microsoft\Windows\CurrentVersion\MMDevices\Audio\Render"),
        ):
            with winreg.OpenKey(winreg.HKEY_LOCAL_MACHINE, sub_path, 0, winreg.KEY_READ) as k:
                n, _, _ = winreg.QueryInfoKey(k)
                for i in range(n):
                    g = winreg.EnumKey(k, i)
                    with winreg.OpenKey(k, g, 0, winreg.KEY_READ) as ek:
                        try:
                            st, _ = winreg.QueryValueEx(ek, "DeviceState")
                        except OSError:
                            continue
                        if st != 1:
                            continue
                        with winreg.OpenKey(ek, "Properties", 0, winreg.KEY_READ) as pk:
                            desc, iface = "", ""
                            try:
                                desc, _ = winreg.QueryValueEx(pk, prop_device_desc)
                            except OSError:
                                pass
                            try:
                                iface, _ = winreg.QueryValueEx(pk, prop_friendly_tag)
                            except OSError:
                                pass
                            combined = f"{desc} ({iface})".lower()
                            if "m-audio" in combined or "air 192" in combined:
                                fmt_blob, _ = winreg.QueryValueEx(pk, prop_format)
                                if isinstance(fmt_blob, bytes) and len(fmt_blob) >= 48:
                                    endpoints_to_update.append((f"{flow_prefix}{g}", fmt_blob[8:48]))

        if not endpoints_to_update:
            return False

        CLSID_PolicyConfigClient = GUID.from_str("{870af99c-171d-4f9e-af0d-e63df40c2bc9}")
        IID_IPolicyConfig = GUID.from_str("{f8679f50-850a-41cf-9c72-430f290290c8}")
        pPolicyConfig = ctypes.c_void_p()
        hr = ole32.CoCreateInstance(
            ctypes.byref(CLSID_PolicyConfigClient),
            None,
            1,
            ctypes.byref(IID_IPolicyConfig),
            ctypes.byref(pPolicyConfig),
        )
        if hr != 0 or not pPolicyConfig:
            return False

        vtable = ctypes.cast(
            ctypes.cast(pPolicyConfig, ctypes.POINTER(ctypes.c_void_p))[0],
            ctypes.POINTER(ctypes.c_void_p),
        )
        SetDeviceFormat = ctypes.WINFUNCTYPE(
            ctypes.c_long, ctypes.c_void_p, wintypes.LPCWSTR, ctypes.c_char_p, ctypes.c_char_p
        )(vtable[6])

        for dev_id, wf_raw in endpoints_to_update:
            wf_ba = bytearray(wf_raw)
            block_align = struct.unpack_from("<H", wf_ba, 12)[0] or 8
            struct.pack_into("<II", wf_ba, 4, int(target_sr), int(target_sr) * int(block_align))
            buf = ctypes.create_string_buffer(bytes(wf_ba))
            SetDeviceFormat(pPolicyConfig, dev_id, buf, None)
        return True
    except Exception:
        return False


def reset_maudio_usb_port_elevated() -> Dict[str, Any]:
    """
    Triggers an elevated Windows PnP USB device & ASMedia Root Hub restart for any crashed M-Audio AIR 192|4
    or 'Unknown USB Device (Device Descriptor Request Failed - Code 43)' port, then rescans PnP devices.
    """
    ps_script = (
        "$devs = Get-PnpDevice -PresentOnly | Where-Object { "
        "$_.FriendlyName -match 'M-Audio|AIR 192|Device Descriptor Request Failed' -or $_.InstanceId -match 'VID_0763|VID_0000' "
        "}; "
        "foreach ($d in $devs) { "
        "  pnputil /restart-device \"$($d.InstanceId)\"; "
        "  $parent = (Get-PnpDeviceProperty -InstanceId $d.InstanceId -KeyName 'DEVPKEY_Device_Parent' -ErrorAction SilentlyContinue).Data; "
        "  if ($parent) { pnputil /restart-device \"$parent\" } "
        "}; "
        "pnputil /scan-devices"
    )
    try:
        subprocess.run(
            [
                "powershell",
                "-NoProfile",
                "-Command",
                f"Start-Process powershell -Verb RunAs -WindowStyle Hidden -Wait -ArgumentList '-NoProfile -Command {ps_script}'",
            ],
            timeout=15,
            creationflags=0x08000000,
        )
        time.sleep(1.2)
        mm = inspect_windows_mmdevice_rate("M-Audio")
        return {"triggered": True, "maudio_present": mm.get("maudio_present", False), "mmdevice": mm}
    except Exception as e:
        return {"triggered": False, "error": str(e)}
