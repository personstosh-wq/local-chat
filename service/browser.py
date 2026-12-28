"""A text browser made for the model, not for eyes and a mouse (Dec 27 2026, an experiment).

A page is downloaded by this computer and turned into short plain text. Every link gets a number, like
"Tide tables [12]", so the model says "follow 12" and never has to copy an address. A long page comes in parts.
Each chat has its own browser: the page it is on, the pages before it, and its cookies, all in memory only.

What it will not do, on purpose: run scripts, log in, send a form that is not a plain search box, or open an
address on a private network (this computer, the house network, Tailscale). A site that refuses it is not retried
in disguise.

  python browser.py <address>      shows what the model would be given
"""
from __future__ import annotations

import http.client
import http.cookiejar
import ipaddress
import re
import socket
import sys
import urllib.error
import urllib.parse
import urllib.request
from html.parser import HTMLParser

AGENT = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) LocalChat/1.0"
MAX_BYTES = 3_000_000
MAX_LINKS = 400
MENU_LINKS = 40
FIELD_CHARS = 200        # the most the model may type into a search box
ALLOW_LOCAL = False      # the tests open a stand-in site on this computer; nothing else sets this

SKIP = {"script", "style", "noscript", "svg", "template", "iframe", "canvas", "object", "select", "button"}
BREAK = {"p", "div", "section", "article", "main", "header", "ul", "ol", "table", "tr", "blockquote", "pre", "dl",
         "dt", "dd", "form", "figure", "figcaption", "address", "hr", "br", "li", "h1", "h2", "h3", "h4", "h5", "h6"}
MENU = {"nav", "footer", "aside"}
TYPED = {"", "text", "search", "email", "url", "tel", "number"}


class BrowseError(Exception):
    """A page could not be opened; the message is plain and safe to show."""


def site(url: str) -> str:
    return urllib.parse.urlsplit(url).netloc.removeprefix("www.") or url[:40]


def as_link(url: str) -> str:
    return f"[{site(url)}]({url.replace('(', '%28').replace(')', '%29')})"


def check_public(url: str) -> None:
    """Refuses anything that is not an ordinary public web address."""
    try:
        u = urllib.parse.urlsplit(url)
        host, port = u.hostname, u.port
    except ValueError:
        raise BrowseError("that is not a web address") from None
    if u.scheme not in ("http", "https") or not host:
        raise BrowseError("only http and https addresses can be opened")
    if u.username or u.password:
        raise BrowseError("addresses with a login in them are not opened")
    if ALLOW_LOCAL:
        return
    try:
        found = socket.getaddrinfo(host, port or (443 if u.scheme == "https" else 80), type=socket.SOCK_STREAM)
    except OSError:
        raise BrowseError("that site's name could not be found") from None
    for f in found:
        ip = ipaddress.ip_address(f[4][0].split("%")[0])
        ip = getattr(ip, "ipv4_mapped", None) or ip
        if not ip.is_global:
            raise BrowseError("that address is on a private network, which this browser does not open")


def _connect(address, timeout=socket._GLOBAL_DEFAULT_TIMEOUT, source_address=None, **_):
    """Connects to the very address that was checked. The name is looked up once, here, so a site cannot give a
    public address to the check and a private one to the connection (found by the laptop's review, Dec 27 2026)."""
    host, port = address
    last = None
    for f in socket.getaddrinfo(host, port, type=socket.SOCK_STREAM):
        ip = ipaddress.ip_address(f[4][0].split("%")[0])
        if not ALLOW_LOCAL and not (getattr(ip, "ipv4_mapped", None) or ip).is_global:
            raise BrowseError("that address is on a private network, which this browser does not open")
        s = socket.socket(f[0], f[1], f[2])
        try:
            if timeout is not socket._GLOBAL_DEFAULT_TIMEOUT:
                s.settimeout(timeout)
            s.connect(f[4])
            return s
        except OSError as exc:
            last = exc
            s.close()
    raise last or OSError("no address")


