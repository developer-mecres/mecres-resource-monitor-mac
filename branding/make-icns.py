# Builds a macOS .icns from one SVG (needs cairosvg). Usage: python3 branding/make-icns.py branding/signature-rings/svg/signature-rings-icon-macos.svg scripts/AppIcon.icns
import io, struct, sys, cairosvg
svg, out = sys.argv[1], sys.argv[2]
types = [(b'icp4', 16), (b'icp5', 32), (b'icp6', 64), (b'ic07', 128), (b'ic08', 256), (b'ic09', 512), (b'ic10', 1024),
         (b'ic11', 32), (b'ic12', 64), (b'ic13', 256), (b'ic14', 512)]
cache, body = {}, b''
for t, s in types:
    if s not in cache:
        cache[s] = cairosvg.svg2png(url=svg, output_width=s, output_height=s)
    d = cache[s]
    body += t + struct.pack('>I', len(d) + 8) + d
open(out, 'wb').write(b'icns' + struct.pack('>I', len(body) + 8) + body)
