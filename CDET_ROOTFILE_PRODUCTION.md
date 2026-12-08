# CDet ROOT production with GEM tracking and HEEP

The recommended GEp workflow is:

```text
cdet-replay-runs.sh (plain run-number list)
    -> cdet-replay-main.sh (single run or list; SWIF2 or ifarm)
        -> submit-cdet-gep-jobs.sh (adds each run's segment/stream jobs)
            -> run-cdet-gep-replay.sh (executes one replay job)
                -> SBS-replay/replay/replay_gep.C
                    -> cdet_gep5_*.root
```

This matches the SBS main -> submit -> run structure. The main script reads
configuration, validates the run list, prepares output directories, and
creates/starts the shared workflow. It calls the submit script once per run
to add jobs (or execute them serially on ifarm). The submit script discovers
raw files and builds each job's staging and runner arguments; it never creates
or starts a workflow. Main first calls its `--check` mode for every run so a
missing required input is caught before workflow creation. User commands below
still use the main script or the run-list wrapper; the submit interface is
normally supplied automatically by main.

This uses the **full GEp replay**, with GEMs enabled (`dogems=1`), tracking
enabled (`nontrackingmode=0`), and full output (`requiretrack=0`). In the
current companion SBS-replay checkout, `replay_gep.C` sets up CDet raw hits
and pulse candidates, and `replay_gep.odef` includes `replay_CDet.odef`, the
FT/FPP GEM definitions, SBS tracks, and HEEP definitions.

It does **not** execute the standalone `replay_CDet.C`: that macro currently
sets up CDet/ECal/HCal but does not instantiate GEM trackers or the HEEP
module. Header includes and a `dogems` parameter alone do not enable them.
The older CDet-only scripts remain available (see below).

## Setup

Run on JLab with access to SWIF2, the GEp MSS/cache storage, and compatible
Analyzer, SBS-offline and SBS-replay installations. Configure `setenv.sh`:

```bash
export SBSOFFLINE=/path/to/sbs_devel/install
export SBS_REPLAY=/path/to/SBS-replay
ANAVER='1.7.12-sbs6'
useJLABENV=0
export GEP_DATA_PATH=halla/sbs/GEp/raw
```

Keep the Analyzer version consistent with your SBS-offline build. With
`useJLABENV=1`, also configure `ANALYZER` and `JLABENV`. The checked-in paths
are account-specific; review them before use. The new scripts locate each
other relative to their own directory and do not depend on `SCRIPT_DIR`.
Use `--config /path/to/environment.sh` to source an alternative configuration.
Use a working directory without whitespace for ROOT/ACLiC compilation.

## Confirming and remembering the output directory

Before a normal submission, main shows the workflow name and output directory:

```text
Workflow: cdet_calib_v1
Output directory: /volatile/halla/sbs/<username>/cdet
Do they look good? [y/n]
```

Enter `y` to proceed. Enter `n` to type a different workflow name and output
directory, then confirm the updated values. Pressing Enter at an edit prompt
keeps that value. Local/ifarm mode only asks about the output directory.
If input ends without confirmation, nothing is submitted.

The confirmed output directory is saved as plain text in
`.cdet-replay-outdir` beside the scripts, after input checks pass. This local
file is ignored by Git and reused when you omit the output argument. Explicit
arguments take precedence. Without a saved value, the fallback is `CDET_OUT_DIR`,
then `OUT_DIR`, then `/volatile/halla/sbs/$USER/cdet`. You may set `CDET_OUT_DIR`
in your environment file. `CDET_DEFAULTS_FILE` can select a different save-file
path in an existing writable directory.

An omitted workflow name defaults to `cdet_<run>_<timestamp>` for one run or
`cdet_batch_<timestamp>` for a list. Workflow names are not saved/reused.
Use `--yes` to accept settings without a prompt in unattended scripts.
`--dry-run` previews commands without prompting, submitting, or saving defaults.

The SBS-replay checkout on the farm must contain the CDet-capable GEp macro
and output definitions described above, and the required calibration databases.
Changing the filename cannot add detector information. The runner checks each
produced ROOT file for tree `T` and these branch families before copying it:

- `earm.cdet.*`
- `sbs.gemFT.*`
- `sbs.gemFPP.*`
- `sbs.tr.*`
- `heep.*`

Branch presence does not guarantee a reconstructed track or valid HEEP
kinematics in every event. Apply the relevant track selections and
`heep.datavalid` in analysis. This is the full GEp detector configuration;
other raw-output settings can differ from the standalone CDet macro (for
example, the current GEp macro disables HCal raw-hit storage).

## Replay a text list

Create `my_runs.txt` with **one run number per line and no metadata header**:

```text
# calibration runs
5710
6077
```

Blank lines, surrounding whitespace, CRLF files, and `#` comments are accepted.
Duplicate runs and malformed lines are rejected before any submission.

```bash
# Preview commands and inputs without creating directories or submitting jobs:
./cdet-replay-runs.sh --dry-run my_runs.txt cdet_calib_v1 /volatile/halla/sbs/$USER/cdet_calib_v1

# Confirm the settings, then submit and start one workflow containing all runs:
./cdet-replay-runs.sh my_runs.txt cdet_calib_v1 /volatile/halla/sbs/$USER/cdet_calib_v1
```

The wrapper interface is:

```text
cdet-replay-runs.sh [--dry-run] [--yes] [--config FILE] RUNS.txt [WORKFLOW [OUTDIR [MAX_SEGMENT [SEGMENTS_PER_JOB [NEVENTS [RUN_ON_IFARM]]]]]]
```

After saving your preferred output directory, you can simply run:

```bash
./cdet-replay-runs.sh my_runs.txt
```