class _Plain(http.client.HTTPConnection):
    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        self._create_connection = _connect


class _Locked(http.client.HTTPSConnection):
    def __init__(self, *a, **k):
        super().__init__(*a, **k)
        self._create_connection = _connect


class _Http(urllib.request.HTTPHandler):
    def http_open(self, req):
        return self.do_open(_Plain, req)


class _Https(urllib.request.HTTPSHandler):
    def https_open(self, req):
        return self.do_open(_Locked, req)


class _Guard(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        check_public(newurl)   # a public page must not send the browser somewhere private
        return super().redirect_request(req, fp, code, msg, headers, newurl)


def fetch(url: str, jar: http.cookiejar.CookieJar) -> tuple[str, str, str]:
    """Downloads one page. Returns (the address it ended at, "html" or "text", its text)."""
    check_public(url)
    # No proxy: the checks above are about where this computer itself connects.
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}), _Http(), _Https(), _Guard(),
                                         urllib.request.HTTPCookieProcessor(jar))
    req = urllib.request.Request(url, headers={"User-Agent": AGENT, "Accept": "text/html,text/plain;q=0.9",
                                               "Accept-Language": "en-US,en;q=0.8"})
    try:
        with opener.open(req, timeout=20) as r:
            kind = r.headers.get_content_type()
            if kind not in ("text/html", "text/plain", "application/xhtml+xml"):
                raise BrowseError(f"that address is a {kind} file, not a readable page")
            raw = r.read(MAX_BYTES)
            charset = r.headers.get_content_charset()
            final = r.geturl()
    except urllib.error.HTTPError as exc:
        if exc.code in (401, 403, 429, 451):
            raise BrowseError(f"the site refused this browser (error {exc.code}); it does not allow automated readers "
                              "or needs a login") from None
        raise BrowseError(f"the site answered with error {exc.code}") from None
    except BrowseError:
        raise
    except (OSError, ValueError):
        raise BrowseError("the page could not be reached") from None
    if not charset:
        m = re.search(rb"(?i)<meta[^>]+charset=[\"']?([\w-]+)", raw[:4000])
        charset = m.group(1).decode("ascii", "replace") if m else "utf-8"
    try:
        text = raw.decode(charset, errors="replace")
    except LookupError:
        text = raw.decode("utf-8", errors="replace")
    return final, "text" if kind == "text/plain" else "html", text


