# muse-android

**English** · [繁體中文](#繁體中文)

Control an Android phone from a browser over your tailnet: live screen, touch, and two-way clipboard. The web UI listens only on a tailnet address, never on the public internet, and a keepalive reconnects adb to the phone on its own.

It is [NetrisTV/ws-scrcpy](https://github.com/NetrisTV/ws-scrcpy) plus three fixes and a small install kit:

| Fix | Why | Upstream PR |
|---|---|---|
| Clipboard on Android 11+ | scrcpy-server 1.19-ws8 calls `IClipboard` with Android 10 signatures, so the clipboard fails both ways on newer phones (`NoSuchMethodException`) | [NetrisTV/scrcpy#7](https://github.com/NetrisTV/scrcpy/pull/7) |
| Wait for the jar push to finish | the server was started when the push *began*; on a slow link the phone got a 0-byte jar (`ClassNotFoundException`) | [NetrisTV/ws-scrcpy#435](https://github.com/NetrisTV/ws-scrcpy/pull/435) |
| `host` option for the listen address | upstream always listens on every interface | [NetrisTV/ws-scrcpy#436](https://github.com/NetrisTV/ws-scrcpy/pull/436) |

The installer builds from [liyoungc/ws-scrcpy, branch `muse-android`](https://github.com/liyoungc/ws-scrcpy/tree/muse-android), which has all three fixes and the patched jar.

## Install

You need a Linux server with systemd on the same tailnet as the phone, plus Node.js 18+, git, python3, curl and unzip. The tailnet ACL must let the server open any TCP port on the phone (the keepalive needs this).

```bash
git clone https://github.com/liyoungc/muse-android.git
cd muse-android
LISTEN_HOST=<server tailnet IP> PHONE_IP=<phone tailnet IP> ./install.sh
```

Run it as a normal user; it uses sudo only to install the systemd units. It downloads adb (x86_64; on other architectures `apt install adb` first), clones and builds the fork, writes the config, and enables `ws-scrcpy.service` and `adb-keepalive.timer`. Optional: `PORT` (default 8000), `APP_DIR` (default `~/ws-scrcpy-app`), `SKIP_SYSTEMD=1`, `FULL_FEATURES=1`. By default the build leaves out adb shell, file listing and DevTools, so the web UI can only view and control the screen. It refuses `LISTEN_HOST=0.0.0.0`, because anyone who can reach the port can control the phone.

Pair once:

1. Phone: Settings › Developer options › Wireless debugging › on › *Pair device with pairing code*.
2. Server: `adb pair <phone IP>:<pairing port> <code>`
3. Server: run the keepalive command the installer prints. It finds the wireless-debugging port and switches the phone to the fixed port 5555.

Then open `http://<LISTEN_HOST>:8000/`.

## How the auto-reconnect works

The phone announces its adb port with mDNS, which Tailscale does not carry, so the server cannot see it. Instead `adb-keepalive.timer` runs `deploy/adb-keepalive.py` every minute:

1. If `PHONE_IP:5555` is connected, do nothing; otherwise reconnect once.
2. If that fails (for example `tcpip 5555` was reset by a reboot), scan the phone's TCP ports 30000–65535 (about 30 s) and try `adb connect` on each open one. The paired key gets in on the wireless-debugging port; the script then switches back to `tcpip 5555`. At most one scan every 5 minutes.
3. After a scan it restarts `ws-scrcpy.service` to clear the probe entries from the device list.

Test by hand: `PHONE_IP=<phone IP> FORCE_SCAN=1 python3 ~/ws-scrcpy-app/adb-keepalive.py`

## Known limits

- Over plain http, use the **H264 Converter** player. WebCodecs appears only on https or localhost (an SSH tunnel to localhost works). Broadway.js showed only a black screen in testing.
- Wireless debugging must stay on. Android may switch it off after a reboot or a Wi‑Fi change, and nothing on the server can turn it back on.
- Clipboard: phone → browser syncs automatically; browser → phone is sent when you paste in the stream page.
- The web UI itself has no login. Keep it on a tailnet you trust, or put the optional HTTPS proxy with a login page in front (see below).

## Optional: HTTPS, a login page and an iPhone home-screen app

Install with `LISTEN_HOST=127.0.0.1`, then put nginx on the tailnet address. `deploy/nginx-muse-android.conf` does three things:

- **HTTPS** with a certificate from a small local CA. HTTPS also makes the WebCodecs player available. Restrict the CA with a name constraint so that trusting it on your devices cannot be abused for other sites, and delete the CA key after issuing the server certificate:
  ```bash
  openssl req -x509 -newkey rsa:3072 -nodes -days 3650 -keyout ca.key -out ca.crt \
    -subj "/CN=muse-android local CA" -addext "basicConstraints=critical,CA:TRUE,pathlen:0" \
    -addext "keyUsage=critical,keyCertSign,cRLSign" -addext "nameConstraints=critical,permitted;IP:100.64.0.0/255.192.0.0"
  ```
  Apple devices: install the CA, then enable it under *Settings › General › About › Certificate Trust Settings* (Mac: Keychain Access › Always Trust).
- **A login page** (`deploy/login/`, a small Python service on 127.0.0.1:8099) instead of a basic-auth pop-up, so password managers can fill it. A correct password sets a 1-year cookie; nginx sends everyone without it to `/login`. The service reads two systemd credentials from `/etc/muse-android-login/` (root, mode 600): `token` (random, e.g. `openssl rand -hex 16`; the same value goes into nginx's `auth-cookie.conf`) and `password` (`user:pbkdf2_sha256$600000$<salt hex>$<hash hex>`). Ten wrong passwords in 10 minutes pause logins, and nginx rate-limits `/login`.
- **A PWA** (`deploy/pwa/`): nginx injects the manifest and Apple meta tags into the page. Replace `PHONE_IP` and `LISTEN_HOST` in `manifest.webmanifest`; its `start_url` opens the stream directly. On iPhone: Safari › Share › Add to Home Screen. The home-screen app keeps its own cookies, so it asks for the password once.
  A service worker (`sw.js`) shows `offline.html` when the server cannot be reached, which usually means Tailscale is off on the phone. Its button runs an iOS Shortcut named `Tailscale 連線` (create it with Tailscale's *Connect* action), and the page reloads by itself once the server answers again.

If nginx binds the tailnet IP, set `net.ipv4.ip_nonlocal_bind=1` so nginx still starts when Tailscale is not up yet.

## Repository layout

| Path | Contents |
|---|---|
| `install.sh` | installer |
| `deploy/adb-keepalive.py` | adb keepalive / port rediscovery |
| `deploy/templates/` | systemd unit templates |
| `deploy/nginx-muse-android.conf` | optional HTTPS proxy with login page and PWA |
| `deploy/login/` | login page service |
| `deploy/pwa/` | PWA manifest and icons |
| `patches/ws-scrcpy.patch` | the ws-scrcpy changes as a diff against upstream `cd6cea6` |
| `scrcpy-server/` | clipboard fix (`ClipboardManager.java`), `build.sh` that swaps that one class into the original jar without the Android SDK, the patched jar (sha256 `d2ae9562…72ac`) and the original (`752773d8…b17b`) |

Rebuild the jar: `JAVA_HOME=<JDK 17> scrcpy-server/build.sh`. The rebuilt dex disassembles identically to the shipped one, but its bytes and so the sha256 may differ.

## License

MIT for this repository's own scripts. The scrcpy-server jar and `ClipboardManager.java` derive from [Genymobile/scrcpy](https://github.com/Genymobile/scrcpy) via the NetrisTV fork and are under Apache License 2.0. See `LICENSE` and `NOTICE`.

---

## 繁體中文

讓你從瀏覽器透過 tailnet 操作一支 Android 手機：即時畫面、觸控、剪貼簿雙向同步。網頁介面只開在 tailnet 位址上，不對公網；另外有個 keepalive，會自己把 adb 接回手機。

底層是 [NetrisTV/ws-scrcpy](https://github.com/NetrisTV/ws-scrcpy)，加上三個修正和一組安裝工具：

| 修正 | 原因 | 上游 PR |
|---|---|---|
| Android 11 以上的剪貼簿 | scrcpy-server 1.19-ws8 用 Android 10 的 `IClipboard` 簽名，在新手機上兩個方向都會失敗（`NoSuchMethodException`） | [NetrisTV/scrcpy#7](https://github.com/NetrisTV/scrcpy/pull/7) |
| 等 jar 推送完成再啟動 | 原本推送一開始就啟動 server，網路慢時手機上拿到 0 byte 的 jar（`ClassNotFoundException`） | [NetrisTV/ws-scrcpy#435](https://github.com/NetrisTV/ws-scrcpy/pull/435) |
| 可指定監聽位址的 `host` 設定 | 原版一定開在所有網路介面 | [NetrisTV/ws-scrcpy#436](https://github.com/NetrisTV/ws-scrcpy/pull/436) |

安裝腳本會從 [liyoungc/ws-scrcpy 的 `muse-android` 分支](https://github.com/liyoungc/ws-scrcpy/tree/muse-android) build，這個分支已包含三個修正和修好的 jar。

## 安裝

需要一台有 systemd 的 Linux 伺服器，和手機在同一個 tailnet；並安裝 Node.js 18 以上、git、python3、curl、unzip。tailnet 的 ACL 要允許伺服器連手機的任意 TCP 埠（自動重連需要）。

```bash
git clone https://github.com/liyoungc/muse-android.git
cd muse-android
LISTEN_HOST=<伺服器的 tailnet IP> PHONE_IP=<手機的 tailnet IP> ./install.sh
```

用一般使用者執行，只有安裝 systemd 單元時才會用 sudo。腳本會下載 adb（x86_64；其他架構請先 `apt install adb`）、clone 並 build、寫設定檔，然後啟用 `ws-scrcpy.service` 和 `adb-keepalive.timer`。可選參數：`PORT`（預設 8000）、`APP_DIR`（預設 `~/ws-scrcpy-app`）、`SKIP_SYSTEMD=1`、`FULL_FEATURES=1`。預設 build 會拿掉 adb shell、檔案瀏覽和 DevTools，網頁只能看畫面、操作手機。它不接受 `LISTEN_HOST=0.0.0.0`，因為連得到這個埠的人就能操作手機。

第一次要配對：

1. 手機：設定 › 開發人員選項 › 無線偵錯 › 開啟 › 「使用配對碼配對裝置」。
2. 伺服器：`adb pair <手機 IP>:<配對埠> <配對碼>`
3. 伺服器：執行安裝腳本最後印出的 keepalive 指令，它會找到無線偵錯埠，並把手機切到固定的 5555。

之後開 `http://<LISTEN_HOST>:8000/` 即可。

## 自動重連怎麼運作

手機用 mDNS 廣播自己的 adb 埠，但 Tailscale 不轉送 mDNS，伺服器收不到。所以改由 `adb-keepalive.timer` 每分鐘跑一次 `deploy/adb-keepalive.py`：

1. `PHONE_IP:5555` 連著就什麼都不做，沒連著就重連一次。
2. 還是不行（例如手機重開機後 `tcpip 5555` 被重置），就掃手機 30000–65535 的 TCP 埠（約 30 秒），對開著的埠逐一試 `adb connect`。已配對的金鑰會在無線偵錯埠連上，接著切回 `tcpip 5555`。最多每 5 分鐘掃一次。
3. 掃描後會重開 `ws-scrcpy.service`，清掉裝置清單上試連留下的項目。

手動測試：`PHONE_IP=<手機 IP> FORCE_SCAN=1 python3 ~/ws-scrcpy-app/adb-keepalive.py`

## 已知限制

- 用 http 開時請選 **H264 Converter** 播放器。WebCodecs 只在 https 或 localhost 底下出現（用 SSH tunnel 連 localhost 可以）。Broadway.js 實測只有黑畫面。
- 手機的「無線偵錯」必須保持開啟。重開機或換 Wi‑Fi 後 Android 可能會自己關掉它，伺服器端打不開。
- 剪貼簿：手機複製會自動同步到瀏覽器；瀏覽器到手機要在串流頁面貼上才會送過去。
- 網頁本身沒有登入。請只放在你信任的 tailnet 上，或在前面加上選用的 HTTPS 代理和登入頁（見下）。

## 選用：HTTPS、登入頁、iPhone 桌面 App

用 `LISTEN_HOST=127.0.0.1` 安裝，再讓 nginx 在 tailnet 位址上提供服務。`deploy/nginx-muse-android.conf` 做三件事：

- **HTTPS**：憑證由自建的小 CA 簽發。改用 HTTPS 後，WebCodecs 播放器也會出現。CA 要加上 name constraint，只允許 tailnet 位址（指令見英文段），這樣裝置信任它之後，它也不能被拿去冒充其他網站。簽完伺服器憑證後，把 CA 私鑰刪掉。Apple 裝置要先安裝 CA，再到「設定 › 一般 › 關於本機 › 憑證信任設定」打開完整信任（Mac 則在鑰匙圈存取裡設成「永遠信任」）。
- **登入頁**（`deploy/login/`，一個在 127.0.0.1:8099 的 Python 小服務）：取代 basic auth 的彈出視窗，讓密碼管理軟體可以自動填。密碼正確後會發一張一年有效的 cookie；沒有這張 cookie 的請求，nginx 一律導到 `/login`。服務會從 `/etc/muse-android-login/`（root，權限 600）讀兩個 systemd credential：`token`（隨機值，例如 `openssl rand -hex 16`，nginx 的 `auth-cookie.conf` 也要填同一個值）和 `password`（格式 `user:pbkdf2_sha256$600000$<salt hex>$<hash hex>`）。10 分鐘內錯 10 次就暫停登入，nginx 也對 `/login` 做了限速。
- **PWA**（`deploy/pwa/`）：nginx 會把 manifest 和 Apple 的 meta 標籤塞進網頁。把 `manifest.webmanifest` 裡的 `PHONE_IP`、`LISTEN_HOST` 換成實際位址；`start_url` 會直接打開手機畫面。iPhone 上用 Safari › 分享 › 加入主畫面即可。桌面 App 的 cookie 跟 Safari 分開存，所以第一次打開要再登入一次。
  另有 service worker（`sw.js`）：連不到伺服器時（通常是手機的 Tailscale 沒開）會顯示 `offline.html`。頁面上的按鈕會執行名為「Tailscale 連線」的 iOS 捷徑（用 Tailscale 的「Connect」動作建立）；伺服器一恢復回應，頁面就會自動重新載入。

nginx 綁 tailnet IP 時，要設 `net.ipv4.ip_nonlocal_bind=1`，否則開機時 Tailscale 還沒起來，nginx 會啟動失敗。

## 檔案

| 路徑 | 內容 |
|---|---|
| `install.sh` | 安裝腳本 |
| `deploy/adb-keepalive.py` | adb 自動重連、找回無線偵錯埠 |
| `deploy/templates/` | systemd 單元範本 |
| `deploy/nginx-muse-android.conf` | 選用的 HTTPS 代理（含登入頁與 PWA） |
| `deploy/login/` | 登入頁服務 |
| `deploy/pwa/` | PWA 的 manifest 與圖示 |
| `patches/ws-scrcpy.patch` | 對上游 `cd6cea6` 的 ws-scrcpy 修改 |
| `scrcpy-server/` | 剪貼簿修正（`ClipboardManager.java`）、不需要 Android SDK、只替換那一個 class 的 `build.sh`、修好的 jar（sha256 `d2ae9562…72ac`）與原始 jar（`752773d8…b17b`） |

重建 jar：`JAVA_HOME=<JDK 17> scrcpy-server/build.sh`。重建出的 dex 反組譯後與附的完全相同，但位元組（因此 sha256）可能不同。

## 授權

本 repo 自己的腳本採 MIT。scrcpy-server jar 與 `ClipboardManager.java` 衍生自 [Genymobile/scrcpy](https://github.com/Genymobile/scrcpy)（經 NetrisTV fork），採 Apache License 2.0。詳見 `LICENSE` 與 `NOTICE`。
