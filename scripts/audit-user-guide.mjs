import fs from "node:fs";
import path from "node:path";
import process from "node:process";

const root = process.cwd();
const appRoot = path.join(root, "src", "app");
const guideRoot = path.join(root, "docs", "user-guide");
const outputPath = path.join(root, "reports", "stailla-user-guide-audit.md");

function walk(dir) {
  if (!fs.existsSync(dir)) return [];
  return fs.readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const full = path.join(dir, entry.name);
    return entry.isDirectory() ? walk(full) : [full];
  });
}

function toRoute(file) {
  let relative = path.relative(appRoot, path.dirname(file)).split(path.sep).filter(Boolean);
  relative = relative.filter((part) => !(part.startsWith("(") && part.endsWith(")")));
  const route = "/" + relative.join("/");
  return route === "/" ? "/" : route.replace(/\/$/, "");
}

function routeLabel(route) {
  if (route === "/") return "Landing / home";
  return route.split("/").filter(Boolean).map((part) =>
    part.replace(/^\[(.*)\]$/, "$1").replace(/[-_]/g, " ")
  ).join(" / ");
}

const routeFiles = walk(appRoot).filter((file) => path.basename(file) === "page.tsx");
const routes = [...new Set(routeFiles.map(toRoute))].sort();
const guideFiles = walk(guideRoot).filter((file) => file.endsWith(".md") && path.basename(file) !== "README.md");
const guides = guideFiles.map((file) => {
  const content = fs.readFileSync(file, "utf8");
  const covers = content.match(/<!--\s*covers:\s*([^>]+)\s*-->/i)?.[1]
    .split(",").map((value) => value.trim()).filter(Boolean) ?? [];
  const status = content.match(/<!--\s*guide-status:\s*(verified|partial|unavailable)\s*-->/i)?.[1] ?? "unverified";
  const verifiedCommit = content.match(/<!--\s*verified-commit:\s*([0-9a-f]{7,40})\s*-->/i)?.[1] ?? "";
  return { file: path.relative(root, file), covers, status, verifiedCommit };
});

const covered = new Map();
for (const route of routes) {
  const matches = guides.filter((guide) => guide.covers.some((prefix) =>
    prefix === route || (prefix !== "/" && route.startsWith(prefix + "/"))
  ));
  covered.set(route, matches);
}

const missing = routes.filter((route) => covered.get(route).length === 0);
const unverified = guides.filter((guide) => guide.status !== "verified");
const lines = [
  "# Stailla User Guide Nightly Audit",
  "",
  `- Generated (UTC): ${new Date().toISOString()}`,
  `- Repository commit: ${process.env.GITHUB_SHA ?? "local-run"}`,
  `- App route pages discovered: ${routes.length}`,
  `- Guide content files discovered: ${guides.length}`,
  `- Routes without a mapped guide: ${missing.length}`,
  `- Guide files not marked verified: ${unverified.length}`,
  "",
  "> Scope limitation: this is a static route-to-documentation inventory. It does not prove that a screen, API, permission, database transaction, or end-to-end business workflow works. Do not label a feature Verified from this report alone.",
  "",
  "## Route and guide coverage",
  "",
  "| Application route | Source page | Guide mapping | Guide status |",
  "|---|---|---|---|",
];

for (const file of routeFiles.sort()) {
  const route = toRoute(file);
  const matches = covered.get(route) ?? [];
  const mapping = matches.length ? matches.map((item) => item.file).join("<br>") : "MISSING";
  const status = matches.length ? matches.map((item) => item.status).join(", ") : "Not documented";
  lines.push(`| \`${route}\` | \`${path.relative(root, file)}\` | ${mapping} | ${status} |`);
}

lines.push("", "## Guide files requiring verification", "");
if (!guides.length) lines.push("- No guide content files exist yet.");
for (const guide of guides) {
  lines.push(`- \`${guide.file}\` — status: **${guide.status}**; covers: ${guide.covers.join(", ") || "not declared"}; verified commit: ${guide.verifiedCommit || "not recorded"}`);
}
lines.push("", "## Required next actions", "");
if (missing.length) lines.push(`- Create or update beginner guides for ${missing.length} uncovered route(s), after functional verification.`);
if (unverified.length) lines.push(`- Review ${unverified.length} guide file(s) not marked verified.`);
lines.push(
  "- Inspect page components, server actions/API routes, database migrations/RPC/RLS and existing automated tests for each candidate workflow.",
  "- Verify successful and failure paths with safe test data in an approved environment; do not infer production readiness from static code.",
  "- Update guide status metadata only after evidence is recorded. Keep unsupported, hidden, incomplete or permission-blocked capabilities out of the usable instructions.",
  "- Submit guide changes through a pull request; require CI Green and a human diff review before merging.",
  "",
  "## Verification metadata contract",
  "",
  "Each substantive guide should declare HTML comments near the top:",
  "",
  "`<!-- covers: /pos, /sales -->`",
  "`<!-- guide-status: partial -->`",
  "`<!-- verified-commit: <full-or-short-commit-sha> -->`",
  "",
  "Allowed statuses: `verified`, `partial`, `unavailable`. Missing status means `unverified`.",
  ""
);

fs.mkdirSync(path.dirname(outputPath), { recursive: true });
fs.writeFileSync(outputPath, lines.join("\n"), "utf8");
console.log(`Wrote ${path.relative(root, outputPath)} for ${routes.length} route(s).`);
