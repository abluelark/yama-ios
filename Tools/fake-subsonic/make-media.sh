#!/bin/zsh
# Generates the fake server's audio and cover art into media/ (gitignored). Needs ffmpeg.
set -euo pipefail
cd "${0:A:h}"
mkdir -p media
cd media
tone() { ffmpeg -loglevel error -y -f lavfi -i "sine=frequency=$1:duration=$2" -ac 2 -c:a aac -b:a 96k -movflags +faststart "$3"; }
tone 330 600 station1.m4a
tone 262 900 station2.m4a
tone 440 20 song.m4a
python3 -I - <<'PY'
import struct, zlib
def png(name, rgb):
    raw = b''.join(b'\x00' + bytes(rgb) * 256 for _ in range(256))
    def chunk(kind, data): return struct.pack('>I', len(data)) + kind + data + struct.pack('>I', zlib.crc32(kind + data) & 0xffffffff)
    open(name, 'wb').write(b'\x89PNG\r\n\x1a\n' + chunk(b'IHDR', struct.pack('>IIBBBBB', 256, 256, 8, 2, 0, 0, 0)) + chunk(b'IDAT', zlib.compress(raw)) + chunk(b'IEND', b''))
png('cover1.png', (217, 77, 51)); png('cover2.png', (51, 128, 230)); png('cover3.png', (153, 77, 204))
PY
echo "Media written to $PWD"
