"""Render the launcher artwork from SVG.

From the project root:
  python -m pip install Pillow resvg-py
  python assets/launcher/gen_layers.py
  dart run flutter_launcher_icons
"""
from copy import deepcopy
from io import BytesIO
from pathlib import Path
from xml.etree import ElementTree as ET

from PIL import Image
from resvg_py import svg_to_bytes

OUT = Path(__file__).resolve().parent
SVG_NS = "http://www.w3.org/2000/svg"
SIZE = 1024
# The wheel occupies 342/512 of its own SVG. Scale the art to keep the
# wheel at ~59% of the adaptive canvas, inside Android's 66/108 safe zone.
ART_SIZE = 896


def render(svg, size):
    png = svg_to_bytes(svg_string=ET.tostring(svg, encoding="unicode"),
                       width=size, height=size, skip_system_fonts=True)
    return Image.open(BytesIO(png)).convert("RGBA")


def center(image):
    canvas = Image.new("RGBA", (SIZE, SIZE))
    offset = (SIZE - ART_SIZE) // 2
    canvas.paste(image, (offset, offset))
    return canvas


ET.register_namespace("", SVG_NS)
icon = ET.parse(OUT / "icon.svg").getroot()
render(icon, 512).save(OUT.parent / "icon.png")

# Let Android mask the full-bleed gradient instead of baking rounded corners
# into the adaptive layers.
background = deepcopy(icon)
background.remove(background.find(f"{{{SVG_NS}}}g"))
background.find(f"{{{SVG_NS}}}rect").attrib.pop("rx")
render(background, SIZE).save(OUT / "background.png")

icon.remove(icon.find(f"{{{SVG_NS}}}rect"))
center(render(icon, ART_SIZE)).save(OUT / "foreground.png")

valve = ET.parse(OUT.parent / "valve.svg").getroot()
monochrome = Image.new("RGBA", (ART_SIZE, ART_SIZE), "white")
monochrome.putalpha(render(valve, ART_SIZE).getchannel("A"))
center(monochrome).save(OUT / "mono.png")
