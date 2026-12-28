#!/usr/bin/env python3
"""The made-up websites in the store screenshots, served over https.

  sites.py CERT KEY         serve them on 127.0.0.1:443 (needs root)
  sites.py --names          the host names, for the certificate and DNS
  sites.py --write FOLDER   write the pages as files, to look at them

Everything here is ours: no real site, brand, photo or person. The names end in
.example, which nobody can register. The pages ask for ads from a made-up ad
company whose addresses match EasyList's patterns, so what the app says it
blocked in a screenshot is what it did block.
"""
import http.server
import pathlib
import ssl
import sys

ADS = "cdn.sample-ads.example"
METRICS = "stats.sample-metrics.example"

STYLE = """
*{box-sizing:border-box;margin:0}
body{font:17px/1.55 Roboto,system-ui,sans-serif;color:#1d2a2c;background:#fff}
header{display:flex;justify-content:space-between;align-items:center;padding:14px 20px;font-weight:700;font-size:19px;color:VAR}
header span{font-size:14px;font-weight:500;color:#5a6b6e}
main{padding:0 20px 40px}
svg{display:block;width:100%;border-radius:14px}
.kicker{color:VAR;font-size:13px;font-weight:700;letter-spacing:.06em;text-transform:uppercase;margin-top:18px}
h1{font:700 28px/1.2 Georgia,'Noto Serif',serif;margin:6px 0 10px}
h2{font:700 21px/1.3 Georgia,'Noto Serif',serif;margin:22px 0 8px}
p{margin:0 0 14px}
.by{color:#5a6b6e;font-size:14px}
ul{padding-left:20px}
.row{display:flex;gap:14px;align-items:center;padding:12px 0;border-top:1px solid #e3e9e9}
.row svg{width:84px;flex:none;border-radius:10px}
.row b{display:block;line-height:1.3}
.row small{color:#5a6b6e}
"""

SEA = """<svg viewBox="0 0 370 210"><rect width="370" height="210" fill="#fbd9a5"/><circle cx="268" cy="84" r="34" fill="#fff3d6"/>
<path d="M0 118 60 74l44 30 52-48 70 62z" fill="#8fb9b4"/><path d="M150 118l74-40 60 34 40-18 46 24z" fill="#6ea29f"/>
<path d="M0 116h370v94H0z" fill="#1f7f8c"/><path d="M0 150q46-12 92 0t92 0 92 0 94 0v60H0z" fill="#176a77"/>
<path d="M112 138h132l-16 26H130z" fill="#fff"/><path d="M134 120h78v18h-78z" fill="#f3f6f6"/><path d="M178 98h16v22h-16z" fill="#e2703a"/>
<path d="M142 125h9v7h-9zm15 0h9v7h-9zm15 0h9v7h-9zm15 0h9v7h-9z" fill="#176a77"/>
<path d="M0 182q46-12 92 0t92 0 92 0 94 0v28H0z" fill="#115661"/></svg>"""
BOWL = """<svg viewBox="0 0 370 210"><rect width="370" height="210" fill="#f6e3d3"/><ellipse cx="185" cy="178" rx="120" ry="12" fill="#e3c7b0"/>
<path d="M75 96h220q-4 78-110 78T75 96z" fill="#c8553d"/><ellipse cx="185" cy="96" rx="110" ry="26" fill="#f2b134"/>
<circle cx="140" cy="94" r="12" fill="#5b8c5a"/><circle cx="190" cy="104" r="11" fill="#fff4dc"/><circle cx="232" cy="92" r="13" fill="#d9482b"/>
<circle cx="168" cy="84" r="8" fill="#d9482b"/><path d="M206 82q18-16 30-2-14 12-30 2z" fill="#3f7a4b"/>
<path d="M140 50q-10-14 0-26m45 26q-10-14 0-26m45 26q-10-14 0-26" stroke="#d8b79c" stroke-width="5" fill="none" stroke-linecap="round"/></svg>"""
BIRD = """<svg viewBox="0 0 370 210"><rect width="370" height="210" fill="#d9e8dc"/><path d="M0 170q90-40 190-10t180-20v70H0z" fill="#9dbf9f"/>
<path d="M30 140h310" stroke="#7a5a41" stroke-width="9" stroke-linecap="round"/><path d="M128 104q6-56 62-56 40 0 46 36l34 44-46-10q-22 24-58 18-34-6-38-32z" fill="#2f6f9f"/>
<path d="M136 112q22 30 62 22 20-6 24-22-46 14-86 0z" fill="#f0a35e"/><circle cx="160" cy="76" r="5" fill="#10222c"/><path d="M132 82l-26 6 25 8z" fill="#3a3a3a"/>
<path d="M176 134v8m18-8v8" stroke="#3a3a3a" stroke-width="4"/></svg>"""
BOOKS = """<svg viewBox="0 0 370 210"><rect width="370" height="210" fill="#e6e1f1"/><path d="M20 174h330v10H20z" fill="#8a6f58"/>
<path d="M50 60h30v114H50z" fill="#50448c"/><path d="M84 78h24v96H84z" fill="#d0457e"/><path d="M112 50h36v124h-36z" fill="#1f7f8c"/><path d="M152 88h22v86h-22z" fill="#f2b134"/>
<path d="M190 68l28-7 28 109-28 7z" fill="#c8553d"/><path d="M262 132h62v42h-62z" fill="#fff"/><path d="M293 132q-26-38 0-68 26 30 0 68z" fill="#5b8c5a"/></svg>"""

