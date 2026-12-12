# Cortafuegos perimetral con `nftables` (`Empresa MRV`, `N = 7`)

## 1. Por qué lo necesitamos

Nuestra empresa mantiene servicios conectados a Internet a través del `gw-MRV`, por lo que dejar el enrutamiento abierto entre redes internas sin un cortafuegos perimetral expone toda la organización en situaciones muy concretas:

1. **Movimiento lateral desde un servidor público comprometido en la DMZ (`www`):** El servidor web `www-MRV` (`172.1.7.3`) es accesible desde Internet (puertos 80 y 443). Sin filtrado en el `gw`, si un atacante explota un fallo en la aplicación web o en PHP y ejecuta órdenes en `www-MRV`, puede alcanzar directamente cualquier equipo interno —por ejemplo, al comprobar `ping 172.2.7.10` desde `www` llega sin obstáculos a `adminpc-MRV` (`172.2.7.10`), a `empleado-MRV` (`172.2.7.100`) y al servidor de identidades `idp-MRV` (`172.3.7.2`)—, usando la DMZ como trampolín hacia los puestos de administración y el directorio corporativo.
2. **Exposición de servicios internos y salidas no autorizadas:** Sin reglas de filtrado por zonas ni política `drop` por defecto, cualquier equipo externo con ruta hacia el `gw` (`203.0.113.0/24`) podría sondear puertos de administración (SSH en el `gw`, `www` o `idp`, o LDAP en `389/TCP`), y un servidor interno o de la DMZ comprometido podría abrir conexiones salientes arbitrarias hacia Internet (descarga de herramientas maliciosas, canales de mando y control o exfiltración de datos en cualquier puerto).

---

## 2. Zonas de riesgo

| Zona | Red y máquinas (`N = 7`) | Quién puede llegar a ella | Nivel de confianza | Qué se perdería si cayese |
| :--- | :--- | :--- | :--- | :--- |
| **Internet / WAN** | `eth0` (NAT `10.0.2.0/24`) y `eth1` (`203.0.113.0/24`: `externo-MRV` `203.0.113.10`) | Cualquiera desde redes públicas | **Ninguna** | Red pública fuera de nuestro control (si cae el enlace se pierde la conectividad exterior). |
| **DMZ** (zona desmilitarizada) | `eth2` — `172.1.7.0/24` (`www-MRV` `172.1.7.3`, `proxy-MRV` `172.1.7.2`) | Internet (solo HTTP/HTTPS hacia `www`), la LAN (HTTP/HTTPS hacia `www`) y `adminpc` (SSH) | **Baja**: está expuesta al exterior y asumimos que puede ser comprometida | Disponibilidad e integridad del portal web público de la empresa. |
| **LAN de empleados** | `eth3` — `172.2.7.0/24` (`adminpc-MRV` `172.2.7.10`, `empleado-MRV` `172.2.7.100`) | Nadie inicia conexiones hacia ella desde Internet, DMZ ni Gestión | **Media**: los usuarios navegan, abren correos y pueden ejecutar código malicioso por error | Información de trabajo de oficina y, si cae `adminpc`, el puesto con acceso SSH de administración. |
| **Gestión** | `eth4` — `172.3.7.0/24` (`idp-MRV` `172.3.7.2`) | Solo `adminpc` por SSH y los clientes LDAP autorizados (LAN y `www`) en `TCP 389` | **Alta**: red crítica aislada del exterior y del tráfico general | El directorio central OpenLDAP (`dc=mrv,dc=internal`), identidades, grupos, claves SSH y la CA de la empresa. |

---

## 3. Matriz de flujos (versión final)

Todo tráfico que no aparezca explícitamente permitido está **prohibido** (`policy drop`). Las respuestas a conexiones ya establecidas se permiten mediante una única regla de estado (`ct state established,related accept`).

