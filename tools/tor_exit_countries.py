#!/usr/bin/env python3
"""Finds the Tor exits that aren't where Tor's country file says.

  tools/tor_exit_countries.py GEOIP netcore/exit_countries.txt

GEOIP is Tor's country file (tools/fetch_tor_assets.sh --geoip). Tor goes by it
alone, and for some exits it's wrong: in December 2026 almost half of what left
from "Hong Kong" really left from the United States. The network engine asks
about each exit itself (netcore/exit_check.go); this list saves it the known
wrong ones, and helps when nobody answers.

wrong:   it answers faster than light in a cable could come from there, or both
         other sources name another country.
unsure:  one of the two other sources names another country.

It connects once or a few times to the open port of every exit, so it needs
direct internet access, and it has to run in the United States, where GitHub's
machines are: from there a wrong place in Asia or Europe shows best. Run it with
Actions > Tor exit countries, and commit the file that it keeps.
"""
import bisect
import collections
import concurrent.futures
import csv
import datetime
import io
import ipaddress
import json
import math
import re
import socket
import sys
import time
import urllib.request

# A place in each country, for the shortest time an answer can take. Countries
# that aren't here, or that are too wide for one place, skip that check.
PLACES = """ae 25 55|al 41 20|am 40 44|ar -35 -58|at 48 16|au -34 151|az 40 50|ba 44 18|bd 24 90|be 51 4|bg 43 23
bh 26 50|by 54 28|ch 47 8|cl -33 -71|co 5 -74|cr 10 -84|cy 35 33|cz 50 14|de 51 9|dk 56 12|dz 37 3|ec 0 -78|ee 59 25
eg 30 31|es 40 -4|fi 60 25|fr 48 2|gb 52 -1|ge 42 45|gr 38 24|hk 22 114|hr 46 16|hu 47 19|id -6 107|ie 53 -6|il 32 35
in 19 73|iq 33 44|ir 36 51|is 64 -22|it 44 10|jo 32 36|jp 36 140|ke -1 37|kg 43 75|kh 12 105|kr 37 127|kw 29 48|kz 43 77
lb 34 35|lk 7 80|lt 55 25|lu 50 6|lv 57 24|ma 34 -7|md 47 29|me 42 19|mk 42 21|mn 48 107|mo 22 114|mt 36 14|mv 4 73
mx 21 -100|my 3 102|ng 6 3|nl 52 5|no 60 10|np 28 85|nz -37 175|pa 9 -80|pe -12 -77|ph 15 121|pk 25 67|pl 52 19|pt 39 -9
qa 25 51|ro 45 25|rs 45 20|sa 24 46|sc -5 55|se 58 15|sg 1 104|si 46 14|sk 48 18|th 14 100|tn 37 10|tr 41 29|tw 25 121
ua 50 28|uy -35 -56|uz 41 69|vn 16 107|za -30 26"""
PLACES = {p.split()[0]: tuple(map(float, p.split()[1:])) for p in re.split(r"[|\n]", PLACES)}

HEADER = """# Tor exits that aren't where Tor's country file says: address, the country it
# says, and "wrong" or "unsure".
# Made on {date} by tools/tor_exit_countries.py from {count} exits; don't
# change it by hand. After 180 days the engine no longer goes by it. Uses
# server-country of github.com/sapics/ip-location-db (public domain) and IP
# Geolocation by DB-IP (https://db-ip.com, CC BY 4.0).
"""


def get(url, timeout=120):
    request = urllib.request.Request(url, headers={"User-Agent": "tor-exit-countries"})
    return urllib.request.urlopen(request, timeout=timeout).read().decode()


def number(ip):
    return int(ipaddress.IPv4Address(ip))


class Table:
    """Countries by address range."""

    def __init__(self, rows):
        self.rows = sorted(rows)
        self.starts = [r[0] for r in self.rows]

    def __call__(self, ip):
        n = number(ip)
        i = bisect.bisect(self.starts, n) - 1
        if i >= 0 and self.rows[i][1] >= n and re.fullmatch("[A-Za-z]{2}", self.rows[i][2]):
            return self.rows[i][2].lower()
        return ""


