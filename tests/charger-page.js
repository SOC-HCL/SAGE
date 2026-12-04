// Charge les règles de la page (fonctions pures) sans navigateur : le script de page/fiche-agent.html
// est évalué tel quel ; la partie INTERFACE ne s'exécute pas hors navigateur (pas de document).
const fs = require("fs"), path = require("path");
const html = fs.readFileSync(path.join(__dirname, "..", "page", "fiche-agent.html"), "utf8");
const js = html.slice(html.indexOf("<script>") + 8, html.lastIndexOf("</script>"));
const m = { exports: {} };
new Function("module", js)(m);
module.exports = m.exports;
