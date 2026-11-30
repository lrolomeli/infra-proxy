#!/bin/sh
set -e

mkdir -p /etc/caddy/Caddyfile.d

# ── Detect mode: staging if TUNNEL_TOKEN is set, otherwise prod ─────────────
if [ -n "${TUNNEL_TOKEN:-}" ]; then
  IS_STAGING=1
else
  IS_STAGING=0
fi

# ── Validate APPS ────────────────────────────────────────────────────────────
case "${APPS:-}" in
  ''|*[!0-9]*)
    echo "ERROR: APPS must be a positive integer" >&2
    exit 1
    ;;
esac
if [ "$APPS" -lt 1 ]; then
  echo "ERROR: APPS must be >= 1" >&2
  exit 1
fi

# ── Generate routes.caddy ────────────────────────────────────────────────────
: > /etc/caddy/Caddyfile.d/routes.caddy

i=1
while [ "$i" -le "$APPS" ]; do
  DOMAIN=$(printenv "APP_${i}_DOMAIN" || true)
  BACKEND_HOST=$(printenv "APP_${i}_BACKEND_HOST" || true)
  BACKEND_PORT=$(printenv "APP_${i}_BACKEND_PORT" || true)
  FRONTEND_HOST=$(printenv "APP_${i}_FRONTEND_HOST" || true)
  FRONTEND_PORT=$(printenv "APP_${i}_FRONTEND_PORT" || true)
  WILDCARD=$(printenv "APP_${i}_WILDCARD" || true)
  API_STRIP=$(printenv "APP_${i}_API_STRIP" || true)
  HSTS_SUBDOMAINS=$(printenv "APP_${i}_HSTS_SUBDOMAINS" || true)
  PERMISSIONS_POLICY=$(printenv "APP_${i}_PERMISSIONS_POLICY" || true)

  if [ -z "$DOMAIN" ]; then echo "ERROR: APP_${i}_DOMAIN is required" >&2; exit 1; fi
  if [ -z "$BACKEND_HOST" ] && [ -z "$FRONTEND_HOST" ]; then
    echo "ERROR: APP_${i} needs at least BACKEND_HOST or FRONTEND_HOST" >&2
    exit 1
  fi
  if [ -n "$BACKEND_HOST" ] && [ -z "$BACKEND_PORT" ]; then
    echo "ERROR: APP_${i}_BACKEND_PORT required when BACKEND_HOST is set" >&2
    exit 1
  fi
  if [ -n "$FRONTEND_HOST" ] && [ -z "$FRONTEND_PORT" ]; then
    echo "ERROR: APP_${i}_FRONTEND_PORT required when FRONTEND_HOST is set" >&2
    exit 1
  fi

  # Browser features are denied by default. Set APP_N_PERMISSIONS_POLICY when
  # an app needs a feature such as the camera for QR scanning.
  if [ -z "$PERMISSIONS_POLICY" ]; then
    PERMISSIONS_POLICY="camera=(), geolocation=(), microphone=()"
  fi

  # Wildcard subdomains are enabled by default; set APP_N_WILDCARD=0 for a
  # single-host site (saves a wildcard cert and stops serving *.domain).
  if [ "$WILDCARD" = "0" ] || [ "$WILDCARD" = "false" ]; then
    SITE_ADDRESSES="${DOMAIN}, www.${DOMAIN}"
  else
    SITE_ADDRESSES="*.${DOMAIN}, ${DOMAIN}, www.${DOMAIN}"
  fi

  {
    echo "${SITE_ADDRESSES} {"
    if [ "$IS_STAGING" = "1" ]; then
      echo "    tls internal"
    fi
    # Redirect www → bare domain
    echo "    @www host www.${DOMAIN}"
    echo "    redir @www https://${DOMAIN}{uri} permanent"
    echo ""
    echo "    encode zstd gzip"
    echo ""
    echo "    header {"
    if [ "$HSTS_SUBDOMAINS" = "0" ] || [ "$HSTS_SUBDOMAINS" = "false" ]; then
      echo "        Strict-Transport-Security \"max-age=31536000\""
    else
      echo "        Strict-Transport-Security \"max-age=31536000; includeSubDomains\""
    fi
    echo "        X-Content-Type-Options \"nosniff\""
    echo "        Referrer-Policy \"strict-origin-when-cross-origin\""
    echo "        Permissions-Policy \"${PERMISSIONS_POLICY}\""
    echo "        -Server"
    echo "    }"
    echo ""
    echo "    log {"
    echo "        output stderr"
    echo "        format json"
    echo "    }"
    if [ -n "$BACKEND_HOST" ]; then
      echo ""
      # Default strips the /api prefix (backend receives /auth/login for
      # /api/auth/login, same as the app nginx). Set APP_N_API_STRIP=0 when
      # the backend mounts its routes under /api (e.g. ecomdelivery).
      if [ "$API_STRIP" = "0" ] || [ "$API_STRIP" = "false" ]; then
        echo "    handle /api/* {"
        echo "        reverse_proxy ${BACKEND_HOST}:${BACKEND_PORT}"
        echo "    }"
      else
        echo "    handle_path /api/* {"
        echo "        reverse_proxy ${BACKEND_HOST}:${BACKEND_PORT} {"
        echo "            header_up X-Forwarded-Prefix /api"
        echo "        }"
        echo "    }"
      fi
      echo "    handle /privacy* {"
      echo "        reverse_proxy ${BACKEND_HOST}:${BACKEND_PORT}"
      echo "    }"
      echo "    handle /terms* {"
      echo "        reverse_proxy ${BACKEND_HOST}:${BACKEND_PORT}"
      echo "    }"
    fi
    if [ -n "$FRONTEND_HOST" ]; then
      echo "    handle {"
      echo "        reverse_proxy ${FRONTEND_HOST}:${FRONTEND_PORT}"
      echo "    }"
    elif [ -n "$BACKEND_HOST" ]; then
      echo "    handle {"
      echo "        reverse_proxy ${BACKEND_HOST}:${BACKEND_PORT}"
      echo "    }"
    fi
    echo "}"
    echo ""
  } >> /etc/caddy/Caddyfile.d/routes.caddy

  i=$((i + 1))
done

# ── Global options ───────────────────────────────────────────────────────────
{
  echo "{"
  if [ "$IS_STAGING" = "1" ]; then
    # Behind cloudflared the client IP arrives in X-Forwarded-For. Only trust
    # it from private ranges (the tunnel container lives on proxy-net).
    echo "    servers {"
    echo "        trusted_proxies static private_ranges"
    echo "        client_ip_headers X-Forwarded-For"
    echo "    }"
  fi
  if [ -n "${CLOUDFLARE_API_TOKEN:-}" ]; then
    # Read from the environment so the token never lands in a config file.
    echo "    acme_dns cloudflare {env.CLOUDFLARE_API_TOKEN}"
  fi
  if [ -n "${ACME_EMAIL:-}" ]; then
    echo "    email ${ACME_EMAIL}"
  fi
  if [ -n "${ACME_CA:-}" ]; then
    echo "    acme_ca ${ACME_CA}"
  fi
  echo "}"
} > /etc/caddy/Caddyfile.d/globals.caddy

# ── Main Caddyfile ───────────────────────────────────────────────────────────
cat > /etc/caddy/Caddyfile <<'CADDYEOF'
import Caddyfile.d/globals.caddy
import Caddyfile.d/routes.caddy
CADDYEOF

exec caddy run --config /etc/caddy/Caddyfile
