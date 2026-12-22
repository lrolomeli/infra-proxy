# infra-proxy

Stack compartido de reverse proxy para VPS con múltiples apps.

## Servicios

| Servicio | Descripción | Profile |
|----------|-------------|---------|
| **caddy** | Proxy inverso con SSL automático vía DNS-01 | siempre |
| **netdata** | Monitoreo del servidor (solo loopback) | `monitoring` |
| **cloudflared** | Tunnel para staging sin IP pública | `staging` |

## Requisitos

- Red Docker compartida (crear solo una vez por VPS):

  ```bash
  docker network create proxy-net
  ```

- Token de Cloudflare API con permisos **Zone → DNS → Edit** (para SSL wildcard en producción).

## Setup inicial

```bash
cp .env.example .env
# Edita .env según el entorno:
#   Producción → CLOUDFLARE_API_TOKEN (sin TUNNEL_TOKEN)
#   Staging    → TUNNEL_TOKEN (CLOUDFLARE_API_TOKEN no necesario)
```

Caddy detecta automáticamente el modo:
- **`TUNNEL_TOKEN` definido** → staging (`tls internal`, IP del cliente desde `X-Forwarded-For`)
- **`TUNNEL_TOKEN` vacío** → producción (certs reales vía DNS-01)

## Configuración de apps

El Caddyfile se genera automáticamente en el entrypoint desde las variables del `.env`.
Cada app necesita `DOMAIN` + al menos `BACKEND_HOST` o `FRONTEND_HOST`.

| Variable | Obligatoria | Genera |
|----------|-------------|--------|
| `DOMAIN` | ✅ Siempre | Dominio (wildcard `*.dominio` por defecto) y `www` |
| `BACKEND_HOST` + `BACKEND_PORT` | Solo si hay backend | Rutas `/api/*`, `/privacy*`, `/terms*` |
| `FRONTEND_HOST` + `FRONTEND_PORT` | Solo si hay frontend | Catch-all (todo lo demás) |

| Variable opcional | Efecto |
|-------------------|--------|
| `APP_N_WILDCARD=0` | No sirve `*.dominio` (solo dominio + `www`). Evita el cert wildcard y no expone subdominios |
| `APP_N_API_STRIP=0` | No recorta `/api` antes del backend. Necesario si el backend monta sus rutas bajo `/api` |
| `APP_N_HSTS_SUBDOMAINS=0` | HSTS sin `includeSubDomains` (si algún subdominio no se sirve por HTTPS/Caddy) |
| `APP_N_PERMISSIONS_POLICY` | `Permissions-Policy` por app. Por defecto `camera=(), geolocation=(), microphone=()` |

> **Sobre `/api`:** por defecto Caddy usa `handle_path`, que **elimina** el prefijo. Un request a `/api/auth/login` llega al backend como `/auth/login` (la convención de gs-ecom). Si la app espera `/api/auth/login` (como ecomdelivery), define `APP_N_API_STRIP=0`.

> **Sobre permisos del navegador:** por defecto todas las apps reciben
> `camera=(), geolocation=(), microphone=()`. Si una app usa la cámara, define
> `APP_N_PERMISSIONS_POLICY="camera=(self), geolocation=(), microphone=()"`.
> Es el caso de una SPA con escáner QR, por ejemplo Aytencargo Wallet.

```env
APPS=3

# backend + frontend
APP_1_DOMAIN=midominio.com
APP_1_BACKEND_HOST=gs-backend
APP_1_BACKEND_PORT=5000
APP_1_FRONTEND_HOST=gs-frontend
APP_1_FRONTEND_PORT=80

# backend only (todo lo demás da 404)
APP_2_DOMAIN=api-only.com
APP_2_BACKEND_HOST=api-backend
APP_2_BACKEND_PORT=8080

# frontend only (sin /api/*)
APP_3_DOMAIN=landing.com
APP_3_FRONTEND_HOST=landing-frontend
APP_3_FRONTEND_PORT=80
```

### Opciones globales

