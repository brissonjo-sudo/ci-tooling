#!/usr/bin/env python3
"""Sort en succes seulement si le reseau local est refuse et GitHub resolu.

Execute avant chaque demarrage d'un runner, dans son propre service : si le
filtre ne s'applique pas, le runner ne demarre pas.

Un datagramme UDP refuse par le filtre systemd echoue a l'envoi (EPERM), qu'un
appareil reponde ou non en face. Un simple delai depasse ne prouverait rien.
"""
import errno
import socket
import struct
import sys

TEMOINS = ["10.0.0.1", "172.16.0.1", "192.168.1.1", "169.254.1.1", "fd00::1"]


def passerelle():
    """Passerelle IPv4 par defaut : sous WSL, c'est le PC Windows lui-meme."""
    with open("/proc/net/route", encoding="ascii") as table:
        for ligne in table.readlines()[1:]:
            champs = ligne.split()
            if champs[1] == "00000000":
                return socket.inet_ntoa(struct.pack("<L", int(champs[2], 16)))
    return None


def refuse(adresse):
    famille = socket.AF_INET6 if ":" in adresse else socket.AF_INET
    try:
        with socket.socket(famille, socket.SOCK_DGRAM) as s:
            s.sendto(b"test", (adresse, 9))
    except PermissionError:
        return True
    except OSError as e:
        # Sans IPv6, il n'y a rien a bloquer. En IPv4, une absence de route
        # signifie que le reseau n'est pas pret : on ne conclut pas.
        return famille == socket.AF_INET6 and e.errno in (
            errno.ENETUNREACH, errno.EADDRNOTAVAIL, errno.EAFNOSUPPORT)
    return False


def main():
    passage = passerelle()
    if passage is None:
        print("Passerelle introuvable, reseau pas encore pret.", file=sys.stderr)
        return 1
    ouverts = [a for a in [passage, *TEMOINS] if not refuse(a)]
    if ouverts:
        print("Reseau local joignable : " + ", ".join(ouverts), file=sys.stderr)
        return 1
    # Sans DNS, le runner demarrerait puis resterait muet, jobs en attente.
    try:
        socket.getaddrinfo("github.com", 443)
    except OSError as e:
        print(f"Nom github.com introuvable : {e}", file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