| Origen ↓ \ Destino → | **Internet** (`eth0` / `eth1`) | **DMZ** (`172.1.7.0/24`) | **LAN** (`172.2.7.0/24`) | **Gestión** (`172.3.7.0/24`) |
| :--- | :--- | :--- | :--- | :--- |
| **Internet** | — | **HTTP/HTTPS (`TCP 80, 443`)** solo hacia `www` (`172.1.7.3`) vía DNAT en `203.0.113.254` *(R2: publicar la web corporativa)* | **Nada** *(aislamiento de equipos internos)* | **Nada** *(aislamiento total de identidades)* |
| **DMZ** | **HTTP/HTTPS (`TCP 80, 443`)**, **DNS (`TCP/UDP 53`)** y **NTP (`UDP 123`)** por `eth0` *(R1, R6: actualizaciones, resolución de nombres y hora)* | — | **Nada** *(R7: impedir salto lateral desde la DMZ hacia la LAN)* | **LDAP StartTLS (`TCP 389`)** solo desde `www` (`172.1.7.3`) hacia `idp` (`172.3.7.2`) *(Ej. 5: autenticación SSSD y consulta de claves SSH de administradores)* |
| **LAN** | **Cualquier protocolo y puerto** iniciado desde la LAN, con SNAT *(R1, R3: navegación y trabajo diario)* | **HTTP/HTTPS (`TCP 80, 443`)** hacia `www` *(R4: acceso interno a la web)*; **SSH (`TCP 22`)** solo desde `adminpc` (`172.2.7.10`) *(R5: administración de la DMZ)* | — | **SSH (`TCP 22`)** solo desde `adminpc` (`172.2.7.10`) hacia `idp` *(R5: administración)*; **LDAP StartTLS (`TCP 389`)** hacia `idp` (`172.3.7.2`) *(Ej. 5: inicio de sesión de empleados y consultas al directorio)* |
| **Gestión** | **HTTP/HTTPS (`TCP 80, 443`)**, **DNS (`TCP/UDP 53`)** y **NTP (`UDP 123`)** por `eth0` *(R1, R6: actualizaciones, DNS y hora del `idp`)* | **Nada** *(el `idp` no inicia conexiones internas)* | **Nada** *(el `idp` no inicia conexiones internas)* | — |

### Protección del propio `gw-MRV`

- **Entrada (`input`, `policy drop`):** Se permite `loopback` (`G1`), respuestas `established,related` (`G2`), SSH (`TCP 22`) únicamente desde `adminpc` (`172.2.7.10`, `G3`) —más la excepción documentada de la consola de gestión de Vagrant desde `10.0.2.2` por `eth0`— e `ICMP echo-request` (ping) únicamente desde las redes internas DMZ, LAN y Gestión (`G4`). El resto se registra con prefijo `FW-ENTRADA: ` y se descarta.
- **Salida (`output`, `policy drop`):** Se permite `loopback` (`G1`), respuestas `established,related` (`G2`), renovación DHCP cliente por `eth0` (`UDP 67`), e inicio de ping (`ICMP echo-request`), DNS (`TCP/UDP 53`), HTTP/HTTPS (`TCP 80, 443`) y NTP (`UDP 123`) (`G5`). El resto se registra con prefijo `FW-SALIDA: ` y se descarta.

---

## 4. Dudas sobre la política

1. **Acceso de los clientes LDAP al servidor `idp-MRV` (`TCP 389` con StartTLS) — *[Confirmada y resuelta en el Ejercicio 5]*:** En la planificación inicial observamos que los clientes LDAP configurados en la Práctica 3 (`empleado-MRV` en la LAN y `www-MRV` en la DMZ, además de `adminpc-MRV`) necesitaban alcanzar `idp-MRV` (`172.3.7.2`) por `TCP 389`, flujo ausente en R1–R7. En el Ejercicio 5 se reprodujo la avería, se diagnosticó mediante los registros `FW-PASO:` y se añadió la regla mínima a la matriz y a `gw/nftables.conf`.
2. **Excepción de consola de gestión (`vagrant ssh`) en el `gw`:** Vagrant administra la máquina `gw` entrando por `eth0` desde `10.0.2.2` al puerto `TCP 22`. Aunque G3 restringe el SSH del `gw` a `adminpc`, se mantiene y documenta esa puerta de servicio en `eth0` (equivalente a una consola de gestión fuera de banda) junto con `UDP 67` en `salida` para la renovación DHCP de `eth0`.

