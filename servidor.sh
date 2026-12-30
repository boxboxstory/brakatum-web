#!/usr/bin/env bash
# Pone en marcha el servidor de las bandas de Brakatum en el VPS. Se ejecuta una sola vez, como root:
#   curl -fsSL https://brakatum.com/servidor.sh -o /tmp/brk.sh && bash /tmp/brk.sh
# Se puede repetir sin miedo: lo que ya está hecho se salta. No toca nada de los otros juegos: carpeta, usuario, servicio, puerto y página propios.
set -euo pipefail
DOM=api.brakatum.com; BASE=/opt/brakatum; REPO=$BASE/repo; DATOS=/var/lib/brakatum; LLAVE=/root/.ssh/brakatum_deploy
bien() { printf '\033[1;32m✓\033[0m %s\n' "$*"; }; mal() { printf '\033[1;31m✗ %s\033[0m\n' "$*"; exit 1; }; paso() { printf '\n\033[1m%s\033[0m\n' "$*"; }
[ "$(id -u)" = 0 ] || mal "Hay que ejecutarlo como administrador (root)."

paso "1 de 6 · Mirar el servidor"
NODE=$(command -v node || true); [ -n "$NODE" ] || mal "Aquí no está Node. Avísame y lo miramos."; "$NODE" -e "require('node:sqlite')" 2>/dev/null || mal "Este Node es antiguo ($($NODE --version)): hace falta el 22.13 o más nuevo."
for p in git nginx curl ssh-keygen; do command -v $p >/dev/null || mal "Falta $p."; done
# el puerto: el que ya tenga nuestro servicio o, la primera vez, uno que nadie esté usando ni tenga apuntado (30 de diciembre: el 3080 era de otro juego)
PUERTO=$(sed -n 's/^Environment=PUERTO=\([0-9]*\).*/\1/p' /etc/systemd/system/brakatum-api.service 2>/dev/null || true)
if [ -z "$PUERTO" ]; then for q in $(seq 3190 3260); do [ -z "$(ss -ltnH "sport = :$q" 2>/dev/null)" ] || continue; ! grep -rqsw -- "$q" /etc/nginx /etc/systemd/system || continue; PUERTO=$q; break; done; fi; [ -n "$PUERTO" ] || mal "No encuentro ningún puerto libre."; bien "Puerto libre: $PUERTO"
echo "Node $($NODE --version) · memoria libre $(free -m | awk '/^Mem/{print $7}') MB de $(free -m | awk '/^Mem/{print $2}') · disco libre $(df -h / | awk 'NR==2{print $4}')"; [ "$(free -m | awk '/^Mem/{print $7}')" -ge 250 ] || mal "Queda poca memoria libre: mejor lo miramos antes."
IP=$(getent ahostsv4 $DOM | awk 'NR==1{print $1}' || true); MIA=$(curl -4 -fsS --max-time 8 https://api.ipify.org || true); [ -n "$IP" ] || mal "$DOM todavía no apunta a ningún sitio. Dímelo y lo pongo."; [ -z "$MIA" ] || [ "$IP" = "$MIA" ] || mal "$DOM apunta a $IP y este servidor es $MIA."; bien "$DOM apunta aquí"

paso "2 de 6 · Permiso para leer el código"
mkdir -p /root/.ssh; chmod 700 /root/.ssh; [ -f $LLAVE ] || ssh-keygen -q -t ed25519 -N '' -C brakatum-servidor -f $LLAVE
grep -q '^Host github-brakatum$' /root/.ssh/config 2>/dev/null || printf '\nHost github-brakatum\n  HostName github.com\n  User git\n  IdentityFile %s\n  IdentitiesOnly yes\n  StrictHostKeyChecking accept-new\n' $LLAVE >> /root/.ssh/config; chmod 600 /root/.ssh/config
while ! git ls-remote -q git@github-brakatum:boxboxstory/brakatum.git HEAD >/dev/null 2>&1; do
  echo; echo "Abre esta página, ya con tu cuenta de GitHub:"; echo "  https://github.com/boxboxstory/brakatum/settings/keys/new"; echo "Título: servidor. En «Key», pega esta línea entera. NO marques «Allow write access»:"; echo; cat $LLAVE.pub; echo; read -r -p "Cuando le hayas dado a «Add key», pulsa Intro aquí… " _ < /dev/tty
done; bien "GitHub deja leer el código"

paso "3 de 6 · Bajar el servidor"
mkdir -p $BASE; if [ ! -d $REPO/.git ]; then git clone -q --depth 1 --filter=blob:none --sparse git@github-brakatum:boxboxstory/brakatum.git $REPO; git -C $REPO sparse-checkout set servidor 2>/dev/null; else git -C $REPO fetch -q --depth 1 origin main; git -C $REPO reset -q --hard origin/main; fi; [ -f $REPO/servidor/servidor.js ] || mal "No encuentro el servidor en el código."
(cd $REPO/servidor && $NODE prueba.mjs 2>/dev/null | tail -1) || mal "Las pruebas del servidor no pasan aquí."; bien "Pruebas pasadas"

paso "4 de 6 · Servicio propio, apartado de lo demás"
# si Node vive en la carpeta de root, el usuario propio no puede entrar: se le deja una copia en su sitio
id brakatum >/dev/null 2>&1 || useradd --system --home-dir $DATOS --shell /usr/sbin/nologin brakatum; install -d -o brakatum -g brakatum -m 750 $DATOS; REAL=$(readlink -f "$NODE"); case "$REAL" in /root/*|/home/*) cp "$REAL" $BASE/node; chmod 755 $BASE/node; NODE=$BASE/node;; esac; runuser -u brakatum -- "$NODE" -e "require('node:sqlite')" 2>/dev/null || mal "El usuario propio no puede usar Node."; install -d $BASE/servidor; cp $REPO/servidor/{servidor,almacen,reglas}.js $REPO/servidor/package.json $BASE/servidor/
cat > /etc/systemd/system/brakatum-api.service <<S
[Unit]
Description=Brakatum: servidor de las bandas
After=network.target
[Service]
User=brakatum
Environment=PUERTO=$PUERTO DATOS=$DATOS NODE_NO_WARNINGS=1
WorkingDirectory=$BASE/servidor
ExecStart=$NODE --max-old-space-size=160 servidor.js
Restart=always
RestartSec=2
MemoryMax=300M
CPUQuota=60%
TasksMax=64
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
PrivateDevices=yes
ProtectKernelTunables=yes
ProtectControlGroups=yes
RestrictAddressFamilies=AF_INET AF_INET6 AF_UNIX
ReadWritePaths=$DATOS
[Install]
WantedBy=multi-user.target
S
cat > /etc/systemd/system/brakatum-mira.service <<S
[Unit]
Description=Brakatum: mirar si hay una versión nueva del servidor
[Service]
Type=oneshot
ExecStart=/bin/bash $REPO/servidor/actualiza.sh
S
cat > /etc/systemd/system/brakatum-mira.timer <<S
[Unit]
Description=Brakatum: cada cinco minutos
[Timer]
OnBootSec=4min
OnUnitActiveSec=5min
[Install]
WantedBy=timers.target
S
systemctl daemon-reload; systemctl enable -q brakatum-api; systemctl restart brakatum-api; for _ in $(seq 1 15); do sleep 1; curl -fsS http://127.0.0.1:$PUERTO/salud >/dev/null 2>&1 && break; done; curl -fsS http://127.0.0.1:$PUERTO/salud >/dev/null || { journalctl -u brakatum-api -n 15 --no-pager; mal "El servicio no arranca."; }; bien "El servicio responde"

paso "5 de 6 · Dirección segura"
C=/etc/nginx/conf.d/brakatum-api.conf
if [ ! -f $C ]; then
  cat > $C <<S
# Brakatum: las bandas. No se apunta quién entra: sin registro de visitas
server {
  listen 80; server_name $DOM; access_log off; error_log /dev/null crit; client_max_body_size 8k; server_tokens off;
  location / { proxy_pass http://127.0.0.1:$PUERTO; proxy_http_version 1.1; proxy_set_header Connection ""; proxy_set_header Host \$host; proxy_set_header X-Real-IP \$remote_addr; proxy_read_timeout 15s; }
}
S
  nginx -t -q 2>/tmp/brk-nginx.log || { cat /tmp/brk-nginx.log; rm -f $C; mal "nginx no acepta la página nueva. La he quitado: todo lo demás sigue igual."; }; systemctl reload nginx
fi
if ! grep -q ssl_certificate $C; then PL=$(certbot plugins 2>/dev/null || true); [[ $PL == *nginx* ]] || { apt-get update -qq; apt-get install -y -qq certbot python3-certbot-nginx >/dev/null; }; certbot --nginx -d $DOM --non-interactive --agree-tos --register-unsafely-without-email --redirect || mal "No he podido poner el candado. Lo demás sigue igual: vuelve a ejecutar esto dentro de un rato."; fi; nginx -t -q && systemctl reload nginx
curl -fsS --max-time 10 https://$DOM/salud >/dev/null || mal "Desde fuera todavía no responde https://$DOM"; bien "https://$DOM responde, con candado"

paso "6 de 6 · Que se ponga al día solo"
systemctl enable -q --now brakatum-mira.timer; bien "Mira cada cinco minutos si hay algo nuevo"
PAIS=$(curl -4 -fsS --max-time 8 https://ipinfo.io/country 2>/dev/null || true); echo "País del servidor: ${PAIS:-no lo sé}"; printf '\n\033[1;32mListo. Ya puedes cerrar esta ventana.\033[0m\nPara quitarlo todo algún día: bash %s/servidor/quita.sh\n' $REPO
