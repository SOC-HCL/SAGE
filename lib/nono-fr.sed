# nono-fr.sed — traduit en français les messages de nono affichés par le kit (lancer, demarrer, journaux).
# Les journaux d'audit de nono ne sont pas touchés : seul l'affichage est traduit.
s/^\( *\)Capabilities:$/\1Droits dans le bac à sable :/
s/^\( *\)+ \([0-9]\+\) system\/group paths (-v to show)$/\1+ \2 chemins système de base (lecture seule)/
s/^\( *\)net  proxy$/\1réseau  par le relais de nono (flux déclarés seulement)/
s/^\( *\)mode supervised (proxy, supervisor)$/\1mode supervisé (relais réseau + superviseur)/
s/^\( *\)Applying sandbox\.\.\.$/\1mise en place du bac à sable…/
s/^Command exited with code \([0-9]\+\)\.$/Fin de l'agent (code \1)./
s/^No path denials were observed during this session\.$/nono : aucun accès à un fichier refusé pendant ce lancement./
s/^The failure may be unrelated to sandbox restrictions\.$/nono : l'échec ne vient peut-être pas des règles du bac à sable (voir la cause probable ci-dessous)./
s/^IPC denial: \([0-9]\+\) Unix socket operations\? blocked\.$/nono : \1 accès à des sockets refusé(s) :/
s/^Network denials were observed during this session:$/nono : connexions refusées pendant ce lancement :/
s/^\( *\)deny connect_intercept \([^ ]*\) (endpoint rules denied \([A-Z]*\) \([^:]*\):.*$/\1refusé : \3 \4 sur \2 (action non déclarée dans la fiche)/
s/^\( *\)deny connect \([^ ]*\) (.*not in the allowlist)$/\1refusé : connexion vers \2 (destination non déclarée)/
s/^\( *\)deny reverse \([^ ]*\) (.*in the deny list)$/\1refusé : \2 (adresse interdite par le bac à sable)/
s/^\( *\)deny reverse \([^ ]*\) (.*not in the allowlist)$/\1refusé : \2 (destination non déclarée)/
s/^\( *\)deny bind \([^ ]*\) (\(.*\))$/\1refusé : ouverture du port \2 (non déclaré)/
s/^\( *\)deny \([a-z_]*\) \([^ ]*\) (\(.*\))$/\1refusé (\2) : \3 — \4/
s/^\( *\)connect \(\/[^ ]*\) (no matching unix_socket capability.*$/\1refusé : socket \2 (non déclarée)/
s/^\( *\)\.\.\.and \([0-9]\+\) more (run `nono audit show` for the full record)$/\1… et \2 autre(s) (détail : sudo sage traces)/
s/^To allow this traffic, re-run with:$/nono : ne rien autoriser à la main — un flux légitime se déclare dans la fiche de l'agent./
/^ *--allow-[a-z-]* /d
s/^\( *\)update \([0-9.]*\) available (current: \([0-9.]*\))$/\1nono \2 disponible (installé : \3) — mise à jour : sudo sage maj/
/^ *\$ upgrade nono via/d
/^ *https:\/\/github\.com\/[^ ]*\/nono\/releases\/tag\//d
s/^.*WARN Credential not found for route '\([^']*\)'.*$/  [AVERT] nono : clé du flux \1 introuvable (sudo sage cle)/
/^ *Proxy credential warnings:$/d
/^ *credential_not_found /d
