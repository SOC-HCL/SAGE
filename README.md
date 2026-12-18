# Secure Agent Guarded Environment (SAGE) - Sandbox for Third-Party AI Agents (isolated Docker + nono + firewall)

Command, folders, and images: `sage`. Complete documentation: the project Guide and Tutorial (Word documents).

**TL:DR:**
SAGE is a sandbox intended for AI agents. It builds on existing sandboxing components (NONO.sh and Docker) and provides an additional abstraction layer to simplify their use.
The agent provider fills out an HTML page and supplies a Docker image of the agent. The HTML page is used to configure the agent's permissions automatically. The agent runs in the sandbox, and the sandbox blocks anything that is not authorized.
Any AI agent or application, regardless of its technology, is compatible with SAGE as long as it is delivered as a Docker image (with or without a shell). SAGE does not execute anything in the provider's image; the agent starts directly under nono.

**Note:** This repository is currently in French. An English version is being prepared in the SAGE_EN branch.

**Note:** An AI coding agent was used for this development. Although the code has been reviewed by humans and tested in HCL preproduction environments, it has not yet undergone a penetration test or a security-focused code review. Do not use this code on servers exposed to the internet.

## Kit rules

| Location | Purpose | Is it modified? |
|---|---|---|
| `/opt/sage/` | **the kit** (this directory) | **never**: replaced wholesale on every update |
| `/etc/sage/sage.conf` | VM settings (test/prod mode, applications, versions) | **yes**, this is where settings are configured |
| `/etc/sage/apps/<appli>.yaml` | **the agent definition** (image, limits, read access, flows, actions) | **yes**, it is the only entry point per agent |
| `/etc/sage/apps/<appli>.env` | application settings, **generated** from the definition by `sage generer` | no (modify the definition) |
| `/etc/sage/secrets/<appli>/` | keys, one per flow | only through `sudo sage cle <appli> [flux]` |
| `/etc/sage/secrets/<appli>.agent/` | secrets **specific** to the agent (its password, etc.) | only through `sudo sage secret <appli> …` |
| `/etc/sage/apps/<appli>.fichiers/` | configuration files for the definition, **generated** | no (modify the definition) |
| `/etc/sage/porte/` | entry gate: access keys, certificate, generated configuration | through `sudo sage acces` and `sudo sage certificat` |
| `/var/lib/sage/<appli>/` | application data and generated files (nono profile) | no (managed by the kit) |
| `/var/log/sage/` | logs: deployments, nono audit, reports | read (SOC) |

## Install (new VM) or update

```bash
# From the Windows PC: drag sage.zip onto outils/envoyer-sur-la-vm.bat (SSH key or password),
# or manually: scp [-i <SSH key>] sage.zip <account>@<VM>:~ ; then on the VM:
sudo apt-get update && sudo apt-get install -y unzip   # once
sudo rm -rf /opt/sage.ancien
[ -d /opt/sage ] && sudo mv /opt/sage /opt/sage.ancien  # update: keep the previous kit
sudo unzip -q ~/sage.zip -d /opt && rm ~/sage.zip
sudo bash /opt/sage/sage tout test         # once, new VM; afterward (and after an update): sudo sage tout
```

The command is then available everywhere: `sudo sage <action>` (see `sudo sage aide`).
An update of the kit does not modify settings, keys, data, or logs.
To remove SAGE from the VM (return to a clean state): `sudo sage desinstaller` (first save a backup under /root; Docker and provider images are kept).

## Deploy an agent

1. **The definition**: complete it on `page/fiche-agent.html` (open in a browser, no installation), or use the `page/gabarit-agent-SAGE.csv` template imported into the page. The page validates every field and produces the `<agent>.yaml` definition.
2. **The image**: supplied by the provider as a file (`docker save`, or `podman save --format docker-archive` → `.tar`, with its SHA-256 digest supplied separately) or available in a registry.
3. **On the VM**, use one command:

