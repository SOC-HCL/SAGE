// Tests : docker run → fiche, questions au fournisseur, exemples, gabarit en clair
const assert = require("assert");
const P = require("./charger-page.js");
const vm = { ram: "3900", cpu: "2" };
let n = 0; const ok = (t) => { n++; };

// 1. La commande de la doc d'opencode (forme réelle), sur plusieurs lignes, avec un secret en clair
let d = P.depuisDockerRun(`docker run -d \\
  -p 4096:4096 \\
  -e OPENCODE_PASSWORD=monSuperMotDePasse \\
  -v ~/.local/share/opencode:/root/.local/share/opencode \\
  ghcr.io/anomalyco/opencode:2.0.11 serve --hostname 0.0.0.0 --port 4096`);
assert.strictEqual(d.agent.image, "ghcr.io/anomalyco/opencode:2.0.11");
assert.strictEqual(d.agent.version, "2.0.11");
assert.strictEqual(d.agent.agent, "opencode");
assert.strictEqual(d.agent.permanent, "oui");
assert.strictEqual(d.agent.commande, "serve --hostname 0.0.0.0 --port 4096");
assert.ok(d.remarques.some(r => /ajouter le programme devant/.test(r)), "commande sans programme signalée");
assert.deepStrictEqual(d.secrets.map(x => [x.variable, x.origine]), [["OPENCODE_PASSWORD", "generee"]]);
assert.ok(!JSON.stringify(d).includes("monSuperMotDePasse"), "la valeur du secret n'est jamais reprise");
const ent = d.flux.find(f => f.type === "entrant"); assert.strictEqual(ent.port, "4096");
assert.ok(d.variables.some(x => x.nom === "HOME" && x.valeur === "/app/data"), "état rangé dans /app/data");
assert.strictEqual(d.comportements.interface, "oui");
assert.ok(!d.flux.some(f => f.type !== "entrant"), "sans clé d'API dans la commande : aucun flux sortant inventé");
assert.ok(d.remarques.some(r => /aucune clé d'API dans la commande/.test(r))); ok();

// 2. Chargée dans la page : les seuls bloquants restent ceux qu'il faut compléter (commande, empreinte n'est que revue)
let etat = Object.assign({ vm }, d);
etat.flux = d.flux; etat.actions = d.actions;
let ev = P.evaluer(etat);
assert.ok(ev.bloquants.length === 0 || ev.bloquants.every(b => !/secret|variable/.test(b)), ev.bloquants.join(" | ")); ok();

// 3. --entrypoint + latest + options interdites + socket Docker + fichier de config + Windows (^) et PowerShell (`)
d = P.depuisDockerRun("docker run --rm -it --privileged --network host --cap-add SYS_ADMIN -v /var/run/docker.sock:/var/run/docker.sock ^\n -v ./config.json:/etc/agent/config.json:ro --entrypoint /usr/local/bin/agent -e LOG_LEVEL=info `\n -e MISTRAL_API_KEY=sk-abcdefghijklmnopqrstuvwxyz editeur/agent:latest run --task x");
assert.strictEqual(d.agent.commande, "/usr/local/bin/agent run --task x");
assert.ok(!d.agent.version, "latest : pas de version");
assert.ok(d.remarques.some(r => /privileged/.test(r)) && d.remarques.some(r => /network host/.test(r)) && d.remarques.some(r => /socket Docker/.test(r)));
assert.ok(d.remarques.some(r => /MISTRAL_API_KEY : clé d'API → flux « mistral » \(flux connu\)/.test(r)));
const fo = d.flux.find(f => f.nom === "mistral");
assert.ok(fo && fo.type === "api-cle" && fo.variable === "MISTRAL_API_KEY" && fo.destination === "https://api.mistral.ai", "clé d'un service connu → flux complet");
{ const u = P.depuisDockerRun("docker run -e MONSERVICE_API_KEY=abc editeur/agent:1.0");
  const fu = u.flux.find(f => f.variable === "MONSERVICE_API_KEY");
  assert.ok(fu && fu.nom === "monservice" && fu.destination === "", "clé inconnue → flux à compléter");
  assert.ok(u.remarques.some(r => /flux sortant « monservice » créé : compléter l'adresse/.test(r)));
  assert.strictEqual(u.agent.livraison, "registre", "docker run : image d'un registre"); }
assert.ok(!d.flux.some(f => /scaleway/.test(f.destination || "")), "aucun service imposé");
assert.ok(!JSON.stringify(d).includes("sk-abcdefghijklmnopqrstuvwxyz"), "la valeur de la clé n'est jamais reprise");
assert.ok(!JSON.stringify(d.variables).includes("sk-abc"), "une clé d'API n'est jamais une variable");
assert.deepStrictEqual(d.fichiers.map(x => x.chemin), ["/etc/agent/config.json"]);
assert.deepStrictEqual(d.variables.map(x => x.nom), ["LOG_LEVEL"]);
assert.strictEqual(d.agent.permanent, "non");
ev = P.evaluer(Object.assign({ vm }, d));
assert.ok(ev.bloquants.some(b => /latest/.test(b)), "latest bloque");
assert.ok(ev.bloquants.some(b => /fichier/.test(b)), "fichier sans contenu bloque"); ok();

// 4. Ce qui n'est pas une commande docker run
d = P.depuisDockerRun("npm install -g opencode");
assert.ok(d.remarques[0].includes("docker run")); ok();
d = P.depuisDockerRun("podman run -p 127.0.0.1:8080:80/tcp --memory 1GB --cpus 0.5 --pids-limit 100 --tmpfs /tmp:size=128m -w /srv nginx:1.27 nginx -g daemon-off --bind 127.0.0.1");
assert.strictEqual(d.agent.memoire, "1g"); assert.strictEqual(d.agent.cpu, "0.5"); assert.strictEqual(d.agent.processus, "100"); assert.strictEqual(d.agent.tmp, "128m");
assert.strictEqual(d.flux.find(f => f.type === "entrant").port, "80");
assert.strictEqual(d.agent.travail, "/app/data/travail");
assert.ok(d.remarques.some(r => /0\.0\.0\.0/.test(r)), "écoute sur 127.0.0.1 signalée"); ok();

// 5. Les questions : YAML aller-retour et CSV aller-retour
const op = P.ouvrirFiche(P.PROFILS.opencode);
assert.ok(op.reponses.modele && /modèle gratuit/.test(op.reponses.modele));
ev = P.evaluer(Object.assign({ vm }, op));
assert.strictEqual(ev.yaml, P.PROFILS.opencode, "fiche opencode identique après aller-retour");
const csv = P.exporterCSV(Object.assign({ vm }, op));
const ri = P.importerCSV(csv);
assert.deepStrictEqual(ri.reponses, op.reponses, "réponses identiques après CSV");
assert.deepStrictEqual(ri.remarques, []); ok();

// 6. Tous les exemples du menu : aucun bloquant, aller-retour identique
for (const e of P.EXEMPLES) {
  if (e.k === "vierge") continue;
  const r = P.ouvrirFiche(P.PROFILS[e.k]);
  assert.deepStrictEqual(r.remarques, [], e.k);
  const v2 = P.evaluer(Object.assign({ vm }, r));
  assert.deepStrictEqual(v2.bloquants, [], e.k + " : " + v2.bloquants.join(" | "));
  assert.strictEqual(v2.yaml, P.PROFILS[e.k], e.k + " aller-retour");
}
ok();

// 7. Le gabarit en clair : importé vide il ne signale rien d'étrange ; rempli avec un docker run, il pré-remplit
let g = P.importerCSV(P.GABARIT_CSV);
assert.deepStrictEqual(g.remarques, []);
assert.strictEqual(g.flux.length, 0, "gabarit vierge : aucun service imposé");
const rempli = P.GABARIT_CSV.replace("agent;docker_run;;", 'agent;docker_run;"docker run -d -p 8642:8642 -e API_SERVER_KEY=x nousresearch/hermes-agent:1.2.3 gateway";')
                             .replace("question;routes;;", "question;routes;POST /v1/chat/completions;");
g = P.importerCSV(rempli);
assert.strictEqual(g.agent.image, "nousresearch/hermes-agent:1.2.3");
assert.strictEqual(g.flux.length, 1); assert.ok(g.flux.some(f => f.type === "entrant" && f.port === "8642"));
assert.deepStrictEqual(g.secrets.map(x => x.variable), ["API_SERVER_KEY"]);
assert.strictEqual(g.reponses.routes, "POST /v1/chat/completions");
assert.ok(g.remarques.every(r => r.startsWith("docker run : ")), g.remarques.join(" | ")); ok();

// 8. Le fichier gabarit livré dans le kit est exactement celui de la page
{ const fs = require("fs"), path = require("path");
  const fichier = fs.readFileSync(path.join(__dirname, "..", "page", "gabarit-agent-SAGE.csv"), "utf8").replace(/^\uFEFF/, "");
  assert.strictEqual(fichier, P.GABARIT_CSV, "page/gabarit-agent-SAGE.csv à régénérer depuis la page"); ok(); }

console.log(`${n} groupes de tests OK (docker run, questions, exemples, gabarit)`);