| Variable | Efecto |
|----------|--------|
| `CLOUDFLARE_API_TOKEN` | Habilita DNS-01 con Cloudflare (wildcard en producción) |
| `ACME_EMAIL` | Email para avisos de expiración de ACME |
| `ACME_CA` | CA de ACME (vacío = Let's Encrypt con fallback de Caddy) |
| `HTTP_BIND` / `HTTPS_BIND` | Interfaz donde se publican 80/443 (default `0.0.0.0`) |

En staging con IP pública, publica los puertos solo en loopback:

```env
HTTP_BIND=127.0.0.1
HTTPS_BIND=127.0.0.1
```

El token de Cloudflare **no** se escribe en el Caddyfile: se lee con `{env.CLOUDFLARE_API_TOKEN}` en runtime, así que no queda en disco ni en el autosave de `/config`.

## Seguridad

- Caddy corre con `cap_drop: ALL` + `NET_BIND_SERVICE` y `no-new-privileges`.
- Netdata escucha solo en `127.0.0.1:19999`. Accede por túnel SSH:

  ```bash
  ssh -L 19999:127.0.0.1:19999 user@server
  # luego abre http://127.0.0.1:19999
  ```

- Caddy agrega HSTS y headers de seguridad a todas las apps, y escribe access logs JSON a stderr (visibles con `docker compose logs caddy`).
- Los logs de contenedor rotan a 10 MB × 3 archivos.

### Backup

El volumen `caddy_data` contiene la cuenta ACME y las **claves privadas**. Respáldalo:

```bash
docker run --rm -v infra-proxy_caddy_data:/data -v "$PWD":/backup alpine \
  tar czf /backup/caddy_data-$(date +%F).tar.gz -C /data .
```

Sin ese volumen, Caddy re-emite todos los certificados al recrear el contenedor y puedes chocar con los rate limits de Let's Encrypt.

## Despliegue

### Producción (VPS con IP pública)

```bash
docker compose up -d --build
```

Caddy obtiene y renueva certificados wildcard reales vía DNS-01 de Cloudflare.

Con monitoreo:

```bash
docker compose --profile monitoring up -d --build
```

### Staging (VPS sin IP pública)

```bash
docker compose --profile staging up -d --build
```

Levanta Caddy + cloudflared. El tunnel se conecta a Cloudflare, que termina SSL en el edge.
Caddy usa `tls internal` automáticamente al detectar `TUNNEL_TOKEN`.

Configura el public hostname en **Cloudflare Zero Trust Dashboard** → Tunnels → `infra-proxy`:
- **Service**: `HTTPS` → `infra-proxy-caddy:443`
- **No TLS Verify**: activado (Caddy usa self-signed cert)

Con monitoreo:

```bash
docker compose --profile staging --profile monitoring up -d --build
```

## Agregar una app

1. La app debe tener una red externa compartida con Caddy. Por defecto puede
   usar `proxy-net`; si quieres aislarla del resto de apps, crea una red
   dedicada `edge-<app>`, conecta a ella solo los servicios públicos y añádela
   también a las redes de `caddy` en `docker-compose.yml`:

   ```yaml
   services:
     caddy:
       networks:
         - proxy-net
         - edge-niistmx

   networks:
     edge-niistmx:
       external: true
   ```

   Para conectar la red a Caddy sin reiniciarlo:
   `docker network connect infra-proxy-caddy edge-niistmx`.

2. Agrega un bloque `APP_N_*` en `.env` e incrementa `APPS`
3. Si el backend espera rutas bajo `/api`, define `APP_N_API_STRIP=0`
4. Si la app usa cámara (escáner QR), define
   `APP_N_PERMISSIONS_POLICY="camera=(self), geolocation=(), microphone=()"`
5. Regenera el Caddyfile recreando el contenedor (no hace falta rebuild):

```bash
docker compose up -d --force-recreate caddy
```

Si además cambiaste `proxy/entrypoint.sh`, agrega `--build` para reconstruir la
imagen:

```bash
docker compose up -d --build --force-recreate caddy
```

## Ayuda

```bash
docker compose logs -f                    # logs de todos los servicios
docker compose logs caddy -f              # logs solo de Caddy
docker compose --profile staging logs -f  # logs del tunnel
```
