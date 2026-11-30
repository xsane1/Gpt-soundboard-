"""Fail a release when bundled 64-bit ELF load segments are not 16 KiB aligned."""
import struct
import sys
import zipfile

def verify(path):
    failures = []
    count = 0
    with zipfile.ZipFile(path) as archive:
        for name in archive.namelist():
            if not name.endswith(".so") or not any(
                "/" + abi + "/" in name for abi in ("arm64-v8a", "x86_64")
            ):
                continue
            count += 1
            data = archive.read(name)
            if data[:4] != b"\x7fELF" or data[4] != 2 or data[5] not in (1, 2):
                failures.append(name + ": invalid 64-bit ELF")
                continue
            order = "<" if data[5] == 1 else ">"
            header = struct.unpack_from(order + "16sHHIQQQIHHHHHH", data)
            phoff, phentsize, phnum = header[5], header[9], header[10]
            if phentsize < 56 or phoff + phentsize * phnum > len(data):
                failures.append(name + ": invalid program headers")
                continue
            loads = 0
            for i in range(phnum):
                p_type, _, offset, vaddr, _, _, _, align = struct.unpack_from(
                    order + "IIQQQQQQ", data, phoff + i * phentsize
                )
                if p_type == 1:
                    loads += 1
                    if align < 16384 or offset % 16384 != vaddr % 16384:
                        failures.append(f"{name}: PT_LOAD alignment {align}")
            if not loads:
                failures.append(name + ": no PT_LOAD segments")
    if not count:
        failures.append("No 64-bit native libraries found")
    if failures:
        raise SystemExit("\n".join(failures))
    print(f"{path}: {count} 64-bit libraries passed ELF 16 KiB alignment checks.")

for path in sys.argv[1:]:
    verify(path)
