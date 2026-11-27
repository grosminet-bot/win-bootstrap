# win-bootstrap

Script de démarrage pour ouvrir un accès SSH d'administration sur un PC Windows 11.

Dans un PowerShell administrateur :

    irm https://raw.githubusercontent.com/grosminet-bot/win-bootstrap/main/enable-ssh.ps1 -OutFile enable-ssh.ps1
    powershell -ExecutionPolicy Bypass -File .\enable-ssh.ps1          # audit, ne change rien
    powershell -ExecutionPolicy Bypass -File .\enable-ssh.ps1 -Apply   # applique

Ce que fait `-Apply` : installe OpenSSH Server, démarre sshd, pose une clé publique
d'administration, et limite le port 22 aux plages Tailscale (100.64.0.0/10).
Le script contient uniquement une clé PUBLIQUE.