class _Reader(HTMLParser):
    """Turns a page's HTML into lines of text with numbered links."""

    def __init__(self, url: str):
        super().__init__(convert_charrefs=True)
        self.base = url
        self.here = url.split("#")[0]
        self.out: list[str] = []
        self.title = ""
        self.links: list[str] = []          # link n is links[n - 1]
        self.names: list[str] = []
        self.nums: dict[str, int] = {}
        self.menu: list[int] = []           # links in the site's menus and footer, shown apart
        self.forms: list[dict] = []
        self._skip = self._menu = self._pre = 0
        self._title = False
        self._a: list[str] | None = None
        self._href = ""
        self._form: dict | None = None

    def handle_starttag(self, tag, attrs):
        a = {k: (v or "") for k, v in attrs}
        if tag in SKIP:
            self._skip += 1
            return
        if self._skip:
            return
        if tag == "title":
            self._title = True
        elif tag == "base" and a.get("href"):
            self.base = urllib.parse.urljoin(self.base, a["href"])
        elif tag in MENU or a.get("role") == "navigation":
            self._menu += 1
            self._mtag = getattr(self, "_mtag", []) + [tag]
        elif tag == "a" and a.get("href") and self._a is None:
            try:
                href = urllib.parse.urljoin(self.base, a["href"].strip()).split("#")[0]
            except ValueError:
                href = ""
            if href.startswith(("http://", "https://")) and href != self.here:
                self._a, self._href = [], href
        elif tag == "img" and self._a is not None and a.get("alt") and not "".join(self._a).strip():
            self._a.append(a["alt"])
        elif tag == "form":
            self._form = {"action": a.get("action", ""), "method": (a.get("method") or "get").lower(), "hidden": [],
                          "field": "", "label": "", "login": False}
        elif tag in ("input", "textarea") and self._form is not None:
            kind = (a.get("type") or "").lower() if tag == "input" else ""
            name = a.get("name", "")
            if kind == "password":
                self._form["login"] = True
            elif kind == "hidden" and name:
                self._form["hidden"].append((name, a.get("value", "")))
            elif kind in TYPED and name and not self._form["field"]:
                self._form["field"] = name
                self._form["label"] = a.get("placeholder") or a.get("aria-label") or a.get("title") or name
        if tag == "pre":
            self._pre += 1
        if tag in BREAK and self._a is None and not self._menu:
            self.out.append("\n")
            if tag == "li":
                self.out.append("- ")
            elif tag[0] == "h" and tag[1:].isdigit():
                self.out.append("#" * min(int(tag[1]), 3) + " ")

    def handle_endtag(self, tag):
        if tag in SKIP:
            self._skip = max(0, self._skip - 1)
            return
        if self._skip:
            return
        if tag == "title":
            self._title = False
        elif self._menu and getattr(self, "_mtag", None) and self._mtag[-1] == tag:
            self._mtag.pop()
            self._menu -= 1
        elif tag == "a" and self._a is not None:
            name = " ".join("".join(self._a).split())[:120] or "link"
            n = self.nums.get(self._href)
            if n is None and len(self.links) < MAX_LINKS:
                self.links.append(self._href)
                self.names.append(name)
                n = self.nums[self._href] = len(self.links)
                if self._menu:
                    self.menu.append(n)
            if not self._menu:
                self.out.append(f"{name} [{n}]" if n else name)
            self._a = None
        elif tag == "form" and self._form is not None:
            f, self._form = self._form, None
            same = any(g["action"] == f["action"] and g["field"] == f["field"] for g in self.forms)
            if f["field"] and f["method"] == "get" and not f["login"] and not same and len(self.forms) < 4:
                self.forms.append(f)
        elif tag in ("td", "th") and self._a is None and not self._menu:
            self.out.append(" | ")
        if tag == "pre":
            self._pre = max(0, self._pre - 1)
        if tag in BREAK and self._a is None and not self._menu:
            self.out.append("\n")

    def handle_data(self, data):
        if self._skip:
            return
        if self._title:
            self.title += data
        elif self._a is not None:
            self._a.append(data)
        elif not self._menu:
            self.out.append(data if self._pre else data.replace("\n", " ").replace("\r", " "))


class Page:
    def __init__(self, url: str, kind: str, text: str, part_chars: int):
        self.url, self.links, self.names, self.menu, self.forms = url, [], [], [], []
        if kind == "html":
            r = _Reader(url)
            try:
                r.feed(text)
                r.close()
            except Exception:   # a page so broken the reader gave up: use what it had
                pass
            self.title = " ".join(r.title.split())[:150]
            self.links, self.names, self.menu, self.forms = r.links, r.names, r.menu, r.forms
            text = "".join(r.out)
        else:
            self.title = ""
        text = re.sub(r"[ \t\r\f\v\u00a0]+", " ", text)
        lines = [re.sub(r"(\s*\|)+\s*$", "", l).strip() for l in text.split("\n")]
        lines = [l for l in lines if l and l not in ("-", "|", "#", "##", "###")]
        lines = _gather(lines)
        if sum(len(l) for l in lines) < 80 and len(self.links) < 3:
            raise BrowseError("the page has almost no readable text. It is probably built by scripts, which this "
                              "browser does not run")
        if self.menu:
            shown = self.menu[:MENU_LINKS]
            lines.append("SITE MENU: " + " · ".join(f"{self.names[n - 1]} [{n}]" for n in shown))
        self.title = self.title or (lines[0][:100] if lines else site(url))
        self.parts: list[str] = []
        cur, size = [], 0
        for l in lines:
            while len(l) > part_chars:   # one very long line
                cut = l.rfind(" ", 0, part_chars)
                cut = cut if cut > part_chars // 2 else part_chars
                if cur:
                    self.parts.append("\n".join(cur))
                    cur, size = [], 0
                self.parts.append(l[:cut])
                l = l[cut:].strip()
            if size + len(l) > part_chars and cur:
                self.parts.append("\n".join(cur))
                cur, size = [], 0
            cur.append(l)
            size += len(l) + 1
        if cur:
            self.parts.append("\n".join(cur))
        self.at = 0   # the part being read
        self.read = {0}   # the parts the model has been shown


