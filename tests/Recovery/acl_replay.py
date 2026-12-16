"""Replay captured Windows owner/group/DACL classes on empty, newly created probes only."""
import argparse
import base64
import ctypes as ct
from ctypes import wintypes as win
import hashlib
import json
from pathlib import Path
import stat
import sys


def require(condition, message):
    if not condition:
        raise ValueError(message)


def run(manifest, digest, directory):
    require(sys.platform == "win32", "Windows is required")
    require(directory.is_absolute() and ".." not in directory.parts, "Supply a new absolute directory")
    require(not directory.exists() and directory.parent.is_dir(), "Use an empty workspace with a new child")
    for folder in directory.parents:
        require(not folder.lstat().st_file_attributes & stat.FILE_ATTRIBUTE_REPARSE_POINT, "Linked workspace")
    data = manifest.read_bytes()
    require(hashlib.sha256(data).hexdigest() == digest.lower(), "Descriptor manifest hash mismatch")
    records = json.loads(data)["classes"]
    require(0 < len(records) <= 256, "Unexpected number of security classes")
    adv = ct.WinDLL("advapi32", use_last_error=True)
    read = adv.GetFileSecurityW
    read.argtypes = [win.LPCWSTR, win.DWORD, ct.c_void_p, win.DWORD, ct.POINTER(win.DWORD)]
    write = adv.SetFileSecurityW
    write.argtypes = [win.LPCWSTR, win.DWORD, ct.c_void_p]
    text = adv.ConvertSecurityDescriptorToStringSecurityDescriptorW
    text.argtypes = [ct.c_void_p, win.DWORD, win.DWORD, ct.POINTER(ct.c_void_p), ct.c_void_p]
    free = ct.WinDLL("kernel32").LocalFree
    free.argtypes = [ct.c_void_p]

    def inspect(path):
        size = win.DWORD()
        buf = ct.create_string_buffer(131072)
        if not read(str(path), 7, buf, len(buf), ct.byref(size)):
            raise ct.WinError(ct.get_last_error())
        return buf.raw[:size.value]

    def sddl(raw):
        value = ct.c_void_p()
        if not text(raw, 1, 7, ct.byref(value), None):
            raise ct.WinError(ct.get_last_error())
        try:
            return ct.wstring_at(value)
        finally:
            free(value)

    directory.mkdir()
    checks = []
    for index, record in enumerate(records):
        path = directory / f"probe-{index}"
        require(record["kind"] in {"dir", "file"}, "Unknown object type")
        if record["kind"] == "dir":
            path.mkdir()
        else:
            path.touch(exist_ok=False)
        target = base64.b64decode(record["descriptor"], validate=True)
        require(len(target) >= 20 and target[0] == 1, "Expected a self-relative descriptor")
        # Validate offsets and lengths before using any Windows API on captured input.
        for i in (4, 8, 12, 16):
            start = int.from_bytes(target[i:i + 4], "little")
            if i == 12 and not start:
                continue
            require(20 <= start <= len(target) - 8 and start % 4 == 0, "Invalid descriptor offsets")
            size = 8 + 4 * target[start + 1] if i < 12 else int.from_bytes(target[start+2:start+4], "little")
            require(8 <= size <= len(target) - start, "Invalid descriptor field length")
        expected = sddl(target)
        initial = sddl(inspect(path))
        require(expected.partition("D:")[0] == initial.partition("D:")[0], "Owner or group differs. Stop before replay.")
        require("D:" in expected and "NO_ACCESS_CONTROL" not in expected, "A real DACL is required")
        # Never take ownership, change privileges or alter a pre-existing path.
        # NTFS preserves SE_DACL_AUTO_INHERITED on a direct assignment only
        # when the matching AUTO_INHERIT_REQ bit is supplied as well.
        pending = bytearray(target)
        if pending[3] & 4:
            pending[3] |= 1
        if not write(str(path), 4, bytes(pending)):
            raise ct.WinError(ct.get_last_error())
        observed = sddl(inspect(path))
        require(observed == expected, f"Security mismatch in probe {index}")
        checks.append(dict(kind=record["kind"], index=index, count=record["count"],
                           changed=observed != initial, match=True, sha256=hashlib.sha256(expected.encode()).hexdigest()))
    return checks


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("manifest", type=Path)
    parser.add_argument("sha256")
    parser.add_argument("directory", type=Path)
    args = parser.parse_args()
    print(json.dumps(run(args.manifest, args.sha256, args.directory)))
