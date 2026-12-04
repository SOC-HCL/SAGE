const P = require("./charger-page.js"), assert = require("assert");
for (const [nom, yaml] of Object.entries(P.PROFILS)) {
  const relu = Object.assign(P.ouvrirFiche(yaml), { vm: { ram: "3900", cpu: "2" } });
  assert.deepEqual(relu.remarques, [], nom);
  const r = P.evaluer(relu);
  assert.deepEqual(r.bloquants, [], nom);
  assert.equal(r.yaml, yaml, nom + " : YAML stable");
  // Aller-retour CSV : exporter puis réimporter donne la même fiche
  const csv = P.exporterCSV(relu), re = P.importerCSV(csv);
  assert.deepEqual(re.remarques, [], nom + " CSV");
  const r2 = P.evaluer(Object.assign({}, re, { vm: relu.vm }));
  assert.equal(r2.yaml, yaml, nom + " : CSV → même YAML");
}
console.log("profils + aller-retour CSV OK :", Object.keys(P.PROFILS).join(", "));
