"""Local integration checks; no JLab storage, SWIF2 jobs or real data required.

Run: python3 -m unittest discover -s tests -v
ROOT-dependent cases use a tiny fake physics macro to exercise the actual
generated driver, output checks and copy/cleanup logic, not reconstruction.
"""
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
ROOT = shutil.which("root")


class ReplayTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="cdet-tests-")
        self.addCleanup(self.temp.cleanup)
        self.base = Path(self.temp.name)
        self.offline = self.base / "offline"
        (self.offline / "bin").mkdir(parents=True)
        (self.offline / "run_replay_here").mkdir()
        (self.offline / "run_replay_here/.rootrc").touch()
        (self.offline / "bin/sbsenv.sh").write_text(
            f"export SBS={shlex.quote(str(self.offline))}\n"
        )
        self.replay = self.base / "replay"
        (self.replay / "replay").mkdir(parents=True)
        (self.replay / "replay/replay_gep.C").touch()
        for root in ("mss", "cache"):
            (self.base / root / "raw").mkdir(parents=True)
        self.config = self.base / "config.sh"
        config = dict(SBSOFFLINE=self.offline, SBS_REPLAY=self.replay,
                      ANALYZER="", ANAVER="test", useJLABENV="0", JLABENV="test",
                      GEP_DATA_PATH="raw", CDET_MSS_ROOT=self.base / "mss",
                      CDET_CACHE_ROOT=self.base / "cache")
        self.config.write_text("\n".join(
            f"{key}={shlex.quote(str(value))}" for key, value in config.items()
        ) + "\n")
        self.out = self.base / "output with spaces"
        self.bin = self.base / "bin"
        self.bin.mkdir()
        self.calls = self.base / "calls.jsonl"
        self.executable("swif2", """#!/usr/bin/env python3
import json, os, sys
with open(os.environ['CDET_TEST_CALLS'], 'a') as f:
    f.write(json.dumps(sys.argv[1:]) + '\\n')
if os.environ.get('CDET_TEST_FAIL_ADD') and sys.argv[1] == 'add-job':
    print('submission failed', file=sys.stderr)
    sys.exit(7)
if sys.argv[1] == 'add-job':
    print('job_id: 12345')
""")
        self.defaults = self.base / "saved-outdir"
        self.env = dict(os.environ, PATH=str(self.bin) + os.pathsep + os.environ["PATH"],
                        CDET_TEST_CALLS=str(self.calls), CDET_DEFAULTS_FILE=str(self.defaults))

    def executable(self, name, contents):
        path = self.bin / name
        path.write_text(contents)
        path.chmod(0o755)

    def raw(self, run, segments):
        for segment in segments:
            for stream in range(3):
                for root in ("mss", "cache"):
                    (self.base / root / "raw" /
                     f"gep5_{run}.evio.{stream}.{segment}").touch()

    def invoke(self, run="5710", dry=False, local=False, maxseg="10", group="1",
               answers=None, saved=False):
        args = [str(REPO / "cdet-replay-main.sh")]
        if answers is None:
            args += ["--yes"]
        if dry:
            args += ["--dry-run"]
        args += ["--config", str(self.config), str(run), "gep5", "1", "-1",
                 maxseg, group, "1" if local else "0"]
        if not saved:
            args += [str(self.out), "cdet_test"]
        return subprocess.run(args, cwd=self.base, env=self.env, text=True,
                              input=answers,
                              stdout=subprocess.PIPE, stderr=subprocess.STDOUT)

    def recorded(self):
        return [json.loads(line) for line in self.calls.read_text().splitlines()]

    def test_submit_script_checks_then_adds_jobs_without_managing_workflow(self):
        self.raw(5710, [0])
        script = str(REPO / "submit-cdet-gep-jobs.sh")
        args = ["5710", "gep5", "1", "-1", "0", "0", str(self.out), "cdet_test",
                "", str(self.offline), str(self.replay), "test", "0", "test",
                str(self.base / "mss/raw"), str(self.base / "cache/raw")]
        check = subprocess.run([script, "--check", *args], cwd=self.base,
                               env=self.env, text=True, capture_output=True)
        self.assertEqual(check.returncode, 0, check.stdout + check.stderr)
        self.assertIn("3 job(s)", check.stdout)
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.out.exists())
        submit = subprocess.run([script, *args], cwd=self.base,
                                env=self.env, text=True, capture_output=True)
        self.assertEqual(submit.returncode, 0, submit.stdout + submit.stderr)
        self.assertEqual([call[0] for call in self.recorded()], ["add-job"] * 3)

    def test_one_job_per_segment_stream_with_only_its_input_and_run_header(self):
        self.raw(5710, [0, 1, 3, 4, 5])
        result = self.invoke()
        self.assertEqual(result.returncode, 0, result.stdout)
        calls = self.recorded()
        self.assertEqual([call[0] for call in calls],
                         ["create"] + ["add-job"] * 15 + ["run"])
        pairs = [(segment, stream) for segment in [0, 1, 3, 4, 5] for stream in range(3)]
        for call, (segment, stream) in zip(calls[1:-1], pairs):
            at = next(i for i, arg in enumerate(call) if arg.endswith("run-cdet-gep-replay.sh"))
            self.assertEqual(call[at+1:at+7], ["5710", "-1", "1", "gep5", str(segment), "1"])
            self.assertEqual(call[at+16], str(stream))
            self.assertEqual(call[call.index("-name")+1], f"cdet_5710_segment{segment}_stream{stream}")
            self.assertEqual(call[call.index("-workflow")+1], "cdet_test")
            self.assertEqual(call[at+8], str(self.out))
            inputs = [call[i+1] for i, arg in enumerate(call) if arg == "-input"]
            expected = {str(self.base / "cache/raw/gep5_5710.evio.0.0"),
                        str(self.base / f"cache/raw/gep5_5710.evio.{stream}.{segment}")}
            self.assertEqual(set(inputs), expected)
            self.assertEqual(len(inputs), len(expected))

    def test_missing_stream_does_not_hide_other_streams_or_later_segments(self):
        self.raw(5710, [0])
        for stream, segment in [(1, 1), (2, 1), (0, 3)]:
            (self.base / f"mss/raw/gep5_5710.evio.{stream}.{segment}").touch()
        result = self.invoke()
        self.assertEqual(result.returncode, 0, result.stdout)
        jobs = [call for call in self.recorded() if call[0] == "add-job"]
        self.assertEqual([call[call.index("-name")+1] for call in jobs], [
            "cdet_5710_segment0_stream0", "cdet_5710_segment0_stream1",
            "cdet_5710_segment0_stream2", "cdet_5710_segment1_stream1",
            "cdet_5710_segment1_stream2", "cdet_5710_segment3_stream0"])

    def test_dry_run_has_no_side_effects(self):
        self.raw(5710, [0])
        result = self.invoke(dry=True)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("swif2 add-job", result.stdout)
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.out.exists())
        self.assertFalse(self.defaults.exists())

    def test_confirm_edit_and_reuse_saved_output_directory(self):
        self.raw(5710, [0])
        changed = self.base / "chosen output"
        result = self.invoke(maxseg="0", answers=f"n\ncdet_changed\n{changed}\ny\n")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("Do they look good? [y/n]", result.stdout)
        self.assertEqual(self.defaults.read_text(), str(changed) + "\n")
        self.assertFalse(self.out.exists())
        self.assertTrue((changed / "rootfiles").is_dir())
        calls = self.recorded()
        self.assertEqual(calls[0], ["create", "cdet_changed"])
        for call in calls[1:-1]:
            at = next(i for i, arg in enumerate(call) if arg.endswith("run-cdet-gep-replay.sh"))
            self.assertEqual(call[at+8], str(changed))
            self.assertEqual(call[call.index("-workflow")+1], "cdet_changed")
        result = self.invoke(maxseg="0", saved=True, dry=True)
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn(f"Output directory: {changed}", result.stdout)
        self.assertIn("Workflow: cdet_5710_", result.stdout)
        self.assertEqual(len(self.recorded()), len(calls))

    def test_confirmation_yes_and_quiet_submission_keeps_job_ids(self):
        self.raw(5710, [0])
        result = self.invoke(maxseg="0", answers="y\n")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertIn("Workflow started: cdet_test", result.stdout)
        self.assertIn("job_id: 12345", result.stdout)
        self.assertIn("Adding job: run 5710, segment 0, stream 2", result.stdout)
        for detail in ("-ram", "-disk", "-time", "run-cdet-gep-replay.sh"):
            self.assertNotIn(detail, result.stdout)
        self.assertNotIn("status", [call[0] for call in self.recorded()])

    def test_unanswered_confirmation_does_not_save_or_submit(self):
        self.raw(5710, [0])
        result = self.invoke(maxseg="0", answers="")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("No confirmation received", result.stdout)
        self.assertFalse(self.calls.exists())
        self.assertFalse(self.defaults.exists())
        self.assertFalse(self.out.exists())

    def test_plain_list_wrapper_crlf_comments_and_unterminated_line(self):
        self.raw(5710, [0])
        self.raw(6077, [0])
        runs = self.base / "runs.txt"
        runs.write_bytes(b"# comment\r\n\r\n 05710 # inline\r\n6077")
        result = subprocess.run([str(REPO / "cdet-replay-runs.sh"), "--yes", "--config", str(self.config),
                                 str(runs), "cdet_test", str(self.out), "0"],
                                cwd=self.base, env=self.env, text=True, capture_output=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = self.recorded()
        self.assertEqual([c[0] for c in calls], ["create"] + ["add-job"] * 6 + ["run"])
        for call in calls[1:-1]:
            self.assertEqual(call[call.index("-workflow")+1], "cdet_test")

    def test_reject_bad_lists_before_submission(self):
        self.raw(5710, [0])
        for contents in ("5710\nbad\n", "5710\n05710\n", "# empty\n", "5710 6077\n", "5710\n6077\n"):
            with self.subTest(contents=contents):
                runs = self.base / "runs.txt"
                runs.write_text(contents)
                result = self.invoke(run=runs)
                self.assertNotEqual(result.returncode, 0, result.stdout)
                self.assertFalse(self.calls.exists())
                self.assertFalse(self.out.exists())

    def test_reject_segment_grouping_before_submission(self):
        for group in ["0", "2"]:
            with self.subTest(group=group):
                result = self.invoke(group=group)
                self.assertNotEqual(result.returncode, 0)
                self.assertFalse(self.calls.exists())

    def test_failed_add_does_not_start_workflow(self):
        self.raw(5710, [0])
        self.env["CDET_TEST_FAIL_ADD"] = "1"
        result = self.invoke()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual([c[0] for c in self.recorded()], ["create", "add-job"])
        self.assertIn("submission failed", result.stdout)

    def prepare_root(self, missing_heep=False):
        # Only replace unavailable JLab environment setup, not replay logic.
        startup = self.base / "bash_env.sh"
        startup.write_text('source() { if [[ $1 == /site/12gev_phys/softenv.sh || $1 == /bin/setup.sh ]]; then return 0; else builtin source "$@"; fi; }\n')
        self.env["BASH_ENV"] = str(startup)
        self.executable("analyzer", "#!/bin/bash\nexec " + shlex.quote(ROOT) + ' "$@"\n')
        self.raw(5710, [0])
        families = ["earm.cdet.hit", "sbs.gemFT.track.ntrack", "sbs.gemFPP.track.ntrack", "sbs.tr.n"]
        if not missing_heep:
            families.append("heep.datavalid")
        branches = "\n".join(f'tree.Branch("{name}", &value, "value/I");' for name in families)
        (self.replay / "replay/replay_gep.C").write_text('''
#include "TFile.h"
#include "TTree.h"
#include "TSystem.h"
#include "TString.h"
void replay_gep(unsigned run, long, long, const char*, unsigned first, unsigned count,
                int maxstream, int, int, int firststream, int dogems, int requiretrack, int nontracking) {
    if (maxstream != firststream || firststream < 0 || firststream > 2 || count != 1 ||
        dogems != 1 || requiretrack != 0 || nontracking != 0)
        gSystem->Exit(8);
    TFile file(TString::Format("%s/gep5_fullreplay_%u_stream%d_%d_seg%u_%u.root",
               gSystem->Getenv("OUT_DIR"), run, firststream, maxstream, first, first+count-1), "RECREATE");
    TTree tree("T", "test");
    int value=1;
''' + branches + '''
    tree.Fill();
    tree.Write();
}
''')

    @unittest.skipUnless(ROOT, "ROOT not installed")
    def test_root_driver_branch_checks_naming_and_isolation(self):
        self.prepare_root()
        rootrc = self.base / ".rootrc"
        rootrc.write_text("# existing user configuration\n")
        result = self.invoke(local=True, maxseg="0", group="1")
        self.assertEqual(result.returncode, 0, result.stdout)
        self.assertEqual({path.name for path in (self.out / "rootfiles").glob("*.root")},
                         {f"cdet_gep5_fullreplay_5710_stream{stream}_{stream}_seg0_0.root"
                          for stream in range(3)})
        self.assertEqual({path.name for path in (self.out / "logs").glob("*.log")},
                         {f"cdet_5710_seg0_stream{stream}_first1_nevent-1.log"
                          for stream in range(3)})
        self.assertEqual(rootrc.read_text(), "# existing user configuration\n")
        self.assertFalse(list(self.base.glob("cdet_5710_*")))
        self.assertFalse(self.calls.exists())

    @unittest.skipUnless(ROOT, "ROOT not installed")
    def test_missing_heep_fails_before_copy(self):
        self.prepare_root(missing_heep=True)
        result = self.invoke(local=True, maxseg="0", group="1")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertIn("Missing branch family heep.", result.stdout)
        self.assertFalse(list((self.out / "rootfiles").glob("*.root")))


if __name__ == "__main__":
    unittest.main()
