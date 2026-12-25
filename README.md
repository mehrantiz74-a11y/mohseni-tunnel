<div dir="rtl">

# محسنی تانل (Mohseni Tunnel)

اسکریپت نصب منو‌دار برای ساختن تونل بین **سرور ایران** (جایی که مشتری‌ها وصل می‌شوند) و **سرور خارج** (خروجی اینترنت).

- **مسیر اصلی:** تونل AmneziaWG (وایرگارد مبهم‌شده با بسته‌های junk، padding و هدرهای تصادفی). پورت‌های TCP با DNAT کرنل و بدون تغییر IP مشتری به سرور خارج فرستاده می‌شوند.
- **مسیر پشتیبان:** Backhaul با transport نوع `wssmux` روی TLS. سرور خارج خودش به سرور ایران وصل می‌شود.
- **تعویض خودکار:** روی سرور ایران، سرویس `mt-failover` هر ۲ ثانیه سلامت هر دو مسیر را چک می‌کند. بعد از ۲ خطای پشت سر هم به مسیر پشتیبان می‌رود و بعد از حدود ۳۰ ثانیه سلامت مسیر اصلی، برمی‌گردد.
- هیچ کلید، توکن یا IP واقعی داخل مخزن نیست. همه موقع نصب ساخته یا پرسیده می‌شوند.

## نصب یک‌خطی

روی **هر دو** سرور (Ubuntu 22.04 یا 24.04، با root):

```bash
bash <(curl -Ls https://raw.githubusercontent.com/mehrantiz74-a11y/mohseni-tunnel/main/install.sh)
```

بعد از نصب، دستور `mtunnel` منو را دوباره باز می‌کند.

## ترتیب نصب

1. روی **سرور خارج** منو را باز کنید و گزینه **۱ (نصب سرور خارج)** را بزنید. در پایان یک **کد اتصال** (یک خط base64) چاپ می‌شود. آن را کپی کنید.
2. روی **سرور ایران** منو را باز کنید و گزینه **۲ (نصب سرور ایران)** را بزنید و کد را بچسبانید. لازم نیست کلیدی را دستی کپی کنید.
3. اگر موقع نصب سرور خارج IP سرور ایران را وارد نکرده‌اید، روی سرور خارج از **ابزارها > تنظیم IP ایران** آن را وارد کنید تا مسیر پشتیبان فعال شود.
4. با گزینه **۳ (وضعیت)** روی هر دو سرور چک کنید که آخرین handshake تونل تازه باشد.

## گزینه‌های منوی اصلی

| گزینه | کار |
|---|---|
| 1) نصب سرور خارج | AmneziaWG و Backhaul را نصب می‌کند، کلیدها و تنظیمات مبهم‌سازی را می‌سازد، سمت خارج را راه می‌اندازد و کد اتصال را چاپ می‌کند. IP سرور ایران برای مسیر پشتیبان اختیاری پرسیده می‌شود. |
| 2) نصب سرور ایران | کد اتصال را می‌خواند، AmneziaWG و Backhaul را نصب می‌کند، فایروال و NAT و تعویض خودکار مسیر را راه می‌اندازد. برای احتیاط، اگر فایروال دسترسی را قطع کند، بعد از ۵ دقیقه برمی‌گردد. |
| 3) وضعیت | وضعیت سرویس‌ها، زمان آخرین handshake تونل، پینگ داخل تونل، مسیر فعال و لیست پورت‌ها را نشان می‌دهد. |
| 4) افزودن پورت | یک پورت (tcp یا udp یا هر دو) روی سرور ایران باز می‌کند و به پورتی روی سرور خارج می‌فرستد. روی هر دو سرور انجام دهید. |
| 5) حذف پورت | یک پورت فوروارد شده را حذف می‌کند. روی هر دو سرور انجام دهید. |
| 6) ری‌استارت | همه سرویس‌های تونل را دوباره راه می‌اندازد. اتصال‌ها چند ثانیه قطع می‌شوند. |
| 7) ابزارها | زیرمنوی ابزارها (پایین). |
| 8) حذف کامل | قبل از حذف پشتیبان می‌گیرد، بعد سرویس‌ها و تنظیمات تونل و قوانین فایروال آن را پاک می‌کند. |
| 0) خروج | خروج از منو. |