def database(name):
    text = get(f"https://github.com/sapics/ip-location-db/releases/download/latest/{name}-ipv4.csv")
    return Table((number(a), number(b), c) for a, b, c in csv.reader(io.StringIO(text)))


def distance(a, b):
    """Kilometres between two places."""
    (x, p), (y, q) = [(math.radians(v[0]), math.radians(v[1])) for v in (a, b)]
    h = math.sin((x - y) / 2) ** 2 + math.cos(x) * math.cos(y) * math.sin((p - q) / 2) ** 2
    return 12742 * math.asin(min(1, math.sqrt(h)))


def shortest(here, country):
    """The least milliseconds an answer from the country takes: light in a cable
    does 100 km there and back in one, and a fifth off for the country's size."""
    return distance(here, PLACES[country]) / 100 * 0.8 if country in PLACES else 0


def answer_time(address):
    """Milliseconds until the exit accepts a connection, None if it doesn't."""
    best = None
    for _ in range(4):
        start = time.monotonic()
        try:
            socket.create_connection(address, 3).close()
        except OSError:
            continue
        took = (time.monotonic() - start) * 1000
        best = took if best is None else min(best, took)
    return best


def judge(country, others, took, least):
    """wrong, unsure or "" for an exit that Tor puts in country."""
    if took is not None and took < least:
        return "wrong"
    different = sum(1 for o in others if o and o != country)
    return "wrong" if different == 2 else "unsure" if different else ""


def main():
    geoip, out = sys.argv[1:]
    with open(geoip) as f:
        tor = Table((int(a), int(b), c) for a, b, c in (l.strip().split(",") for l in f if l[:1].isdigit()))
    sources = [database("server-country"), database("dbip-country")]
    relays = json.loads(get("https://onionoo.torproject.org/details?type=relay&running=true&flag=Exit"
                            "&fields=or_addresses,exit_probability"))["relays"]
    ports, share = {}, collections.Counter()
    for r in relays:
        ip, port = r["or_addresses"][0].rsplit(":", 1)
        ports[ip] = int(port)
        share[ip] += r.get("exit_probability", 0)
    if len(ports) < 500:
        sys.exit(f"Only {len(ports)} exits, that can't be all of them.")
    me = json.loads(get("https://ipinfo.io/json", 30))
    here = tuple(map(float, me["loc"].split(",")))
    if me["country"] != "US":
        sys.exit("This has to run in the United States.")
    with concurrent.futures.ThreadPoolExecutor(12) as pool:
        times = dict(zip(ports, pool.map(answer_time, ports.items())))

    lines, by_country, too_fast = [], collections.defaultdict(collections.Counter), 0
    for ip in sorted(ports, key=number):
        country = tor(ip)
        if not country:
            continue
        others = [s(ip) for s in sources]
        least = shortest(here, country)
        verdict = judge(country, others, times[ip], least)
        fast = times[ip] is not None and times[ip] < least
        too_fast += fast
        by_country[country][verdict or "good"] += share[ip]
        if verdict:
            lines.append(f"{ip} {country} {verdict}")
            took = "no answer" if times[ip] is None else f"{times[ip]:.0f} ms"
            print(f"{verdict:6} {country} {ip:15} others {others} {took}, at least {least:.0f} ms{' TOO FAST' if fast else ''}")
    # So many can't be wrong: this computer isn't where it seems to be.
    if too_fast > len(ports) / 20:
        sys.exit(f"{too_fast} of {len(ports)} exits answer too fast. Nothing was written.")
    print(f"\nFrom {me['city']}, {len(ports)} exits. Part of each country's traffic, in percent:")
    for country, parts in sorted(by_country.items()):
        total = sum(parts.values()) or 1
        print(country, " ".join(f"{k} {100 * v / total:.0f}" for k, v in sorted(parts.items())))
    with open(out, "w") as f:
        f.write(HEADER.format(date=datetime.date.today(), count=len(ports)) + "\n".join(lines) + "\n")


if __name__ == "__main__":
    main()
