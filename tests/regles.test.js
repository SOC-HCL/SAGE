const P = require("./charger-page.js"), assert = require("assert");
const { V } = P;
let ok = 0; const t = (nom, f) => { f(); ok++; };
const n = (r) => r.niveau;
const kit = new Set(["SCALEWAY_API_KEY", "SCALEWAY_BASE_URL"]);

t("commande", () => {
  assert.equal(n(P.verifierCommande("serve --port 4096")), V.PERMIS);
  assert.match(P.verifierCommande("serve --port 4096").raison, /point d'entrée/);
  assert.equal(n(P.verifierCommande("/usr/local/bin/opencode run bonjour")), V.PERMIS);
  assert.equal(P.verifierCommande("/usr/local/bin/opencode run bonjour").raison, "");
  assert.equal(n(P.verifierCommande("sudo opencode")), V.INTERDIT);
  assert.equal(n(P.verifierCommande("/init")), V.DEMANDE);
  assert.equal(n(P.verifierCommande("/opt/hermes/docker/entrypoint-dispatch.sh")), V.DEMANDE);
  assert.equal(n(P.verifierCommande("opencode run a; rm -rf /")), V.ERREUR);
  assert.equal(n(P.verifierCommande("echo agent-test : bac a sable de demonstration, rien a faire tourner")), V.PERMIS);
});
t("variables", () => {
  const vv = (nom, valeur) => n(P.verifierVariable({ nom, valeur }, kit));
  assert.equal(vv("XDG_CONFIG_HOME", "/app/data/config"), V.PERMIS);
  assert.equal(vv("XDG_STATE_HOME", "/app/data/state"), V.PERMIS);   // donnée à l'agent seul (set_vars)
  assert.equal(vv("PATH", "/x"), V.INTERDIT);
  assert.equal(vv("A", "x;y"), V.ERREUR);
  assert.equal(vv("HTTPS_PROXY", "http://x"), V.INTERDIT);
  assert.equal(vv("SCALEWAY_BASE_URL", "x"), V.ERREUR);
  assert.equal(vv("OPENCODE_PASSWORD", "abc"), V.INTERDIT);
  assert.equal(vv("API_SERVER_KEY", "abcdefgh"), V.INTERDIT);
  assert.equal(vv("MON_REGLAGE", "sk-abcdefghijklmnopqrstuv"), V.INTERDIT);
  assert.equal(vv("OPENCLAW_SANDBOX", "1"), V.INTERDIT);
  assert.equal(vv("OPENCLAW_SANDBOX", "0"), V.PERMIS);
  assert.equal(vv("RUNTIME", "docker"), V.INTERDIT);
  assert.equal(vv("RUNTIME", "process"), V.PERMIS);
  assert.equal(vv("SANDBOX_TYPE", "local"), V.PERMIS);
  assert.equal(vv("DOCKER_HOST", "unix:///var/run/docker.sock"), V.INTERDIT);
  assert.equal(vv("HERMES_ALLOW_ROOT_GATEWAY", "1"), V.INTERDIT);
  assert.equal(vv("HOME", "/root"), V.DEMANDE);
  assert.equal(vv("A", "x $HOME"), V.ERREUR);
  assert.equal(vv("A", 'x "y"'), V.ERREUR);
  assert.equal(vv("HERMES_DASHBOARD_BASIC_AUTH_USERNAME", "soc"), V.PERMIS);
  assert.equal(vv("API_SERVER_HOST", "0.0.0.0"), V.PERMIS);
  assert.equal(vv("NONO_X", "1"), V.INTERDIT);
});
t("secrets", () => {
  const vs = (variable, origine, noms, porte, utilisateur, entrant) => n(P.verifierSecret({ variable, origine, porte, utilisateur }, kit, new Set(noms || []), entrant));
  assert.equal(vs("OPENCODE_PASSWORD", "generee"), V.DEMANDE);
  assert.equal(vs("opencode_password", "generee"), V.ERREUR);
  assert.equal(vs("SCALEWAY_API_KEY", "saisie"), V.ERREUR);
  assert.equal(vs("HOME", "generee", ["HOME"]), V.ERREUR);
  assert.equal(vs("LD_PRELOAD", "generee"), V.INTERDIT);
  assert.equal(vs("OPENCODE_PASSWORD", "generee", [], "basic", "opencode", true), V.DEMANDE);
  assert.equal(vs("OPENCODE_PASSWORD", "generee", [], "basic", "", true), V.ERREUR);
  assert.equal(vs("OPENCODE_PASSWORD", "generee", [], "bearer", "", false), V.ERREUR);
});
t("fichiers", () => {
  const vf = (chemin, contenu) => n(P.verifierFichier({ chemin, contenu }));
  const json = JSON.stringify({ providers: { s: { settings: { baseURL: "{env:SCALEWAY_BASE_URL}/v1" }, env: ["SCALEWAY_API_KEY"] } } }, null, 2);
  assert.equal(vf("/etc/opencode/opencode.json", json), V.DEMANDE);
  assert.equal(vf("/etc/opencode/opencode.json", "{ pas du json"), V.ERREUR);
  assert.equal(vf("/etc/opencode/opencode.json", '{"apiKey": "sk-abcdefghijklmnopqrstuvwx"}'), V.INTERDIT);
  assert.equal(vf("/opt/data/config.yaml", "security:\n  allow_lazy_installs: false\n"), V.DEMANDE);
  assert.equal(vf("/opt/data/config.yaml", "api_key: monvraisecret123\n"), V.INTERDIT);
  assert.equal(vf("/opt/data/config.yaml", "api_key: ${OPENAI_API_KEY}\n"), V.DEMANDE);
  assert.equal(vf("/etc/passwd", "x"), V.INTERDIT);
  assert.equal(vf("/usr/local/bin/opencode", "x"), V.INTERDIT);
  assert.equal(vf("/app/main.py", "x"), V.INTERDIT);
  assert.equal(vf("/app/data/config/opencode/opencode.json", "{}"), V.INTERDIT);
  assert.equal(vf("/root/.config/x.json", "{}"), V.INTERDIT);
  assert.equal(vf("/etc/x/", "x"), V.ERREUR);
  assert.equal(vf("/etc/x/a.yaml", "  commence par espace"), V.ERREUR);
  assert.equal(vf("/etc/x/a.yaml", "terminal:\n  docker_volumes: [/var/run/docker.sock]\n"), V.INTERDIT);
});
t("comportements", () => {
  const c = (k) => P.COMPORTEMENTS.find(x => x.k === k);
  assert.equal(n(P.verifierComportement(c("shell"), "oui", false)), V.DEMANDE);
  assert.equal(n(P.verifierComportement(c("installe"), "oui", false)), V.INTERDIT);
  assert.equal(n(P.verifierComportement(c("navigateur"), "oui", false)), V.PASENCORE);
  assert.equal(n(P.verifierComportement(c("interface"), "oui", false)), V.ERREUR);
  assert.equal(n(P.verifierComportement(c("interface"), "oui", true)), V.DEMANDE);
  assert.equal(n(P.verifierComportement(c("maj"), "non", false)), V.PERMIS);
  assert.equal(n(P.verifierComportement(c("maj"), "", false)), V.DEMANDE);
});

// Fiche complète : opencode, puis aller-retour YAML → relecture → YAML identique
const fichierJSON = JSON.stringify({ "$schema": "https://opencode.ai/config.json", update: "disable",
  providers: { scaleway: { env: ["SCALEWAY_API_KEY"], settings: { baseURL: "{env:SCALEWAY_BASE_URL}/v1" } } } }, null, 2) + "\n";
const etat = {
  agent: { agent: "opencode", version: "2.0.11", image: "ghcr.io/anomalyco/opencode:2.0.11", livraison: "fichier", fichier: "opencode-2.0.11.tar",
           empreinte: "14894f8228abb94ba47dc7b4859698f33d56c1a3a52fae93de67cc70fb5bd803",
           commande: "/usr/local/bin/opencode run liste les fichiers", permanent: "non", memoire: "4g", cpu: "2", processus: "256", tmp: "256m" },
  flux: [{ id: 1, type: "api-cle", destination: "https://api.scaleway.ai", port: "443", auth: "cle-api", nom: "scaleway", variable: "SCALEWAY_API_KEY" }],
  actions: [{ id: 2, flux: 1, description: "chat", methode: "POST", chemin: "/v1/chat/completions" }],
  lecture: [],
  variables: [{ id: 3, nom: "HOME", valeur: "/app/data" }, { id: 4, nom: "XDG_CONFIG_HOME", valeur: "/app/data/config" }, { id: 9, nom: "NOTE", valeur: "a # b" }],
  secrets: [{ id: 5, variable: "OPENCODE_PASSWORD", origine: "generee", porte: "aucune", utilisateur: "" }],
  fichiers: [{ id: 6, chemin: "/etc/opencode/opencode.json", contenu: fichierJSON },
             { id: 7, chemin: "/opt/data/config.yaml", contenu: "# commentaire gardé\nsecurity:\n  allow_lazy_installs: false\n\nterminal:\n  backend: local\n" }],
  comportements: { shell: "oui", maj: "non", conteneurs: "non" }
};
t("fiche opencode", () => {
  const r = P.evaluer(etat);
  assert.deepEqual(r.bloquants, [], r.bloquants.join("\n"));
  assert.equal(r.kit.length, 0);
  assert.match(r.yaml, /\nvariables:\n/);
  assert.match(r.yaml, /    contenu: \|\n      \{/);
  const relu = P.ouvrirFiche(r.yaml);
  assert.deepEqual(relu.remarques, []);
  assert.equal(relu.fichiers[0].contenu, fichierJSON);
  assert.equal(relu.fichiers[1].contenu, etat.fichiers[1].contenu);
  assert.equal(relu.variables.find(x => x.nom === "NOTE").valeur, "a # b");
  const etat2 = Object.assign({}, relu, { actions: relu.actions });
  assert.equal(P.evaluer(etat2).yaml, r.yaml);
  // Le kit qui lit tout : plus d'avertissement
  P.KIT_LIT.delete("variables");
  assert.equal(P.evaluer(etat).kit.length, 1);   // une partie que le kit ne lirait pas est signalée
  P.KIT_LIT.add("variables");
});
t("ancienne fiche inchangée", () => {
  const ancienne = { agent: Object.assign({}, etat.agent), flux: etat.flux, actions: etat.actions, lecture: [{ id: 1, chemin: "/etc/python3.11" }] };
  const r = P.evaluer(ancienne);
  assert.equal(r.kit.length, 0);
  assert.doesNotMatch(r.yaml, /variables|secrets|fichiers:|travail|comportements/);
  assert.deepEqual(r.bloquants, []);
});
t("CSV", () => {
  const csv = P.GABARIT_CSV + 'variable;HOME;/app/data\nsecret;OPENCODE_PASSWORD;generee;basic;opencode\nagent;travail;/app/data/travail\nfichier;/etc/opencode/opencode.json;"{\n  ""update"": ""disable""\n}"\ncomportement;shell;oui\n';
  const r = P.importerCSV(csv);
  assert.deepEqual(r.remarques, []);
  assert.equal(r.variables[0].valeur, "/app/data");
  assert.equal(r.secrets[0].origine, "generee");
  assert.equal(r.fichiers[0].contenu, '{\n  "update": "disable"\n}');
  assert.equal(r.secrets[0].porte, "basic");
  assert.equal(r.secrets[0].utilisateur, "opencode");
  assert.equal(r.agent.travail, "/app/data/travail");
  assert.equal(r.comportements.shell, "oui");
});
t("capacité de la VM", () => {
  const a = Object.assign({}, etat.agent);
  const vm = { ram: "3900", cpu: "2" };
  assert.equal(P.capaciteVM(vm).dispo, 2876);
  assert.equal(n(P.verifierAgent(Object.assign({}, a, { memoire: "4g" }), vm).memoire), V.INTERDIT);
  assert.equal(n(P.verifierAgent(Object.assign({}, a, { memoire: "2g" }), vm).memoire), V.PERMIS);
  assert.equal(n(P.verifierAgent(Object.assign({}, a, { cpu: "4" }), vm).cpu), V.INTERDIT);
  assert.equal(n(P.verifierAgent(Object.assign({}, a, { processus: "600" }), vm).processus), V.INTERDIT);
  assert.equal(n(P.verifierAgent(Object.assign({}, a, { processus: "300" }), vm).processus), V.DEMANDE);
  assert.equal(n(P.verifierAgent(Object.assign({}, a, { memoire: "512m", tmp: "300m" }), vm).tmp), V.ERREUR);
  assert.equal(n(P.verifierAgent(Object.assign({}, a, { travail: "/workspace" }), vm).travail), V.ERREUR);
  assert.equal(n(P.verifierCommande("/usr/local/bin/opencode serve --port 0")), V.DEMANDE);
});
t("commandes de déploiement : clé SSH ou mot de passe", () => {
  const a = { agent: "agent-deux-api", livraison: "registre" };
  const avec = P.commandesDeploiement(a, { cle: "C:/Users/moi/cle", vm: "compte@vm" }).pc;
  assert.equal(avec, 'scp -i "C:/Users/moi/cle" "$HOME\\Downloads\\agent-deux-api.yaml" compte@vm:~');
  const sans = P.commandesDeploiement(a, { cle: "  ", vm: "compte@vm" }).pc;
  assert.equal(sans, 'scp "$HOME\\Downloads\\agent-deux-api.yaml" compte@vm:~');
  assert.doesNotMatch(P.commandesDeploiement(a, {}).pc, / -i /);
});
t("fiche piégée : rien d'interprétable dans les commandes à copier", () => {
  const vm = { ram: "3900", cpu: "2" }, a = Object.assign({}, etat.agent, { livraison: "fichier" });
  for (const mal of ["a.tar; curl x|sh", "$(id).tar", "a b.tar", "../../etc/x.tar", "a`id`.tar", "'a'.tar"])
    assert.equal(n(P.verifierAgent(Object.assign({}, a, { fichier: mal }), vm).fichier), V.ERREUR, mal);
  for (const bon of ["editeur-agent-1.0.tar", "images/agent.tar.gz"])
    assert.equal(P.verifierAgent(Object.assign({}, a, { fichier: bon }), vm).fichier, undefined, bon);
  const c = P.commandesDeploiement({ agent: "x;id", livraison: "fichier", fichier: "a.tar; rm -rf ~", empreinte: "$(id)" }, {});
  for (const l of [c.pc, c.vm]) { assert.doesNotMatch(l, /;|\$\(|rm -rf/); }
  assert.match(c.vm, /<agent>.*<fichier \.tar>.*<empreinte du fournisseur>/);
});
// ---------------------------------------------------------------- Bases de données : jamais en direct, par l'API
t("base de données : refusée, la consigne mène à l'API", () => {
  const r = P.verifierFlux({ id: 2, type: "base", nom: "compta", destination: "compta.etablissement.local", port: "5432" }, 0);
  assert.equal(n(r), V.INTERDIT);
  assert.match(r.raison, /ne se connecte pas directement à une base/);
  assert.match(r.raison, /API/);
  const yaml = "agent: rh\nversion: \"1.0\"\nimage: \"editeur/rh:1.0\"\ncommande: \"/app/rh\"\npermanent: non\nflux:\n"
    + "  - nom: mistral\n    vers: https://api.mistral.ai\n    authentification: cle-api\n    variable: MISTRAL_API_KEY\n"
    + "  - nom: compta\n    base: postgresql\n    vers: compta.etablissement.local\n    port: 5432\n    objets:\n      - public.employes\n"
    + "    tls: exige\n    certificat: |\n      -----BEGIN CERTIFICATE-----\n      MIIB\n      -----END CERTIFICATE-----\n";
  const relu = P.ouvrirFiche(yaml);
  assert.deepEqual(relu.flux.map(f => f.nom), ["mistral"]);                                // la base est écartée…
  assert.ok(relu.remarques.some(x => /compta/.test(x) && /API/.test(x)), relu.remarques.join(" | "));   // …avec la consigne
  assert.ok(!relu.remarques.some(x => /non comprise/.test(x)), relu.remarques.join(" | "));
  const csv = P.importerCSV("partie;type\nflux;api-cle;https://api.mistral.ai;443;cle-api;mistral;MISTRAL_API_KEY\nflux;base;;5432;postgresql;compta;compta\nobjet;compta;public.a\n");
  assert.deepEqual(csv.flux.map(f => f.nom), ["mistral"]);
  assert.ok(csv.remarques.some(x => /compta/.test(x) && /API/.test(x)));
  assert.doesNotMatch(P.GABARIT_CSV, /flux;base|objet;</);
});
console.log(ok + " groupes de tests OK");