---

## 5. Ejercicio 3: NAT y publicación web

**Pregunta:** *En el registro de `www` (`/var/log/nginx/access.log`) aparece `203.0.113.10`, la IP real de `externo`, y no la del `gw`. ¿Por qué? ¿Qué tipo de NAT se ha aplicado, y en qué momento del camino del paquete?*

- Se ha aplicado **DNAT (*Destination NAT*)** en la cadena `pre` de la tabla `ip traduccion` (`type nat hook prerouting priority dstnat`), es decir, **en el gancho `prerouting`, justo cuando el paquete entra por `eth1` (`$IF_WAN`) y antes de que el kernel tome la decisión de enrutamiento**.
- El DNAT reescribe exclusivamente la **dirección IP de destino** del paquete (cambiando `203.0.113.254` por `172.1.7.3`, la IP de `www-MRV`), dejando intacta la **dirección IP de origen** (`203.0.113.10`).
- Al salir hacia la DMZ por `eth2` (`$IF_DMZ`) **no** se aplica `masquerade` (SNAT solo actúa cuando el tráfico sale hacia el exterior por `eth0` o `eth1`). Por eso Nginx registra la IP real del cliente externo (`203.0.113.10`), y al responder a través del `gw`, *conntrack* deshace la traducción automáticamente.

---

## 6. Ejercicio 5: Registros y diagnóstico de la avería

### Paso 1: Explicación campo a campo de una línea del registro `FW-PASO`

Ejemplo de línea generada en el `gw-MRV` tras pasar la batería de pruebas desde `externo-MRV`:

```text
kernel: FW-PASO: IN=eth1 OUT=eth4 MAC=... SRC=203.0.113.10 DST=172.3.7.2 LEN=60 TOS=0x00 PREC=0x00 TTL=63 ID=... DF PROTO=TCP SPT=... DPT=389 WINDOW=64240 RES=0x00 SYN URGP=0
```

- **`FW-PASO:`**: Prefijo de nuestra regla final en la cadena `paso` (`hook forward`), lo que indica que el paquete intentaba **atravesar** el `gw` de una interfaz a otra y ha sido **descartado** por la política `policy drop` de `paso`.
- **`IN=eth1` / `OUT=eth4`**: Entró por `eth1` (`red_wan`, Internet simulado) e iba enrutado hacia `eth4` (`red_gestion`, zona de Gestión).
- **`SRC=203.0.113.10` / `DST=172.3.7.2`**: Origen en la máquina `externo-MRV` (`203.0.113.10`) y destino en el servidor de directorio `idp-MRV` (`172.3.7.2`).
- **`LEN=60` / `TTL=63` / `DF`**: Longitud total del paquete IP (60 bytes), tiempo de vida tras descontar 1 salto en el `gw` (`64 -> 63`) y flag *Don't Fragment*.
- **`PROTO=TCP` / `SPT=...` / `DPT=389` / `SYN`**: Segmento TCP de inicio de conexión (`SYN`) desde un puerto efímero de origen hacia el puerto destino `389` (servicio **LDAP**), bloqueado correctamente porque desde Internet solo se permite llegar a `80` y `443` de `www`.

### Paso 2: Diagnóstico de la avería de inicio de sesión en `empleado-MRV`

