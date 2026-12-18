# Shadowsocks one-line deploy

Deploys a Shadowsocks server (`shadowsocks-libev`, `aes-256-gcm`) with Docker and prints a QR code for Shadowrocket.

## Deploy

```bash
git clone https://github.com/rexhanh/shadowsocks-deploy.git && cd shadowsocks-deploy && bash install.sh
```

The script will:

1. Install Docker, docker compose and `qrencode` if missing.
2. Ask whether to change the password/port. Answer **N** to keep the defaults (`8388` / `supersecurepassword`); answer **y** to set your own (blank password = random).
3. Start the container and open the port in ufw/firewalld if they're active.
4. Detect the server's public IP automatically and print a QR code. In Shadowrocket tap the scan icon (top-left) and scan it. The QR is also saved as `shadowsocks-qr.png`.

To put a domain or a specific IP in the QR instead, run `SERVER_ADDR=my.domain.com bash install.sh`.

Re-run `bash install.sh` any time to change settings or get the QR again.

> **Cloud VPS:** also open the port (TCP + UDP) in your provider's firewall / security group.
>
> **Security:** the default password is public in this repo. Change it for any internet-facing server.

## Manage

```bash
docker compose logs -f      # logs
docker compose down         # stop
```
