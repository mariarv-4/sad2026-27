#!/usr/bin/env bash

# La N llega como argumento desde el Vagrantfile
N=$1

# El script se detiene si hay errores
set -e
export DEBIAN_FRONTEND=noninteractive

echo "########################################"
echo " Aprovisionando Gateway (N=$N) "
echo "########################################"
apt-get update -y
apt-get install -y net-tools iputils-ping curl tcpdump nmap

# Enrutamiento persistente
echo "net.ipv4.ip_forward=1" > /etc/sysctl.d/99-enrutamiento.conf
sysctl -p /etc/sysctl.d/99-enrutamiento.conf

# nftables sustituye a iptables-persistent
apt-get purge -y iptables-persistent netfilter-persistent || true
rm -f /etc/iptables/rules.v4 /etc/iptables/rules.v6
apt-get install -y nftables

# Redes y máquinas de ESTE alumno
cat > /etc/nftables-red.nft <<RED
define RED_DMZ = 172.1.$N.0/24
define RED_LAN = 172.2.$N.0/24
define RED_GES = 172.3.$N.0/24
define WWW     = 172.1.$N.3
define ADMINPC = 172.2.$N.10
define IDP     = 172.3.$N.2
RED

# Cargamos la política del repositorio y hacemos que se cargue en cada arranque
bash /vagrant/gw/aplicar.sh
systemctl enable nftables

echo "Gateway configurado"