class Browser:
    """One chat's browser."""

    def __init__(self):
        self.jar = http.cookiejar.CookieJar()
        self.page: Page | None = None
        self.past: list[Page] = []
        self.part_chars = 3500

    # -- what the model is given
    def view(self) -> str:
        p = self.page
        n, i = len(p.parts), p.at
        head = [f"PAGE: {p.title}", f"ADDRESS: {p.url}",
                f"PART {i + 1} of {n}. A number in square brackets is a link: follow_link with that number opens it."]
        for k, f in enumerate(p.forms, 1):
            head.append(f'SEARCH BOX {k} on this page ("{f["label"][:60]}"): fill_form with form {k} and your words.')
        if p.menu and i == 0 and n > 1:
            head.append(f"The site's own menu links are listed in part {n}.")
        tail = (f"[The page continues. read_more shows part {i + 2} of {n}. find_on_page searches all of it.]"
                if i + 1 < n else "[End of the page.]")
        return "\n".join(head) + "\n--------\n" + p.parts[i] + "\n--------\n" + tail

    def _none(self) -> tuple[str, str]:
        return ("No page is open. Use open_page with an address from the search results or from me first.",
                "The model asked for a page step with no page open")

    def _go(self, url: str) -> None:
        final, kind, text = fetch(url, self.jar)
        page = Page(final, kind, text, self.part_chars)
        if self.page:
            self.past = (self.past + [self.page])[-8:]
        self.page = page

    # -- the steps. Each returns (text for the model, a line for the person watching)
    def open(self, url: str) -> tuple[str, str]:
        self._go(url)
        p = self.page
        return self.view(), f"Opened {as_link(p.url)}: {p.title[:80]} ({_parts(p)})"

    def follow(self, number) -> tuple[str, str]:
        if not self.page:
            return self._none()
        n = _number(number)
        p = self.page
        if not 1 <= n <= len(p.links):
            return (f"There is no link {number} on this page. Its links are numbered 1 to {len(p.links)}.",
                    f"The model asked for link {str(number)[:20]}, which is not on the page")
        name = p.names[n - 1]
        self._go(p.links[n - 1])
        q = self.page
        return self.view(), f'Followed link {n}, "{name[:60]}": {as_link(q.url)}: {q.title[:80]} ({_parts(q)})'

    def more(self, part=None) -> tuple[str, str]:
        if not self.page:
            return self._none()
        p = self.page
        want = _number(part) - 1 if part not in (None, "") else p.at + 1
        if not 0 <= want < len(p.parts):
            return (f"There is no such part. This page has {len(p.parts)} part{'s' if len(p.parts) != 1 else ''} and "
                    f"you have just read part {p.at + 1}.", "The model asked for a part the page does not have")
        p.at = want
        p.read.add(want)
        return self.view(), f"Read part {want + 1} of {len(p.parts)} of {as_link(p.url)}"

    def find(self, words: str) -> tuple[str, str]:
        if not self.page:
            return self._none()
        p = self.page
        words = " ".join(str(words).split())[:100]
        if not words:
            return "Say what to look for.", "The model searched the page for nothing"
        low = words.lower()
        bits = [w for w in low.split() if len(w) > 2] or [low]
        hits = []
        for exact in (True, False):
            for i, part in enumerate(p.parts):
                for line in part.split("\n"):
                    l = line.lower()
                    if (low in l) if exact else all(b in l for b in bits):
                        at = max(0, l.find(low if exact else bits[0]) - 120)
                        hits.append(f"part {i + 1}: {'...' if at else ''}{line[at:at + 320]}")
            if hits:
                break
        links = [f"{name} [{n}]" for n, name in enumerate(p.names, 1) if low in name.lower()][:8]
        if not hits and not links:
            return (f'Nothing on this page contains "{words}". Try one shorter word, or read_more.',
                    f'Looked for "{words}" on the page: nothing')
        out = [f'"{words}" on {p.title[:80]}:'] + hits[:8]
        if len(hits) > 8:
            out.append(f"({len(hits) - 8} more places; read_more with a part number shows one in full)")
        if links:
            out.append("Links with those words: " + " · ".join(links))
        return "\n".join(out), f'Looked for "{words}" on the page: {len(hits)} place{"s" if len(hits) != 1 else ""}'

    def back(self) -> tuple[str, str]:
        if not self.past:
            return "There is no earlier page to go back to.", "The model tried to go back with no earlier page"
        self.page = self.past.pop()
        return self.view(), f"Went back to {as_link(self.page.url)}"

    def fill(self, form, text: str) -> tuple[str, str]:
        if not self.page:
            return self._none()
        p = self.page
        k = _number(form) if form not in (None, "") else 1
        if not 1 <= k <= len(p.forms):
            return ("This page has no search box this browser can fill." if not p.forms else
                    f"There is no search box {form} here. This page has {len(p.forms)}."), \
                "The model tried to fill a form the page does not have"
        text = " ".join(str(text).split())[:FIELD_CHARS]
        if not text:
            return "Say what to type into the search box.", "The model filled a search box with nothing"
        f = p.forms[k - 1]
        try:
            u = urllib.parse.urlsplit(urllib.parse.urljoin(p.url, f["action"] or p.url))
        except ValueError:
            return "That search box could not be used.", "A search box had an address that could not be read"
        query = urllib.parse.urlencode(f["hidden"] + [(f["field"], text)])
        self._go(urllib.parse.urlunsplit((u.scheme, u.netloc, u.path, query, "")))
        q = self.page
        return self.view(), f'Typed "{text[:60]}" into the search box on {site(p.url)}: {as_link(q.url)} ({_parts(q)})'


