#!/usr/bin/env python3
"""Login page for muse-android (sits behind nginx, listens on 127.0.0.1 only).

GET  /login   form a password manager can fill (username + current-password)
POST /login   check the password; on success set the login cookie and redirect back
GET  /logout  clear the cookie

Secrets come from systemd credentials ($CREDENTIALS_DIRECTORY):
  token     the cookie value nginx accepts (same value as in nginx's auth-cookie.conf)
  password  one line: <username>:pbkdf2_sha256$<iterations>$<salt hex>$<hash hex>
"""
import hashlib
import hmac
import html
import os
import time
import urllib.parse
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

CRED = os.environ["CREDENTIALS_DIRECTORY"]
TOKEN = open(os.path.join(CRED, "token")).read().strip()
USER, PWHASH = open(os.path.join(CRED, "password")).read().strip().split(":", 1)
COOKIE = "muse_android_auth"
MAX_AGE = 365 * 24 * 3600
TITLE = os.environ.get("APP_TITLE", "muse-android")
failures = []  # timestamps of recent failed logins


def check_password(pw):
    _, iters, salt, want = PWHASH.split("$")
    got = hashlib.pbkdf2_hmac("sha256", pw.encode(), bytes.fromhex(salt), int(iters)).hex()
    return hmac.compare_digest(got, want)


PAGE = """<!doctype html><html lang="zh-Hant"><head><meta charset="utf-8">
<meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="apple-mobile-web-app-capable" content="yes">
<link rel="manifest" href="/manifest.webmanifest"><link rel="apple-touch-icon" href="/pwa/icon-180.png">
<title>{title} 登入</title>
<style>
body{{margin:0;min-height:100vh;display:flex;align-items:center;justify-content:center;
background:#0f1630;color:#e8ecf6;font:16px -apple-system,system-ui,sans-serif}}
form{{width:min(320px,86vw);display:flex;flex-direction:column;gap:12px}}
h1{{font-size:22px;margin:0 0 8px;text-align:center}}
input{{font-size:17px;padding:12px;border-radius:10px;border:1px solid #3a4775;background:#18223f;color:#fff}}
button{{font-size:17px;padding:12px;border:0;border-radius:10px;background:#6fd3ff;color:#0f1630;font-weight:600}}
.err{{color:#ff8a8a;text-align:center;min-height:1.2em;margin:0}}
</style></head><body>
<form method="post" action="/login">
<h1>{title}</h1>
<input name="username" id="username" autocomplete="username" autocapitalize="none" placeholder="帳號" required value="{user}">
<input name="password" id="password" type="password" autocomplete="current-password" placeholder="密碼" required autofocus>
<input type="hidden" name="next" id="next" value="{next}">
<button type="submit">登入</button>
<p class="err">{err}</p>
</form>
<script>
if ('serviceWorker' in navigator) navigator.serviceWorker.register('/sw.js');
// ws-scrcpy routes by #fragment. nginx's redirect to /login keeps the fragment, so send it back after login.
var n=document.getElementById('next'); if(location.hash) n.value='/'+location.hash;
</script></body></html>"""


def safe_next(n):
    # only same-site paths: "/..." but not "//host"
    return n if n.startswith("/") and not n.startswith("//") and "\\" not in n else "/"


class H(BaseHTTPRequestHandler):
    def page(self, code, err="", nxt="/", user=""):
        body = PAGE.format(title=html.escape(TITLE), err=html.escape(err),
                           next=html.escape(nxt, quote=True), user=html.escape(user, quote=True)).encode()
        self.send_response(code)
        self.send_header("Content-Type", "text/html; charset=utf-8")
        self.send_header("Cache-Control", "no-store")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def redirect(self, to, cookie=None):
        self.send_response(303)
        self.send_header("Location", to)
        if cookie is not None:
            self.send_header("Set-Cookie", cookie)
        self.send_header("Content-Length", "0")
        self.end_headers()

    def do_GET(self):
        u = urllib.parse.urlsplit(self.path)
        if u.path == "/logout":
            return self.redirect("/login", f"{COOKIE}=; Path=/; Max-Age=0; Secure; HttpOnly; SameSite=Lax")
        return self.page(200)

    def do_POST(self):
        n = int(self.headers.get("Content-Length") or 0)
        f = urllib.parse.parse_qs(self.rfile.read(min(n, 8192)).decode(errors="replace"))
        user, pw = f.get("username", [""])[0], f.get("password", [""])[0]
        nxt = safe_next(f.get("next", ["/"])[0])
        now = time.time()
        failures[:] = [t for t in failures if now - t < 600]
        if len(failures) >= 10:  # 10 wrong tries in 10 minutes: pause everyone
            return self.page(429, "嘗試太多次，請 10 分鐘後再試。", nxt, user)
        if hmac.compare_digest(user, USER) and check_password(pw):
            failures.clear()
            return self.redirect(nxt, f"{COOKIE}={TOKEN}; Path=/; Max-Age={MAX_AGE}; Secure; HttpOnly; SameSite=Lax")
        failures.append(now)
        time.sleep(1)
        return self.page(401, "帳號或密碼不對。", nxt, user)

    def log_message(self, fmt, *args):
        if self.command == "POST":
            print(f"{self.command} {self.path} -> {args[1] if len(args) > 1 else ''}", flush=True)


if __name__ == "__main__":
    ThreadingHTTPServer(("127.0.0.1", int(os.environ.get("PORT", "8099"))), H).serve_forever()