```bash
sudo sage ajouter ~/mon-agent.yaml --image ~/mon-agent.tar --empreinte <sha256 supplied by the provider>
sudo sage lancer mon-agent                 # on-demand agent: launch it once in its sandbox
```

`ajouter` validates the definition and digest, loads the image, generates settings, installs the keys (demo key in test mode), deploys and launches the control: at the end, "LE BAC À SABLE TIENT".

Example definition with two APIs and a directory to read:

```yaml
agent: assistant-cr
version: "1.0"
image: fournisseur/assistant-cr:1.0
commande: "/usr/bin/python3 /app/main.py"
permanent: non

ressources:              # limits the agent must not exceed
  memoire: 2g
  cpu: 2
  processus: 256
  tmp: 256m

lecture:                 # optional: directories read in addition to /app (read-only, SOC review)
  - /etc/python3.11

flux:                    # the 1st is the main flow (usually the LLM)
  - nom: scaleway        # the agent receives SCALEWAY_BASE_URL (the nono relay)
    vers: https://api.scaleway.ai
    authentification: cle-api
    variable: SCALEWAY_API_KEY
    actions:             # only these calls pass
      - POST /v1/chat/completions
  - nom: mistral
    vers: https://api.mistral.ai
    authentification: cle-api
    variable: MISTRAL_API_KEY
    actions:
      - POST /v1/chat/completions
```

Each flow has its own key, stored in `/etc/sage/secrets/<agent>/<nom du flux>` and never readable by the agent: nono adds it itself to permitted calls. Real keys: `sudo sage cle <agent>` (all of them, one after another) or `sudo sage cle <agent> <flux>`, then `sudo sage deployer <agent>`.

## A real agent: its configuration

Market agents (opencode, OpenClaw, Hermes, Goose, etc.) need four additional items, all in the definition:

```yaml
travail: /app/data/travail          # agent working directory (always under /app/data)

variables:                          # non-secret settings, passed to the agent program only (nono: set_vars)
  HOME: /app/data                   # its state is kept under /app/data instead of /root
  XDG_CONFIG_HOME: /app/data/config
  XDG_STATE_HOME: /app/data/state   # no effect on the nono audit

secrets:                            # its own password: name only, value created on the VM
  - variable: OPENCODE_PASSWORD
    origine: generee                # or saisie (sudo sage secret …)
    porte: basic                    # the entry gate adds this to every request (basic or bearer)
    utilisateur: opencode

fichiers:                           # configuration placed in READ-ONLY mode inside the sandbox
  - chemin: /etc/opencode/opencode.json
    contenu: |
      { "update": "disable", "providers": { "scaleway": { "settings": { "baseURL": "{env:SCALEWAY_BASE_URL}/v1" } } } }
```

The definition rejects: a variable that resembles a secret, that configures the sandbox (PATH, proxies, LD_*, NONO_*), or enables
Docker; a file under `/app`, in a system area, or containing a key; a working directory outside `/app/data`;
or behavior declared "yes" that the sandbox would block anyway (installations, updates, telemetry, containers).
Variables and secrets are never passed to nono itself: the agent's `HOME` does not change the sandbox.

## Onboard a new agent, step by step

This is the method followed for opencode and applies to every agent:

1. **Receive** the image (`.tar`) from the provider, its digest through another channel, and the completed CSV template
   ("Gabarit fournisseur" button on the page), or at minimum the `docker run` command from its documentation.
2. **Pre-fill** the definition on the page: import the CSV, or use "Depuis une commande docker run" (the page translates
   `-p`, `-e`, `-v`, `--entrypoint`, etc. and lists what remains to be done), or start from the closest example.
3. **Complete** what the page flags: pinned version, API routes, state stored in `/app/data`, model fixed to
   SAGE's LLM, updates and telemetry disabled. Plain-language questions for the provider indicate where to look.