_ONLY_LINK = re.compile(r"^(?:- )?([^\[\]]{1,70} \[\d+\])$")


def _gather(lines: list[str]) -> list[str]:
    """A run of lines that are each nothing but a link (a menu, a list of languages) becomes one line, and a very
    long run is cut short: those lists are what makes a page long without saying anything."""
    out, run = [], []

    def close():
        if len(run) < 4:
            out.extend(f"- {r}" for r in run)
        else:
            extra = f" · (and {len(run) - 20} more links like these; find_on_page finds one by name)" if len(run) > 20 else ""
            out.append("LINKS: " + " · ".join(run[:20]) + extra)
        run.clear()

    for l in lines:
        m = _ONLY_LINK.match(l)
        if m:
            run.append(m.group(1))
            continue
        close()
        out.append(l)
    close()
    return out


def _parts(p: Page) -> str:
    return f"{len(p.parts)} part{'s' if len(p.parts) != 1 else ''}, {len(p.links)} links"


def _number(x) -> int:
    m = re.search(r"\d+", str(x))
    return int(m.group()) if m else 0


def tidy(url: str) -> str:
    """An address in one spelling, to tell whether the model's is one it was given."""
    url = str(url).strip().strip("<>()[]\"'.,;")
    if not re.match(r"(?i)https?://", url):
        url = "https://" + url
    try:
        u = urllib.parse.urlsplit(url)
        host = (u.hostname or "").removeprefix("www.")
    except ValueError:
        return ""
    return f"{host}{':%d' % u.port if u.port else ''}{u.path.rstrip('/')}{'?' + u.query if u.query else ''}".lower()


