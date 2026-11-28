"""Genera el logo original de Galería Infinite.

Ícono estilo iOS: "squircle" con degradado juvenil (rosa -> naranja -> violeta -> cian)
y un símbolo de infinito blanco con brillo. Diseño propio (no copia ningún logo existente).

Uso:  python make_logo.py <carpeta_salida>
"""
import math
import os
import sys

from PIL import Image, ImageDraw, ImageFilter

S = 1024  # resolución base


def lerp(a, b, t):
    return tuple(int(a[i] + (b[i] - a[i]) * t) for i in range(len(a)))


def gradient(size):
    """Degradado diagonal de 4 colores con un toque radial."""
    stops = [
        (0.00, (255, 79, 154)),   # rosa chicle
        (0.35, (255, 138, 61)),   # naranja mango
        (0.68, (138, 77, 255)),   # violeta eléctrico
        (1.00, (34, 211, 238)),   # cian
    ]
    img = Image.new("RGB", (size, size))
    px = img.load()
    for y in range(size):
        for x in range(size):
            t = (x * 0.55 + (size - y) * 0.45) / size
            t = max(0.0, min(1.0, t))
            for i in range(len(stops) - 1):
                if stops[i][0] <= t <= stops[i + 1][0]:
                    lt = (t - stops[i][0]) / (stops[i + 1][0] - stops[i][0])
                    c = lerp(stops[i][1], stops[i + 1][1], lt)
                    break
            # brillo radial arriba-izquierda
            d = math.hypot(x - size * 0.25, y - size * 0.2) / size
            glow = max(0.0, 0.35 - d) * 0.9
            px[x, y] = tuple(min(255, int(ch + (255 - ch) * glow)) for ch in c)
    return img


def squircle_mask(size, n=5.0):
    """Superelipse (forma de ícono de iOS)."""
    big = size * 4
    mask = Image.new("L", (big, big), 0)
    d = ImageDraw.Draw(mask)
    pts = []
    a = big / 2
    for i in range(720):
        th = 2 * math.pi * i / 720
        c, s = math.cos(th), math.sin(th)
        x = a + a * math.copysign(abs(c) ** (2 / n), c)
        y = a + a * math.copysign(abs(s) ** (2 / n), s)
        pts.append((x, y))
    d.polygon(pts, fill=255)
    return mask.resize((size, size), Image.LANCZOS)


def infinity_points(cx, cy, w, h, steps=1200):
    """Lemniscata de Bernoulli."""
    pts = []
    for i in range(steps + 1):
        t = 2 * math.pi * i / steps
        den = 1 + math.sin(t) ** 2
        x = cx + w * math.cos(t) / den
        y = cy + h * math.sin(t) * math.cos(t) / den
        pts.append((x, y))
    return pts


def draw_infinity(size, stroke, color, scale=4):
    big = size * scale
    layer = Image.new("RGBA", (big, big), (0, 0, 0, 0))
    d = ImageDraw.Draw(layer)
    pts = infinity_points(big / 2, big / 2, big * 0.33, big * 0.42)
    r = stroke * scale / 2
    for x, y in pts:
        d.ellipse((x - r, y - r, x + r, y + r), fill=color)
    return layer.resize((size, size), Image.LANCZOS)


def make_icon(size=S, with_bg=True):
    base = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    if with_bg:
        g = gradient(size).convert("RGBA")
        base.paste(g, (0, 0), squircle_mask(size))
    stroke = size * 0.105
    # sombra suave
    shadow = draw_infinity(size, stroke, (60, 0, 90, 140))
    shadow = shadow.filter(ImageFilter.GaussianBlur(size * 0.025))
    base.alpha_composite(shadow, (0, int(size * 0.018)))
    # infinito blanco
    inf = draw_infinity(size, stroke, (255, 255, 255, 255))
    base.alpha_composite(inf)
    # brillo interior (degradado sutil en el trazo)
    hl = draw_infinity(size, stroke * 0.38, (255, 240, 250, 120))
    base.alpha_composite(hl, (int(-size * 0.006), int(-size * 0.012)))
    # destellos
    d = ImageDraw.Draw(base)
    for (fx, fy, fr) in [(0.78, 0.22, 0.035), (0.84, 0.31, 0.018), (0.2, 0.8, 0.02)]:
        cx, cy, r = size * fx, size * fy, size * fr
        d.polygon([(cx, cy - r * 2), (cx + r * 0.45, cy - r * 0.45), (cx + r * 2, cy), (cx + r * 0.45, cy + r * 0.45),
                   (cx, cy + r * 2), (cx - r * 0.45, cy + r * 0.45), (cx - r * 2, cy), (cx - r * 0.45, cy - r * 0.45)],
                  fill=(255, 255, 255, 230))
    if with_bg:
        # recorte final a la forma
        alpha = squircle_mask(size)
        base.putalpha(Image.composite(base.getchannel("A"), Image.new("L", (size, size), 0), alpha))
    return base


def main():
    out = sys.argv[1] if len(sys.argv) > 1 else "."
    os.makedirs(out, exist_ok=True)
    icon = make_icon()
    icon.save(os.path.join(out, "logo_1024.png"))
    for s in (512, 256, 192, 128, 96, 64, 48, 32, 16):
        icon.resize((s, s), Image.LANCZOS).save(os.path.join(out, f"logo_{s}.png"))
    # Fondo cuadrado completo (para íconos adaptativos de Android)
    g = gradient(S).convert("RGBA")
    g.save(os.path.join(out, "adaptive_background.png"))
    # Primer plano adaptativo: infinito dentro de la zona segura (66%)
    fg_full = make_icon(S, with_bg=False)
    fg = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    small = fg_full.resize((int(S * 0.62), int(S * 0.62)), Image.LANCZOS)
    fg.alpha_composite(small, ((S - small.width) // 2, (S - small.height) // 2))
    fg.save(os.path.join(out, "adaptive_foreground.png"))
    # Monocromo (íconos temáticos Android 13+)
    mono = Image.new("RGBA", (S, S), (0, 0, 0, 0))
    m = draw_infinity(int(S * 0.62), S * 0.62 * 0.105, (255, 255, 255, 255))
    mono.alpha_composite(m, ((S - m.width) // 2, (S - m.height) // 2))
    mono.save(os.path.join(out, "adaptive_monochrome.png"))
    # .ico multi-tamaño para Windows
    icon.save(os.path.join(out, "app_icon.ico"), sizes=[(256, 256), (128, 128), (64, 64), (48, 48), (32, 32), (16, 16)])
    print("Logo generado en", out)


if __name__ == "__main__":
    main()
