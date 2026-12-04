from pathlib import Path

from PIL import Image

assets = Path(r"C:\Users\Loc\.cursor\projects\d-git-clone-sounds\assets")
repo = Path(r"d:\git clone\sounds")
brand = repo / "branding"
brand.mkdir(exist_ok=True)

app_src = Image.open(assets / "sounds_app_icon.jpg").convert("RGBA")
host_src = Image.open(assets / "sounds_host_icon.jpg").convert("RGBA")
splash_src = Image.open(assets / "sounds_splash_bg.jpg").convert("RGB")

app_src.resize((1024, 1024), Image.Resampling.LANCZOS).save(brand / "sounds_app_icon.png")
host_src.resize((1024, 1024), Image.Resampling.LANCZOS).save(brand / "sounds_host_icon.png")
splash_src.resize((1080, 1920), Image.Resampling.LANCZOS).save(brand / "sounds_splash_bg.png")


def fit_square(im: Image.Image, size: int) -> Image.Image:
    w, h = im.size
    side = min(w, h)
    left = (w - side) // 2
    top = (h - side) // 2
    im = im.crop((left, top, left + side, top + side))
    return im.resize((size, size), Image.Resampling.LANCZOS)


densities = {
    "mipmap-mdpi": 48,
    "mipmap-hdpi": 72,
    "mipmap-xhdpi": 96,
    "mipmap-xxhdpi": 144,
    "mipmap-xxxhdpi": 192,
}
res = repo / "mobile" / "android" / "app" / "src" / "main" / "res"
for folder, size in densities.items():
    out_dir = res / folder
    out_dir.mkdir(parents=True, exist_ok=True)
    icon = fit_square(app_src, size)
    icon.save(out_dir / "ic_launcher.png")
    icon.save(out_dir / "ic_launcher_round.png")
    fsize = int(108 * (size / 48))
    c = Image.new("RGBA", (fsize, fsize), (0, 0, 0, 0))
    inner_s = int(fsize * 0.72)
    inn = fit_square(app_src, inner_s)
    c.paste(inn, ((fsize - inner_s) // 2, (fsize - inner_s) // 2), inn)
    c.save(out_dir / "ic_launcher_foreground.png")

drawable = res / "drawable"
drawable.mkdir(parents=True, exist_ok=True)


def white_silhouette(im: Image.Image, size: int) -> Image.Image:
    """Status bar icon: white glyph on transparent background."""
    sq = fit_square(im, size).convert("RGBA")
    pixels = sq.load()
    out = Image.new("RGBA", (size, size), (0, 0, 0, 0))
    op = out.load()
    for y in range(size):
        for x in range(size):
            r, g, b, a = pixels[x, y]
            if a < 16:
                continue
            # Treat near-black as empty; keep bright/mid as white alpha.
            lum = (r + g + b) / 3
            if lum < 40:
                continue
            alpha = int(min(255, a * (lum / 255.0) * 1.4))
            if alpha < 8:
                continue
            op[x, y] = (255, 255, 255, alpha)
    return out


white_silhouette(app_src, 96).save(drawable / "ic_sounds_notification.png")
fit_square(app_src, 256).save(drawable / "splash_logo.png")

splash_dir = res / "drawable-nodpi"
splash_dir.mkdir(parents=True, exist_ok=True)
splash_src.resize((1080, 1920), Image.Resampling.LANCZOS).save(
    splash_dir / "splash_background.jpg", quality=88
)

flutter_assets = repo / "mobile" / "assets" / "branding"
flutter_assets.mkdir(parents=True, exist_ok=True)
fit_square(app_src, 512).save(flutter_assets / "app_icon.png")
splash_src.resize((1080, 1920), Image.Resampling.LANCZOS).save(
    flutter_assets / "splash_bg.jpg", quality=88
)


def save_ico(path: Path, src: Image.Image, sizes=(16, 24, 32, 48, 64, 128, 256)):
    imgs = [fit_square(src, s) for s in sizes]
    imgs[0].save(path, format="ICO", sizes=[(s, s) for s in sizes])


host_res = repo / "windows_host" / "Assets"
host_res.mkdir(parents=True, exist_ok=True)
save_ico(host_res / "app.ico", host_src)
fit_square(host_src, 256).save(host_res / "app.png")
save_ico(repo / "windows_driver" / "SoundsPhone.ico", host_src)
save_ico(brand / "sounds_host.ico", host_src)
save_ico(brand / "sounds_app.ico", app_src)

print("OK icons generated")
