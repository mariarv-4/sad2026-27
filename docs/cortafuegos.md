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
| **Gestión** | `eth4` — `172.3.7.0/24` (`idp-MRV` `172.3.7.2`) | Solo `adminpc` por SSH (según la política inicial) | **Alta**: red crítica aislada del exterior y del tráfico general | El directorio central OpenLDAP (`dc=mrv,dc=internal`), identidades, grupos, claves SSH y la CA de la empresa. |

---

## 3. Matriz de flujos (política inicial)

Todo tráfico que no aparezca explícitamente permitido está **prohibido** (`policy drop`). Las respuestas a conexiones ya establecidas se permiten mediante seguimiento de estados (`ct state established,related accept`).

| Origen ↓ \ Destino → | **Internet** (`eth0` / `eth1`) | **DMZ** (`172.1.7.0/24`) | **LAN** (`172.2.7.0/24`) | **Gestión** (`172.3.7.0/24`) |
| :--- | :--- | :--- | :--- | :--- |
| **Internet** | — | **HTTP/HTTPS (`TCP 80, 443`)** solo hacia `www` (`172.1.7.3`) vía DNAT en `203.0.113.254` *(R2: publicar la web corporativa)* | **Nada** *(aislamiento de equipos internos)* | **Nada** *(aislamiento total de identidades)* |
| **DMZ** | **HTTP/HTTPS (`TCP 80, 443`)**, **DNS (`TCP/UDP 53`)** y **NTP (`UDP 123`)** por `eth0` *(R1, R6: actualizaciones, resolución de nombres y hora)* | — | **Nada** *(R7: impedir salto lateral desde la DMZ hacia la LAN)* | **Nada** *(política inicial; ver Dudas sobre la política)* |
| **LAN** | **Cualquier protocolo y puerto** iniciado desde la LAN, con SNAT *(R1, R3: navegación y trabajo diario)* | **HTTP/HTTPS (`TCP 80, 443`)** hacia `www` *(R4: acceso interno a la web)*; **SSH (`TCP 22`)** solo desde `adminpc` (`172.2.7.10`) *(R5: administración de la DMZ)* | — | **SSH (`TCP 22`)** solo desde `adminpc` (`172.2.7.10`) hacia `idp` (`172.3.7.2`) *(R5: administración del directorio)* |
| **Gestión** | **HTTP/HTTPS (`TCP 80, 443`)**, **DNS (`TCP/UDP 53`)** y **NTP (`UDP 123`)** por `eth0` *(R1, R6: actualizaciones, DNS y hora del `idp`)* | **Nada** *(el `idp` no inicia conexiones internas)* | **Nada** *(el `idp` no inicia conexiones internas)* | — |

### Protección del propio `gw-MRV`

- **Entrada (`input`, `policy drop`):** Se permite `loopback` (`G1`), respuestas `established,related` (`G2`), SSH (`TCP 22`) únicamente desde `adminpc` (`172.2.7.10`, `G3`) —más la excepción documentada de la consola de gestión de Vagrant desde `10.0.2.2` por `eth0`— e `ICMP echo-request` (ping) únicamente desde las redes internas DMZ, LAN y Gestión (`G4`).
- **Salida (`output`, `policy drop`):** Se permite `loopback` (`G1`), respuestas `established,related` (`G2`), renovación DHCP cliente por `eth0` (`UDP 67`), e inicio de ping (`ICMP echo-request`), DNS (`TCP/UDP 53`), HTTP/HTTPS (`TCP 80, 443`) y NTP (`UDP 123`) (`G5`).

---

## 4. Dudas sobre la política

1. **Acceso de los clientes LDAP al servidor `idp-MRV` (`TCP 389` con StartTLS):** En la Práctica 3 se configuró SSSD contra `ldap://172.3.7.2` tanto en `empleado-MRV` (LAN) como en `www-MRV` (DMZ) para autenticar usuarios del dominio `mrv.internal` y obtener las claves públicas SSH de los administradores (`AuthorizedKeysCommand`). Sin embargo, en las reglas iniciales R1–R7 no figura el flujo `TCP 389` hacia `idp`. Sin ese flujo, cuando no exista caché previa en SSSD, fallará el inicio de sesión de los empleados en la LAN y la consulta de usuarios/claves LDAP desde `www` y `adminpc`.
2. **Excepción de consola de gestión (`vagrant ssh`) en el `gw`:** Vagrant administra la máquina `gw` entrando por `eth0` desde `10.0.2.2` al puerto `TCP 22`. Aunque G3 restringe el SSH del `gw` a `adminpc`, es imprescindible mantener y documentar esa puerta de servicio en `eth0` (equivalente en producción a una consola de gestión fuera de banda / IPMI) junto con `UDP 67` en `salida` para renovar la IP por DHCP en la interfaz NAT.

---

## 5. Ejercicio 3: NAT y publicación web

**Pregunta:** *En el registro de `www` (`/var/log/nginx/access.log`) aparece `203.0.113.10`, la IP real de `externo`, y no la del `gw`. ¿Por qué? ¿Qué tipo de NAT se ha aplicado, y en qué momento del camino del paquete?*

- Se ha aplicado **DNAT (*Destination NAT*)** en la cadena `pre` de la tabla `ip traduccion` (`type nat hook prerouting priority dstnat`), es decir, **en el gancho `prerouting`, justo cuando el paquete entra por `eth1` (`$IF_WAN`) y antes de que el kernel tome la decisión de enrutamiento**.
- El DNAT reescribe exclusivamente la **dirección IP de destino** del paquete (cambiando `203.0.113.254` por `172.1.7.3`, la IP de `www-MRV`), dejando intacta la **dirección IP de origen** (`203.0.113.10`).
- Posteriormente, tras pasar por `forward` (`paso`), el paquete sale hacia la DMZ por `eth2` (`$IF_DMZ`), donde **no** se aplica `masquerade` (SNAT solo actúa cuando el tráfico sale hacia el exterior por `eth0` o `eth1`). Por eso Nginx registra la IP real del cliente externo (`203.0.113.10`), y cuando `www` envía la respuesta a `203.0.113.10` a través de su puerta de enlace (`gw`), el seguimiento de conexiones (*conntrack*) invierte automáticamente la traducción poniendo `203.0.113.254` como origen hacia `externo`.