FERRY = """<p>The night boat leaves at nine, when the harbour lamps are lit and the last vans have been waved aboard. By ten the coast is a thin line of light, and there is nothing left to do but watch the water.</p>
<p>That is the point of going slowly. A flight takes fifty minutes and shows you a car park at each end. The ferry takes eleven hours and gives you a sunset, a night's sleep and a harbour at breakfast.</p>
<h2>Pack less than you think</h2>
<p>A warm layer, a book and something to share at the rail. Cabins are small, decks are windy, and the best seat is always the bench behind the funnel.</p>
<h2>Arrive early</h2>
<p>The town wakes with the boat. Follow the bakers, not the map, and you will have the sea wall to yourself until eight.</p>"""

# Host: its name, colour, a line beside the name, what the page shows.
SITES = {
    "tidelines.example": ("Tidelines", "#176a77", "Slow travel", "The night ferry is the best room in town", f"""{SEA}
<div class="kicker">Journeys</div><article><h1>The night ferry is the best room in town</h1><p class="by">By the Tidelines team, 6 minute read</p>{FERRY}</article>"""),
    "harbourkitchen.example": ("Harbour Kitchen", "#a8412b", "Recipes", "Tomato and coconut soup", f"""{BOWL}
<div class="kicker">Thirty minutes</div><h1>Tomato and coconut soup</h1><p>Bright, warm and made in one pot. Serves four.</p>
<h2>You need</h2><ul><li>800 g ripe tomatoes</li><li>1 tin coconut milk</li><li>2 cloves garlic</li><li>A thumb of ginger</li><li>Lime and basil</li></ul>"""),
    "fieldnotes.example": ("Field Notes", "#3b6b43", "Birds nearby", "Ten birds you can hear before breakfast", f"""{BIRD}
<div class="kicker">Listening</div><h1>Ten birds you can hear before breakfast</h1><p>Open a window at first light and count the voices. These are the easiest to learn.</p>
<div class="row">{BIRD}<div><b>Barn swallow</b><small>A quick, bubbling chatter</small></div></div>"""),
    "townlibrary.example": ("Town Library", "#50448c", "Open until 8", "New on the shelves this week", f"""{BOOKS}
<div class="kicker">This week</div><h1>New on the shelves this week</h1><p>Forty new titles, from sea stories to garden plans. Reserve one and pick it up tomorrow.</p>"""),
}

# Each matches a general pattern in EasyList, not a name.
REQUESTS = f"""<script async src="https://{ADS}/ads_controller.js"></script><script async src="https://{ADS}/adscontroller.js"></script>
<script async src="https://{ADS}/adswrapper.js"></script><script async src="https://{METRICS}/adstracking.js"></script>
<img src="https://{ADS}/ads/banners/top.png" alt="" hidden><img src="https://{ADS}/ads/banners/side.png" alt="" hidden>
<img src="https://{METRICS}/ads/spacer.gif" alt="" hidden>"""


def page(host):
    name, colour, line, title, body = SITES[host]
    return f"""<!DOCTYPE html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>{title}</title><link rel="icon" href="data:,"><style>{STYLE.replace('VAR', colour)}</style></head>
<body><header>{name}<span>{line}</span></header><main>{body}</main>{REQUESTS}</body></html>"""


class Handler(http.server.BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def do_GET(self):
        host = self.headers.get("Host", "").split(":")[0]
        found = host in SITES and self.path == "/"
        if not found:
            # The ad company's own requests show here if the app lets one through.
            print(f"GET {host}{self.path}", flush=True)
        data = page(host).encode() if found else b""
        self.send_response(200 if found else 404)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Content-Length", str(len(data)))
        self.end_headers()
        self.wfile.write(data)

    def log_message(self, *args):
        pass


def main():
    if sys.argv[1:] == ["--names"]:
        print("\n".join([*SITES, ADS, METRICS]))
    elif sys.argv[1:2] == ["--write"] and len(sys.argv) == 3:
        for host in SITES:
            pathlib.Path(sys.argv[2], f"{host}.html").write_text(page(host), encoding="utf-8")
    elif len(sys.argv) == 3:
        server = http.server.ThreadingHTTPServer(("127.0.0.1", 443), Handler)
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(sys.argv[1], sys.argv[2])
        server.socket = context.wrap_socket(server.socket, server_side=True)
        server.serve_forever()
    else:
        sys.exit(__doc__)


if __name__ == "__main__":
    main()