پورت‌های پیش‌فرض: TCP شماره 443، 2096، 80 و 8080 (هر کدام به همان پورت روی سرور خارج).

## زیرمنوی ابزارها

| گزینه | کار |
|---|---|
| 1) گزارش‌ها | آخرین گزارش‌های سرویس‌های تونل را نشان می‌دهد. |
| 2) تست پینگ و سرعت | پینگ داخل تونل، و با iperf3 سرعت بین دو سرور. اول روی سرور خارج اجرا کنید، بعد روی ایران. |
| 3) تعویض دستی مسیر | فقط روی ایران. مسیر را روی اصلی یا پشتیبان قفل می‌کند یا به حالت خودکار برمی‌گرداند. |
| 4) پشتیبان‌گیری | تنظیمات و کلیدها را در `/root/mohseni-tunnel-backups` ذخیره می‌کند. |
| 5) بازگردانی پشتیبان | یک پشتیبان قبلی را برمی‌گرداند و سرویس‌ها را دوباره راه می‌اندازد. |
| 6) تعویض کلیدها | فقط روی خارج. کلیدها و توکن‌ها را عوض می‌کند و کد اتصال جدید می‌دهد. |
| 7) وارد کردن کد اتصال جدید | فقط روی ایران. بعد از تعویض کلید، کد جدید را اعمال می‌کند و لیست پورت‌های ایران را نگه می‌دارد. |
| 8) تنظیم IP ایران | فقط روی خارج. IP سرور ایران را ثبت می‌کند تا مسیر پشتیبان فعال شود. |
| 9) نمایش دوباره کد اتصال | فقط روی خارج. کد اتصال فعلی را دوباره چاپ می‌کند. |
| 10) رله محلی روی ایران | اختیاری. اگر روی ایران یک رله محلی (مثلاً Xray برای Shadowsocks) دارید که خودش به سرور خارج وصل می‌شود، ترافیک آن را از pool بک‌هال و مسیر پشتیبان رد می‌کند. |
| 11) به‌روزرسانی اسکریپت | آخرین نسخه اسکریپت را از گیت‌هاب می‌گیرد. تنظیمات دست نمی‌خورند. |

## دستورهای بدون منو

```bash
sudo mtunnel status
sudo mtunnel install-foreign
sudo mtunnel install-iran '<کد اتصال>'
sudo mtunnel add-port
sudo mtunnel remove-port
sudo mtunnel restart
sudo mtunnel uninstall
```

با `--yes` سؤال‌ها با مقدار پیش‌فرض جواب داده می‌شوند.

## فایل‌ها

```
scripts/mohseni-tunnel.sh     اسکریپت اصلی منو
install.sh                    نصب یک‌خطی
```

روی سرور بعد از نصب:

```
/etc/mohseni-tunnel/tunnel.conf      تنظیمات و کلیدها (فقط root)
/etc/mohseni-tunnel/ports.list       لیست پورت‌ها
/etc/amnezia/amneziawg/awg0.conf     تنظیم تونل AmneziaWG
/etc/backhaul/                       تنظیم Backhaul
/usr/local/sbin/mohseni-tunnel       اسکریپت نصب‌شده (mtunnel)
/usr/local/sbin/mt-tun-fw            فایروال و NAT سرور ایران
/usr/local/sbin/mt-failover          تعویض خودکار مسیر
```

## نکته‌ها

- نصب روی سرور ایران جدول‌های `filter` و `nat` فایروال را با قوانین تونل جایگزین می‌کند. قبل از نصب یک نسخه از فایروال در `/root/mohseni-before-install-*` ذخیره می‌شود.
- UDP فقط از مسیر اصلی (AmneziaWG) رد می‌شود و مسیر پشتیبان ندارد.
- اگر SSH شما روی پورتی غیر از ۲۲ است، قبل از نصب ایران آن را در `mt-tun-fw` باز نگه دارید.

</div>

---

# Mohseni Tunnel (English)