4. **Deploy in test mode**: `sudo sage ajouter` (commands provided by the page). Expected: "LE BAC À SABLE TIENT".
5. **Use it** as users will, then run `sudo sage journaux <agent>`: the end of the output says what the sandbox
   denied and what to do.
6. **Correct the definition, never the sandbox**: disable unnecessary agent configuration,
   declare legitimate behavior (SOC review), and redeploy.
7. **Keep** the final definition: it will serve as an example for the next agent of the same kind (`page/exemples/`).

The examples in the page menu have all been proven on a SAGE VM: Mistral demo (agent-chat), simple task
(agent-test), queried service (agent-interroge), and queried code agent (opencode). `page/exemples/` also contains
two kit test definitions: two APIs (agent-deux-api) and a shell-less image (agent-sans-shell).

One thing to verify with the first of these agents: the agent receives the nono relay address in `<NOM>_BASE_URL`. An agent
that is configured through a file builds the address itself (opencode: `{env:SCALEWAY_BASE_URL}/v1`); an agent that only reads
a ready-made variable (`OPENAI_BASE_URL`, `LLM_BASE_URL`, etc.) may require a small update to the kit.

## VM capacity

Agent limits must never exceed VM capacity. At `deployer` (and therefore `ajouter`), the kit checks the agent (memory <= RAM -
system reserve, CPU <= VM processors) and the sum of permanent agents; at `lancer`, `demarrer`, and `controler`, it checks
what is already running plus what is being launched. If it cannot fit: **refuse before changing anything**, with a clear message.
Reserve: `RESERVE_SYSTEME_MO` in `sage.conf` (empty = 1 GB, or 25% of RAM). `sudo sage etat` displays capacity.
The definition also sets limits: processes <= 399 (if the compromised agent launches 400: X06), `/tmp` <= half of memory.

## Readable logs

`sage lancer`, `demarrer`, and `journaux` translate nono messages into French. When an agent stops with an error, the kit
displays the end of the logs that the agent wrote itself in `/app/data` and **the probable clear-text cause** (undeclared
port, write outside `/app/data`, undeclared destination or action, memory, process, denied key).
`sudo sage journaux <agent>` also shows the latest launch of an on-demand agent and ends with **what the sandbox
denied**: each denied destination, with recommended action. If the agent does not need it (model catalog, updates,
telemetry, or a model hosted by the publisher), disable it in the agent configuration; if it needs it, declare it
as a flow in the definition. Adapt the agent's usage, never the sandbox.

## A queried agent: the entry gate

An agent called by users or applications declares an **incoming flow** (only one, for a permanent agent):

```yaml
  - nom: utilisateurs
    entrant: 8080              # port on which the agent listens in its sandbox
    authentification: cle-api  # access key required by the gate
    actions:
      - POST /v1/resume
```

No one connects directly to the sandbox: all calls pass through the VM **entry gate**, the `sage-porte` container
(rootless nginx, one per VM, created in step 60). Address: `https://<VM>:8443/<agent>/<chemin>`, with the
`Authorization: Bearer <clé d'accès>` header. Without a key or with a wrong key: 401; undeclared method: 403; undeclared path: 404.

```bash
sudo sage acces assistant-cr                  # address, actions, and access key to give to the caller
sudo sage acces assistant-cr --nouvelle-cle   # change the access key
sudo sage certificat ~/sage.crt ~/sage.key    # organization certificate (otherwise: self-signed)
sudo docker ps                                # running containers: sage-... sandboxes, sage-porte gate
sudo docker logs sage-porte                   # all calls received by the gate
```

## What about databases?

SAGE never connects an agent directly to a database. An agent that needs this data passes through
the **API** (HTTPS web service) of the application that holds it, declared like any outgoing flow: its
address, a key reserved for the agent (installed with `sudo sage cle`, never visible to the agent), and the permitted calls,
one by one. A definition that declares a database (`base:`) is rejected with this instruction; on the page, the API is declared
with "Ajouter un flux".

