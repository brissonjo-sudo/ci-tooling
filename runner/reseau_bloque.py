#!/usr/bin/env python3
"""Sort en succes si l'envoi vers l'adresse donnee est refuse par le systeme.

Un datagramme UDP refuse par le filtre systemd echoue a l'envoi (EPERM), qu'un
service ecoute ou non en face. Un simple delai depasse ne prouverait rien.
"""
import socket
import sys

with socket.socket(socket.AF_INET, socket.SOCK_DGRAM) as s:
    try:
        s.sendto(b"test", (sys.argv[1], 9))
    except PermissionError:
        sys.exit(0)
sys.exit(1)
