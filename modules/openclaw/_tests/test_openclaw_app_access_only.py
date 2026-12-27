"""Usage: python3 test_openclaw_app_access_only.py SCRIPT"""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

SCRIPT = sys.argv.pop(1)
READ = "async function retainSessionScopedRead(e,t,n,r={}){return x(r.allowMetadataChanges?(e,t)=>!hasSessionReadAccessChanged(e,t):void 0)}"
# As 2026.11.3 and 2026.12.20 have them.
OLD = """const read = await retainSessionScopedRead(options, requireString(params, "sessionKey"), active.view.agentId);
const mcpAppHandlers = {
\t"mcp.app.formResource": h(1),
\t"mcp.app.view": mcpAppHandler(async (options) => {
\t\tconst read = await retainSessionScopedRead(options, sessionKey, agentId);
\t\tcontext.broadcastToConnIds("mcp.app.hostContextChanged", {});
\t}),
\t"mcp.app.openFile": h(2)
"""
NEW = (
    "const u=await retainSessionScopedRead(t,requireString(n,`sessionKey`),l.view.agentId);const q={'mcp.app.formResource':h(1),"
    "\"mcp.app.view\":m(async e=>{const s=await retainSessionScopedRead(e,i,a);x(`mcp.app.hostContextChanged`,{})}),\"mcp.app.openFile\":h(2)}"
)
OTHER = "const o=await retainSessionScopedRead(e,a.sessionKey,a.agentId,{allowMetadataChanges:true});const p=await retainSessionScopedRead(e,a,b)"


class AccessOnly(unittest.TestCase):
    def run_on(self, *modes, **files):
        with tempfile.TemporaryDirectory() as root:
            dist = Path(root, "dist")
            dist.mkdir()
            for name, text in {"read": READ, "other": OTHER, **files}.items():
                Path(dist, f"{name}-AbC_1-xy.mjs").write_text(text)
            done = [subprocess.run([sys.executable, SCRIPT, m, root], capture_output=True, text=True) for m in modes]
            return done, {name: Path(dist, f"{name}-AbC_1-xy.mjs").read_text() for name in ["other", *files]}

    def test_both_shapes_of_the_bundle(self):
        for text in (OLD, NEW):
            (before, apply, after), now = self.run_on("check", "apply", "check", app=text)
            self.assertEqual([before.returncode, apply.returncode, after.returncode], [1, 0, 0], apply.stderr + after.stderr)
            self.assertIn("2 of 2", before.stderr)
            self.assertEqual(now["app"].replace(", { allowMetadataChanges: true }", ""), text)
            self.assertEqual(now["app"].count("allowMetadataChanges"), 2)
            self.assertEqual(now["other"], OTHER)

    def test_a_read_in_another_handler_stays(self):
        more = NEW.replace("h(2)", "m(async e=>{const s=await retainSessionScopedRead(e,b,c)})").replace("h(1)", "m(async()=>await retainSessionScopedRead(e,y,z))")
        (apply, check), now = self.run_on("apply", "check", app=more)
        self.assertEqual([apply.returncode, check.returncode], [0, 0], apply.stderr)
        self.assertIn("retainSessionScopedRead(e,b,c)", now["app"])
        self.assertIn("retainSessionScopedRead(e,y,z)", now["app"])
        self.assertIn("retainSessionScopedRead(e,i,a, { allowMetadataChanges: true })", now["app"])

    def test_upstream_has_it(self):
        fixed = NEW.replace("agentId)", "agentId,{allowMetadataChanges:true})").replace("(e,i,a)", "(e,i,a,{allowMetadataChanges:!0})")
        (apply, check), now = self.run_on("apply", "check", app=fixed)
        self.assertEqual([apply.returncode, check.returncode], [0, 0], apply.stderr)
        self.assertIn("can go", apply.stdout)
        self.assertEqual(now["app"], fixed)

    def test_a_plain_sentence_and_nothing_written(self):
        half = NEW.replace("(e,i,a)", "(e,i,a,{allowMetadataChanges:true})")
        for files, words in (
            ({}, "in 0 files"),
            ({"app": NEW, "twin": NEW}, "in 2 files"),
            ({"app": NEW + ";" + NEW}, "2 reads for a named view and 2"),
            ({"app": NEW.replace("mcp.app.view", "mcp.app.show")}, "1 reads for a named view and 0"),
            ({"app": NEW.replace("(e,i,a)", "(e,i,a,{more:1})")}, "1 reads for a named view and 0"),
            ({"app": half}, "one has not"),
            ({"app": NEW, "read": READ.replace("allowMetadataChanges", "loose")}, "does not know"),
        ):
            (apply,), now = self.run_on("apply", **files)
            self.assertEqual(apply.returncode, 1, words)
            self.assertIn(words, apply.stderr)
            self.assertNotIn("Traceback", apply.stderr)
            self.assertEqual({k: v for k, v in now.items() if k in files}, files)


if __name__ == "__main__":
    unittest.main()