Menu-driven installer for a tunnel between an **Iran server** (where clients connect) and a **foreign server** (the exit).

- **Primary path:** AmneziaWG (obfuscated WireGuard). TCP ports are forwarded with kernel DNAT, keeping the real client IP.
- **Fallback path:** Backhaul `wssmux` over TLS. The foreign server dials the Iran server.
- **Automatic failover:** on Iran, `mt-failover` checks both paths every 2 seconds, switches to fallback after 2 misses, and returns to primary after about 30 seconds of health.
- No keys, tokens or real IPs are stored in this repository.

## One-line install

On **both** servers (Ubuntu 22.04 / 24.04, as root):

```bash
bash <(curl -Ls https://raw.githubusercontent.com/mehrantiz74-a11y/mohseni-tunnel/main/install.sh)
```

After installation, `mtunnel` opens the menu again.

## Install order

1. On the **foreign** server choose **1 (install foreign server)**. Copy the base64 **connection code** printed at the end.
2. On the **Iran** server choose **2 (install Iran server)** and paste the code. No keys need to be copied by hand.
3. If you did not enter the Iran server IP during the foreign install, set it later with **Tools > set Iran IP** on the foreign server so the fallback path can connect.
4. Use **3 (status)** on both servers to confirm a recent tunnel handshake.

## Main menu

| Option | What it does |
|---|---|
| 1) Install foreign server | Installs AmneziaWG and Backhaul, generates keys and obfuscation parameters, starts the foreign side, prints the connection code. |
| 2) Install Iran server | Reads the connection code, installs AmneziaWG and Backhaul, sets up firewall, NAT and automatic failover. A safety timer reverts the firewall after 5 minutes if access is lost. |
| 3) Status | Shows services, last handshake, tunnel ping, active path and forwarded ports. |
| 4) Add port | Opens a port (tcp, udp or both) on Iran and forwards it to a port on the foreign server. Do it on both servers. |
| 5) Remove port | Removes a forwarded port. Do it on both servers. |
| 6) Restart | Restarts all tunnel services. Connections drop for a few seconds. |
| 7) Tools | Opens the tools submenu. |
| 8) Uninstall | Makes a backup, then removes tunnel services, settings and firewall rules. |
| 0) Exit | Leaves the menu. |

Default ports: TCP 443, 2096, 80, 8080 (each to the same port on the foreign server).

## Tools submenu

| Option | What it does |
|---|---|
| 1) Logs | Recent logs of the tunnel services. |
| 2) Ping / speed test | Tunnel ping and, with iperf3, throughput. Run on the foreign server first, then on Iran. |
| 3) Manual path switch | Iran only. Lock the path to primary or fallback, or return to automatic. |
| 4) Backup | Saves settings and keys to `/root/mohseni-tunnel-backups`. |
| 5) Restore | Restores a backup and restarts services. |
| 6) Rotate keys | Foreign only. Replaces keys and tokens and prints a new connection code. |
| 7) Import new connection code | Iran only. Applies a new code after key rotation and keeps Iran's port list. |
| 8) Set Iran IP | Foreign only. Stores the Iran server IP so the fallback path can connect. |
| 9) Show connection code | Foreign only. Prints the current connection code again. |
| 10) Local relay on Iran | Optional. Sends a local relay's upstream traffic (for example Xray Shadowsocks) through the Backhaul pool and the fallback path. |
| 11) Update script | Downloads the latest script from GitHub. Settings are kept. |

## Non-interactive commands

```bash
sudo mtunnel status
sudo mtunnel install-foreign
sudo mtunnel install-iran '<connection code>'
sudo mtunnel add-port
sudo mtunnel remove-port
sudo mtunnel restart
sudo mtunnel uninstall
```

`--yes` answers prompts with defaults.

## Notes

- Installing on Iran replaces the `filter` and `nat` firewall tables with the tunnel rules. The previous firewall is saved in `/root/mohseni-before-install-*`.
- UDP only uses the primary path (AmneziaWG); it has no fallback.
- If SSH listens on a port other than 22, keep that port open in `mt-tun-fw` before installing on Iran.

## License

MIT