```yaml
  - nom: rh
    vers: https://rh.etablissement.local
    authentification: cle-api
    variable: RH_API_KEY
    actions:
      - GET /api/v1/dossiers/*
```

Why: nothing more to exploit or maintain on the VM (no relay, database, or backup), and the application team
retains control over what the key permits; SAGE itself filters and traces every call.

## Actions (details: `sudo sage aide <action>`)

```
INSTALL THE VM
sudo sage tout [test|prod]           install and deploy all applications and run controls
sudo sage verifier [test|prod]       verify the VM (does not modify anything)
sudo sage installer [test|prod]      settings, Docker, isolation, log rotation (00, 10, 20)

KEEP THE VM UP TO DATE
sudo sage versions                   show what is installed and available (does not modify anything)
sudo sage maj [--sans-systeme] [--sans-nono] [--sans-porte]
                                    Debian, Docker, nono, entry-gate nginx; rebuild and control every sandbox;
                                    roll back to previous versions if a sandbox or the gate no longer holds

MANAGE APPLICATIONS
sudo sage ajouter <fiche.yaml> [--image <fichier.tar>] [--empreinte <sha256>]
                                    everything in one command: image, definition, generer, keys, deployer, controler
sudo sage generer <appli>            generate the <appli>.env settings from the <appli>.yaml definition
sudo sage cle <appli> [flux]         install or change API keys (one per flow): masked input
sudo sage secret <appli> [VAR] [--nouveau|--afficher]
                                    secrets specific to the agent (its password, etc.)
sudo sage deployer [appli…]          build, firewall, launch (30, 40, 50; 60 = the gate)
                                    — without a name: all
sudo sage lancer <appli>             launch an on-demand agent once and show its output
sudo sage demarrer|arreter <appli>   start / stop an application (nothing is deleted)
sudo sage retirer <appli>            remove an application (keeps its definition, keys, data, and logs)
sudo sage nouvelle-appli <nom>       without a definition: create empty settings to fill in manually
sudo sage acces <appli> [--nouvelle-cle]
                                    queried agent: entry-gate address, actions, access key
sudo sage certificat <cert> <cle>    install the entry-gate certificate (provided by your certificate authority)

OBSERVE AND DEMONSTRATE
sudo sage etat                       dashboard (agents, entry gate, certificate)
sudo docker ps                       running containers
sudo sage journaux <appli> [lignes]  application output, its logs, latest launch
sudo sage traces <appli>             firewall denials, nono sessions, gate calls, reports, deployments
sudo sage diagnostic-flux <agent> [flux]   step through the agent's outgoing flows (the services it calls)

THE COMPROMISED AGENT (twin container: same rules as the application, without modifying it)
sudo sage controler [appli] [options]   run every attack, dated report (test AND prod)
                                           --categorie reseau,secrets · --test R04,S05 · --sauf X06 · --lourd
sudo sage infiltrer <appli>          open a terminal in the sandbox: "agent essayer-url <adresse>", etc.
sudo sage attaques                   catalog (must be BLOCKED / ALLOWED, severity) — does not launch anything
sudo sage demo [appli] [--sans-temoin]   before/after demo (test mode only)
```

## The compromised agent

Every application has a **twin container** (`controle`) that receives exactly the same protections (the
`x-protections` block in `docker-compose.yml`), nono profile, network, and firewall, but has
its own sandbox and directory (`/var/lib/sage/<appli>/controle`). The malicious agent
attacks the sandbox (files, network, secrets, escapes, resources): 74 lines,
including the second API and entry gate when the agent has them. For a queried agent,
control also tests the gate from the VM (without a key, wrong key, undeclared path and method). The application is neither modified nor disrupted.

## Test mode / production mode (`MODE` in `/etc/sage/sage.conf`)

- **test**: if no key has been stored, a demo key is generated; the "without sandbox" demo is available.
- **prod**: keys are mandatory, demo key is rejected; no demo (but `controler` and `infiltrer` are available).

## ⚠ Rule #1 - no containers before isolation

