# infra-proxy

Punto único de proxy inverso para un VPS con varias apps.

- **Caddy oficial** (`caddy:2.11.9-alpine`) escucha en `80/443`.
- La configuración vive en archivos versionados: `Caddyfile` + `conf.d/*.caddy`.
- Cada app usa su propia red Docker externa `edge-<app>`.
- El proxy se conecta a las redes `edge-*` de las apps que sirve.
- No se usa wildcard ni plugin DNS: cada dominio se declara explícitamente y
  Caddy obtiene su certificado con HTTP-01/TLS-ALPN-01.
- Los cambios de rutas se aplican con `./reload.sh` sin recrear Caddy.

## Servicios

| Servicio | Descripción | Profile |
|----------|-------------|---------|
| **caddy** | Proxy inverso con SSL automático | siempre |
| **netdata** | Monitoreo del servidor (solo loopback) | `monitoring` |

## Requisitos

- Docker Engine + Docker Compose.
- Puertos `80` y `443` accesibles desde Internet (TCP y, opcionalmente, UDP
  para HTTP/3).
- Registros DNS `A`/`AAAA` de cada dominio concreto apuntando al VPS.
- Una red externa por app, por ejemplo:

  ```bash
  docker network create edge-niistmx
  ```

## Configuración

```bash
cp .env.example .env
```

Variables disponibles:

| Variable | Efecto |
|----------|--------|
| `HTTP_BIND` | Interfaz donde se publica el puerto 80 (default `0.0.0.0`) |
| `HTTPS_BIND` | Interfaz donde se publica el puerto 443 (default `0.0.0.0`) |

`Caddyfile` importa todos los archivos de `conf.d/`:

```caddyfile
import /etc/caddy/conf.d/*.caddy
```

## Estructura

```text
.
├── Caddyfile
├── conf.d/
│   ├── aytencargo-catalogo.caddy
│   ├── aytencargo-keycloak.caddy
│   ├── aytencargo-restaurante.caddy
│   ├── aytencargo-store.caddy
│   ├── aytencargo-wallet.caddy
│   ├── aytencargo-web.caddy
│   ├── niistmx.caddy
├── docker-compose.yml
├── reload.sh
└── config/netdata.conf
```

Cada app tiene su bloque en `conf.d/<app>.caddy` y su red `edge-<app>`.

## Agregar una app

1. En el proyecto de la app, crea una red externa dedicada y conecta a ella
   solo los servicios públicos (frontend/API). Los servicios internos
   (base de datos, worker, caché) deben quedar en la red interna del proyecto.

2. Crea el bloque de Caddy en `conf.d/<app>.caddy` con los dominios concretos
   y los `reverse_proxy` hacia los nombres de servicio de la app.

3. Añade la red `edge-<app>` al servicio `caddy` en `docker-compose.yml`:

   ```yaml
   services:
     caddy:
       networks:
         - edge-niistmx
         - edge-otra-app

   networks:
     edge-niistmx:
       external: true
     edge-otra-app:
       external: true
   ```

4. Si el proxy ya está corriendo, puedes conectar la red en caliente:

   ```bash
   docker network connect infra-proxy-caddy edge-otra-app
   ```

5. Añade el bloque en `conf.d/` y recarga:

   ```bash
   ./reload.sh
   ```

6. Actualiza el `docker-compose.yml` para que la nueva red se conserve en el
   próximo reinicio o recreación de Caddy.

## Despliegue y recarga

Levantar el proxy:

```bash
docker compose up -d
```

Levantar con monitoreo:

```bash
docker compose --profile monitoring up -d
```

Validar y recargar cambios de configuración sin reiniciar el contenedor:

```bash
./reload.sh
```

No hace falta recrear Caddy para añadir o modificar un bloque en `conf.d/`. Solo
es necesario recrearlo si cambian las redes declaradas en `docker-compose.yml`
o la propia imagen. Para añadir una red sin corte, usa
`docker network connect` y después actualiza el Compose para persistirla.

## Rutas de `niistmx`

`conf.d/niistmx.caddy` sirve `niistmx.com` y redirige `www.niistmx.com` al
dominio principal:

- `/api/*`, `/privacy*` y `/terms*` → `niistmx-api:3000` (sin recortar `/api`).
- Resto → `niistmx-web:80`.
- Incluye headers de seguridad y `Permissions-Policy` con cámara habilitada
  para el escáner QR.

## Rutas de `aytencargo-web`