Review the proposed workflow and remembered directory, then enter `y` or `n`.
Existing commands with explicit workflow/output arguments still show the prompt.

Defaults are last segment **100 inclusive**, **one segment and one stream per
job**, **all events** (`-1`), and **SWIF2** (`0`). First physics event is 1.
`SEGMENTS_PER_JOB` must be 1; it retains the SBS-style argument position.
All runs, segments and streams in the list belong to the same workflow.
For example, request segments 0–20, each split into its available streams:

```bash
./cdet-replay-runs.sh my_runs.txt cdet_calib_v2 /volatile/halla/sbs/$USER/cdet_calib_v2 20 1
```

Use a new workflow name for each production pass. The saved output directory
can be reused for different runs; change it when replaying the same data with
the same filename settings. Existing ROOT files are not overwritten.

## Replay a single run

The main entry point follows the SBS argument order through `RUN_ON_IFARM`,
then takes optional output/workflow settings with an interactive confirmation:

```text
cdet-replay-main.sh [--dry-run] [--yes] [--config FILE] RUN_OR_LIST PREFIX FIRSTEVENT NEVENTS MAX_SEGMENT SEGMENTS_PER_JOB RUN_ON_IFARM [OUTDIR [WORKFLOW]]
```

`PREFIX` must be `gep5`. GEMs and HEEP are always enabled in this entry point.
`NEVENTS` is a per-job limit, not a total shared among jobs. `FIRSTEVENT=1`
starts with the first physics event; 0 is accepted for SBS script compatibility.
`WORKFLOW` is generated when omitted and ignored for local execution.

```bash
# Small ifarm test: segment 0, up to 10,000 events per stream, run serially:
./cdet-replay-main.sh 5710 gep5 1 10000 0 1 1 /volatile/halla/sbs/$USER/cdet_smoke

# Farm: all events, segments 0–100, one job per segment/stream:
./cdet-replay-main.sh 5710 gep5 1 -1 100 1 0 /volatile/halla/sbs/$USER/cdet_v1 cdet_5710_v1

# Use the saved output directory and confirm/edit the proposed settings:
./cdet-replay-main.sh 5710 gep5 1 -1 100 1 0
```

## Staging and output

The planner scans streams 0–2 independently and creates one job for each
existing segment/stream file, matching upstream's GEp submission behavior.
For segment 1 with all three streams present, one workflow contains:

| Job | Stream processed | Segment processed |
| --- | --- | --- |
| `cdet_5710_segment1_stream0` | 0 | 1 |
| `cdet_5710_segment1_stream1` | 1 | 1 |
| `cdet_5710_segment1_stream2` | 2 | 1 |

Each job stages its own file plus stream 0, segment 0 for run initialization
(without duplicating that input when it is itself the job's file). The replay
processes only the selected stream and segment. Missing files are skipped;
files in other streams or later segments are still submitted. Farm paths
use `/mss/halla/sbs/GEp/raw` and `/cache/halla/sbs/GEp/raw` (not `/cache/mss`).
For local runs, the planner scans the cache; ensure all desired streams are
already cached. It cannot stage missing streams during an ifarm replay.

Each job uses a private directory for `.rootrc`, ACLiC, logs and ROOT output.
The runner calls:

```cpp
replay_gep(run, nevents, firstevent, "gep5", segment, 1,
           stream, 0, 0, stream, 1, 0, 0);
```

Successful output gets `cdet_` prepended to the macro-generated filename:

```text
<OUTDIR>/rootfiles/cdet_gep5_fullreplay_5710_stream0_0_seg1_1.root
<OUTDIR>/rootfiles/cdet_gep5_fullreplay_5710_stream1_1_seg1_1.root
<OUTDIR>/rootfiles/cdet_gep5_fullreplay_5710_stream2_2_seg1_1.root
```

Event-limited files retain the macro's `firstevent` and `nevent` suffixes.
Console output is saved under `<OUTDIR>/logs/` with the segment and stream
in each log filename. Failed jobs exit nonzero and
retain their private files for diagnosis (farm retention still depends on
SWIF2). If an `add-job` call fails, the script stops without starting the
partially populated workflow. Review its state before retrying.

Normal submission prints the workflow/output settings, job counts, run/segment/
stream labels, and SWIF2's own responses (including job IDs). Full submission
commands and resource arguments are printed only with `--dry-run`. The scripts
do not automatically print the detailed workflow status report. Request it when
needed:

```bash
swif2 status cdet_calib_v1
swif2 retry-jobs cdet_calib_v1 -problem SLURM_FAILED
```

A small real ifarm replay is still required to validate your installed
libraries, DB configuration, raw data and reconstructed physics before a
large submission.

## Legacy CDet-only workflow

`submit-cdet-jobs.sh -> run-cdet-replay.sh -> replay_CDet.C` is unchanged.
Its five arguments are `RUN NEVENTS MIN_SEGMENT MAX_SEGMENT RUN_ON_IFARM`,
followed by interactive workflow/output prompts. Its ROOT files are named
`cdet_<run>_*.root`; it does not provide GEM tracking or HEEP with the current
standalone macro. `submit-many-cdet-jobs.sh` is the older wrapper with
hard-coded paths and limits. Use the new `cdet-replay-runs.sh` for this full
GEp workflow. The older SLURM compatibility scripts are separate interfaces.

## Local regression checks

```bash
python3 -m unittest discover -s tests -v
```

These tests use fake raw files and a mock SWIF2 executable. When ROOT is
available, a small synthetic replay macro also exercises the real ROOT driver,
branch validation, output naming and isolation. These are infrastructure tests,
not validation of reconstruction or calibration on real GEp data.