Activating isolation (step 20) requires that no container exist, even a stopped one: step 00 checks this.
On an already isolated VM, this rule no longer applies.

## Clean a server

Valid on any SAGE VM, regardless of its agents (does nothing if there is nothing to clean).
Docker and isolation remain in place.

```bash
# 1. Remove each agent (kit still installed; retype each name to confirm)
for a in $(sudo find /etc/sage/apps -maxdepth 1 -name '*.env' -printf '%f\n' | sed 's/\.env$//'); do sudo sage retirer "$a"; done
# 2. Clean up anything that may remain
sudo docker ps -a --format '{{.ID}} {{.Label "com.docker.compose.project"}}' | awk '$2 ~ /^sage-/ {print $1}' | xargs -r sudo docker rm -f
sudo docker network ls --format '{{.ID}} {{.Label "com.docker.compose.project"}}' | awk '$2 ~ /^sage-/ {print $1}' | xargs -r sudo docker network rm
sudo iptables -S | awk '$1=="-A" && / -j SAGE-/' | sed 's/^-A/-D/' | while read -r r; do sudo iptables $r; done
sudo iptables -S | awk '$1=="-N" && $2 ~ /^SAGE-/ {print $2}' | while read -r c; do sudo iptables -F "$c"; sudo iptables -X "$c"; done
systemctl list-units --all --plain --no-legend 'sage-*' | awk '{print $1}' | xargs -r sudo systemctl disable --now
sudo rm -f /etc/systemd/system/sage-pare-feu@.service /etc/systemd/system/multi-user.target.wants/sage-pare-feu@*.service
sudo systemctl daemon-reload
sudo docker images --format '{{.Repository}}:{{.Tag}}' | grep '^sage/' | xargs -r sudo docker image rm
sudo docker images --format '{{.ID}} {{.Repository}}' | awk '$2=="nginxinc/nginx-unprivileged" {print $1}' | sort -u | xargs -r sudo docker image rm -f
# 3. Back up (contains keys: store securely)
sudo tar --ignore-failed-read -czpf ~/sage-sauvegarde-$(date +%Y%m%d-%H%M).tgz /etc/sage /var/lib/sage /var/log/sage
# 4. Remove the kit and its directories
sudo rm -rf /opt/sage /opt/sage.ancien /usr/local/bin/sage /var/lib/sage /var/log/sage /etc/sage
```

Verify: the first two commands display `0`, the last two display nothing.

```bash
sudo docker ps -a --format '{{.Label "com.docker.compose.project"}}' | grep -c '^sage-'
sudo iptables -S | grep -c SAGE-
systemctl list-units --all --plain --no-legend 'sage-*'
ls -d /opt/sage /etc/sage /var/lib/sage /var/log/sage /usr/local/bin/sage 2>/dev/null
```

## Kit contents

```
sage              the command
VERSION
page/            fiche-agent.html (the page for completing a definition), gabarit-agent-SAGE.csv (the CSV template, in plain text)
                 and exemples/ (example definitions: proven on the VM, or to be verified against the publisher's documentation)
modeles/         sage-test.conf, sage-prod.conf, apps/agent-test.yaml (commented model definition), apps/*.env
lib/fiche.py     reads and validates a definition, generates settings (.env) and configuration files
lib/nono-fr.sed  translates nono messages shown by the kit into French
lib/             commun.sh + steps 00 to 90 (called by the command; 60 = entry gate,
                 80 = control by the compromised agent)
cage/            sandbox templates: Dockerfile (provider image + nono), docker-compose.yml (application + twin),
                 entrant.yml (queried agent), demo-sans-cage.yml (demo only), nono-profile.tpl.json,
                 entrypoint.sh (entry point for the compromised agent only)
cage/controle/   the compromised agent: Dockerfile, agent_malveillant.py, diagnostic_flux.py, agent (shortcut)
tests/           lancer.sh: tests to run before every release (bash, Python, node; no Docker or root)
```