`conf.d/aytencargo-web.caddy` sirve `aytencargo.com` y redirige
`www.aytencargo.com` al dominio principal, repartiendo el tráfico por
`edge-aytencargo-web`:

- `/api/*` → `aytencargo-platform-api:3001` (sin recortar el prefijo).
- `/assets/*`, `/login`, `/registro`, `/verificar`, `/recuperar`,
  `/invitacion/*`, `/mi-negocio`, `/mi-negocio/*`, `/app` y `/app/*` →
  `aytencargo-platform-web:80`.
- Resto → `aytencargo-web:80` (landing corporativa).

La plataforma (`aytencargo-web`) corre con PostgreSQL, Keycloak y API en la misma
red `edge-aytencargo-web`; las bases de datos quedan en la red interna del
proyecto y solo la API, el dashboard y Keycloak se exponen al proxy.

## Rutas de Keycloak (`auth.aytencargo.com`)

`conf.d/aytencargo-keycloak.caddy` sirve `auth.aytencargo.com` y redirige
`www.auth.aytencargo.com` al dominio principal:

- Todo → `aytencargo-keycloak:8080`.
- Keycloak usa el mismo backend Postgres interno del proyecto `aytencargo-web`
  (`keycloak-db`) y la red `edge-aytencargo-web` para hablar con Caddy.
- `keycloak-init` configura secretos de clientes y SMTP vía Admin API.

## Rutas de `aytencargo-store`

`conf.d/aytencargo-store.caddy` sirve `store.aytencargo.com` y redirige
`www.store.aytencargo.com` al dominio principal:

- `/api/*` → `aytencargo-store-api:3003`.
- Resto → `aytencargo-store-web:80`.
- Los servicios públicos se conectan a la red `edge-store`.

## Rutas de `aytencargo-restaurante`

`conf.d/aytencargo-restaurante.caddy` sirve `restaurante.aytencargo.com` y
redirige `www.restaurante.aytencargo.com` al dominio principal:

- `/api/*` → `aytencargo-restaurante-api:3004`.
- Resto → `aytencargo-restaurante-web:80`.
- Los servicios públicos se conectan a la red `edge-restaurante`.

## Rutas de `aytencargo-catalogo`

`conf.d/aytencargo-catalogo.caddy` sirve `catalogo.aytencargo.com` y redirige
`www.catalogo.aytencargo.com` al dominio principal:

- `/api/*`, `/privacy*` y `/terms*` → `aytencargo-catalogo-api:3002`.
- Resto → `aytencargo-catalogo-web:80`.
- La API y la web se conectan a la red `edge-catalogo`.

## Rutas de `aytencargo-wallet`

`conf.d/aytencargo-wallet.caddy` sirve `wallet.aytencargo.com` y redirige
`www.wallet.aytencargo.com` al dominio principal:

- `/api/*`, `/privacy*` y `/terms*` → `aytencargo-wallet-api:3000` (sin
  recortar `/api`).
- Resto → `aytencargo-wallet-web:80`.
- Incluye `Permissions-Policy` con cámara habilitada.

Ambos servicios públicos están conectados a la red `edge-wallet`; `db` y
`worker` quedan solo en la red interna del proyecto.

## Seguridad

- Caddy corre con `cap_drop: ALL` + `NET_BIND_SERVICE` y `no-new-privileges`.
- La API de administración de Caddy solo escucha en el loopback del contenedor.
- Los logs de contenedor rotan a 10 MB × 3 archivos.
- Netdata escucha solo en `127.0.0.1:19999`. Acceso por túnel SSH:

  ```bash
  ssh -L 19999:127.0.0.1:19999 user@server
  # abrir http://127.0.0.1:19999
  ```

## Backup

El volumen `caddy_data` contiene la cuenta ACME y las claves privadas de los
certificados. Respáldalo antes de cambios importantes:

```bash
docker run --rm \
  -v infra-proxy_caddy_data:/data \
  -v "$PWD":/backup alpine \
  tar czf /backup/caddy_data-$(date +%F).tar.gz -C /data .
```

Sin ese volumen, Caddy vuelve a emitir los certificados al recrearse y puede
chocar con los rate limits de Let's Encrypt.

## Ayuda

```bash
docker compose logs -f                    # todos los servicios
docker compose logs caddy -f              # logs de Caddy
docker compose exec caddy caddy validate \
  --config /etc/caddy/Caddyfile --adapter caddyfile
```