1. **Síntoma:** Al borrar la caché (`sudo sss_cache -E`) y ejecutar `id luis.martin` y `ldapwhoami -x -ZZ -H ldap://172.3.7.2 -o nettimeout=3`, falla por **timeout** (`ldap_sasl_bind(SIMPLE): Can't contact LDAP server (-1)` tras agotar los 3 segundos), no por *connection refused*, ya que la política `drop` descarta el paquete silenciosamente sin devolver `RST` ni `ICMP unreachable`.
2. **Registro en el `gw`:** En `sudo journalctl -k -g FW-PASO -n 20 --no-pager` aparece el paquete descartado con `IN=eth3 OUT=eth4 SRC=172.2.7.100 DST=172.3.7.2 PROTO=TCP DPT=389 SYN`: origen `empleado-MRV` (`172.2.7.100`), destino `idp-MRV` (`172.3.7.2`), puerto `389/TCP` (servicio **LDAP**).
3. **Camino del paquete (`tcpdump`):** Al capturar en el `gw`, por `eth3` (`sudo tcpdump -ni eth3 port 389`) **sí entra** el `SYN` de `172.2.7.100` hacia `172.3.7.2.389`, mientras que por `eth4` (`sudo tcpdump -ni eth4 port 389`) **no sale ningún paquete**, confirmando que cae dentro de la cadena `paso` del `gw`.
4. **Causa:** Ninguna regla de la cadena `paso` permitía el tráfico `TCP 389` (LDAP) desde los clientes de directorio hacia `idp-MRV`, por lo que la política `drop` lo descartaba.
5. **Solución mínima:** Permitir únicamente `TCP 389` con destino exclusivo a `$IDP` (`oifname $IF_GES ip daddr $IDP tcp dport 389 accept`) desde la LAN (`iifname $IF_LAN`) y, dentro de la DMZ, **exclusivamente desde `$WWW`** (`iifname $IF_DMZ ip saddr $WWW`), sin abrir otros puertos, ni otras máquinas de la DMZ, ni el resto de la red de Gestión.

### Preguntas del Ejercicio 5

- **¿Por qué permitir que `www` (en la DMZ) inicie conexiones hacia `idp` (en Gestión) es la excepción más delicada de toda la política, y qué medidas de la Práctica 3 ayudan a compensarla?**
  Porque abre un flujo iniciado desde una zona de confianza **baja** y expuesta directamente a Internet (DMZ) hacia la zona de confianza **alta** donde residen todas las identidades de la empresa (Gestión). Si un atacante toma el control de `www`, tiene visibilidad sobre el puerto `389/TCP` de `idp`. Este riesgo se compensa con las medidas de defensa en profundidad implantadas en la Práctica 3:
  1. **Cifrado obligatorio con StartTLS (`olcSecurity: tls=1`)** y verificación estricta del certificado del `idp` firmado por la CA corporativa (`ldap_tls_reqcert = demand`).
  2. **Política de contraseñas y bloqueo ante fuerza bruta (`ppolicy`)**, que bloquea temporalmente las cuentas tras varios intentos fallidos e impide adivinar contraseñas desde `www`.
  3. **Mínimo privilegio en el cliente LDAP**: `www` no almacena la contraseña de `cn=admin`, solo realiza búsquedas sin privilegios administrativos y restringe el inicio de sesión mediante `simple_allow_groups = admins` y autenticación SSH solo por clave pública.
- **¿Por qué SSSD dejaba entrar a algunos usuarios ya conocidos antes de borrar la caché?**
  Porque en `/etc/sssd/sssd.conf` está configurada la directiva `cache_credentials = true`. Gracias a ella, SSSD almacena localmente en disco la identidad y el verificador de credenciales de los usuarios que ya se autenticaron con éxito cuando el `idp` era accesible, permitiendo iniciar sesión en modo *offline* hasta que la caché caduca o se invalida manualmente con `sudo sss_cache -E`.

---

## 7. Procedimiento de operación, comprobación y recuperación

### 1. Cómo se aplica un cambio

1. Editar el fichero `gw/nftables.conf` en el repositorio desde el equipo anfitrión.
2. Dentro del `gw`, cargar el cambio mediante el script de validación atómica:
   ```bash
   sudo bash /vagrant/gw/aplicar.sh
   ```
   Este script elimina posibles retornos de carro de Windows (`tr -d '\r'`), comprueba la sintaxis en seco con `nft -c -f /tmp/nftables.nuevo` (si hay cualquier error aborta gracias a `set -e` sin tocar el cortafuegos activo), copia el fichero validado a `/etc/nftables.conf` para que persista tras reiniciar, y lo aplica con `nft -f /etc/nftables.conf`.

### 2. Cómo se comprueba

