const P = require("./charger-page.js"), assert = require("assert");
for (const [nom, yaml] of Object.entries(P.PROFILS)) {
  const relu = Object.assign(P.ouvrirFiche(yaml), { vm: { ram: "3900", cpu: "2" } });
  assert.deepEqual(relu.remarques, [], nom);
  const r = P.evaluer(relu);
  assert.deepEqual(r.bloquants, [], nom);
  assert.equal(r.yaml, yaml, nom + " : YAML stable");
}
console.log("profils OK :", Object.keys(P.PROFILS).join(", "));