def typed(text: str) -> list[str]:
    """Web addresses a person wrote in a message."""
    found = re.findall(r"(?i)\b(?:https?://|www\.)[^\s<>\"']+|\b[a-z0-9][a-z0-9-]*(?:\.[a-z0-9-]+)*\.[a-z]{2,}(?:/[^\s<>\"']*)?", text)
    return [f.rstrip(".,;:!?)]}") for f in found]


TOOLS = [
    {"type": "function", "function": {
        "name": "open_page",
        "description": "Open a web page and read it as plain text with numbered links. Use an address from the "
                       "search results or one I gave you.",
        "parameters": {"type": "object", "required": ["url"],
                       "properties": {"url": {"type": "string", "description": "the full address"}}}}},
    {"type": "function", "function": {
        "name": "follow_link",
        "description": "Open a link on the page you are reading, by its number in square brackets.",
        "parameters": {"type": "object", "required": ["number"],
                       "properties": {"number": {"type": "integer", "description": "the link's number, for example 12"}}}}},
    {"type": "function", "function": {
        "name": "read_more",
        "description": "Show the next part of the page you are reading, or the part whose number you give.",
        "parameters": {"type": "object", "properties": {"part": {"type": "integer", "description": "optional part number"}}}}},
    {"type": "function", "function": {
        "name": "find_on_page",
        "description": "Search the whole page you are reading for a word or short phrase.",
        "parameters": {"type": "object", "required": ["text"],
                       "properties": {"text": {"type": "string", "description": "the word or short phrase"}}}}},
    {"type": "function", "function": {
        "name": "go_back",
        "description": "Go back to the page you were reading before this one.",
        "parameters": {"type": "object", "properties": {}}}},
    {"type": "function", "function": {
        "name": "fill_form",
        "description": "Type words into a search box on the page you are reading and send it.",
        "parameters": {"type": "object", "required": ["text"],
                       "properties": {"form": {"type": "integer", "description": "the search box's number, usually 1"},
                                      "text": {"type": "string", "description": "the words to search for"}}}}},
]
NAMES = {t["function"]["name"] for t in TOOLS} | {"read_page"}
DOING = {"open_page": "Opening a page...", "read_page": "Opening a page...", "follow_link": "Following a link...",
         "read_more": "Reading on...", "find_on_page": "Looking on the page...", "go_back": "Going back...",
         "fill_form": "Typing into a search box..."}
RULES = (
    " You also have a small text browser. open_page opens a search result, or an address I gave you, and shows the "
    "page as plain text in parts. A number in square brackets after some words, like Tide tables [12], is a link: "
    "follow_link with 12 opens it. read_more shows the next part of a long page, find_on_page looks for a word in "
    "the whole page, go_back returns to the page before, and fill_form types into a search box on the page. Take "
    "one small step at a time, and stop and answer as soon as you have what you need. The browser does not run "
    "scripts or log in; if a page will not open, open another result that has the same information instead of "
    "giving up or sending me to the site. "
    "A search snippet is only a hint: open the page before you rely on it, and when the part you were shown does "
    "not hold the answer, use find_on_page or read_more before you answer. In your list of sources put only pages "
    "you opened; anything you took from a snippet alone, say so beside it. When I ask for a thorough or exhaustive "
    "answer, open every result that matters, one after another. Keep each source's own certainty: what it calls "
    "reported or unconfirmed stays that way. Put words in quotation marks only when they stand on the page "
    "exactly so.")


if __name__ == "__main__":
    b = Browser()
    try:
        print(b.open(sys.argv[1])[0])
        for step in sys.argv[2:]:
            print("\n=====", step)
            print((b.follow(step[1:]) if step[0] == "f" else b.more() if step == "more" else b.find(step))[0])
    except BrowseError as e:
        print("could not open:", e)