1. Revisar el conjunto de reglas cargado en el kernel:
   ```bash
   vagrant ssh gw -c "sudo nft list ruleset"
   ```
2. Ejecutar la batería automatizada en las seis máquinas de la infraestructura (`gw`, `adminpc`, `empleado`, `www`, `idp` y `externo`):
   ```bash
   sudo bash /vagrant/tests/pruebas-cortafuegos.sh
   ```
3. Si alguna conexión legítima falla, inspeccionar los paquetes descartados en el registro del kernel sin desactivar reglas:
   ```bash
   vagrant ssh gw -c "sudo journalctl -k -g FW- -n 20 --no-pager"
   ```
4. Una vez verificado que todas las pruebas terminan en `[ OK ]`, registrar el cambio en Git (`git add` y `git commit`).

### 3. Qué hacer si te quedas fuera del `gw`

Como `nftables` está habilitado en el arranque (`systemctl enable nftables`) y lee `/etc/nftables.conf`, **reiniciar la máquina no elimina el bloqueo**. Existen dos procedimientos de recuperación:

- **Opción A — Consola local de VirtualBox (sin destruir la máquina):** Abrir la pantalla local de la máquina `gw` desde la interfaz gráfica de VirtualBox, iniciar sesión por consola con el usuario local `vagrant` (contraseña `vagrant`), vaciar las reglas en memoria con `sudo nft flush ruleset`, corregir `gw/nftables.conf` en el repositorio y volver a ejecutar `sudo bash /vagrant/gw/aplicar.sh`.
- **Opción B — Recreación mediante Infraestructura como Código:** Corregir el fallo en `gw/nftables.conf` desde el equipo anfitrión y recrear el `gw` desde cero para que `gw/provision.sh` cargue automáticamente la versión corregida:
  ```bash
  vagrant destroy -f gw
  vagrant up gw
  ```

---

## 8. Ampliación: Frenar los ataques de fuerza bruta en SSH (y papel del `burst`)

Para evitar que una posible infección en `adminpc-MRV` (`172.2.7.10`) pueda lanzar ataques automatizados de fuerza bruta por SSH contra `www` o `idp`, se ha añadido en la tabla `inet filtro` el conjunto dinámico `ssh_nuevas` (`type ipv4_addr`, `flags dynamic`, `timeout 1m`) y, en la cadena `paso` justo antes de las reglas `R5`, la regla:

```nft
tcp dport 22 ct state new add @ssh_nuevas { ip saddr limit rate over 3/minute } log prefix "FW-SSH-ABUSO: " drop
```

### ¿Por qué se permiten 5 conexiones seguidas y empieza a bloquear en la 6.ª (`burst`)?

Al lanzar el bucle de 8 conexiones seguidas desde `adminpc-MRV` contra `172.1.7.3:22`, las conexiones **1 a 5 aparecen como `abierto`** y **a partir de la 6 (`6`, `7` y `8`) salen `bloqueado`**, pese a haber escrito `limit rate over 3/minute`.

Esto ocurre por el parámetro **`burst` (ráfaga)** del algoritmo *token bucket* (cubo de fichas) que utiliza `nftables`:
- Cuando no se indica un `burst` explícito en `limit rate`, `nftables` asigna por defecto **`burst 5 packets`** (como se observa al ejecutar `sudo nft list set inet filtro ssh_nuevas`, donde el elemento aparece como `172.2.7.10 limit rate over 3/minute burst 5 packets`).
- El cubo comienza lleno con **5 fichas**: las 5 primeras conexiones `SYN` rápidas (`ct state new`) consumen una ficha cada una y pasan sin superar el límite.
- Las fichas solo se recargan a razón de **3 por minuto** (1 ficha nueva cada 20 segundos). Al llegar la **6.ª conexión** de forma inmediata, el cubo está vacío, se cumple la condición `over 3/minute`, se registra en `journalctl` con el prefijo `FW-SSH-ABUSO: ` y el paquete se descarta con `drop`. Tras 1 minuto sin nuevos intentos (`timeout 1m`), la IP caduca y desaparece automáticamente del conjunto dinámico.
