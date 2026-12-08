#!/bin/bash
# Full GEp reconstruction, including CDet pulse output, GEMs and HEEP.
# Called by submit-cdet-gep-jobs.sh; the older run-cdet-replay.sh is CDet-only.
set -eo pipefail
[[ $# -eq 16 ]] || { echo "Expected 16 arguments from submit-cdet-gep-jobs.sh" >&2; exit 1; }
runnum=$1; nevents=$2; firstevent=$3; prefix=$4; firstsegment=$5; nsegments=$6
export DATA_DIR=$7
outdir=$8; run_on_ifarm=$9
export ANALYZER=${10} SBSOFFLINE=${11} SBS_REPLAY=${12}
ANAVER=${13}; useJLABENV=${14}; JLABENV=${15}
stream=${16}
[[ $stream =~ ^[012]$ && $nsegments == 1 ]] || {
    echo 'Each job requires one segment and a single stream (0, 1 or 2).' >&2; exit 1;
}
[[ $prefix == gep5 ]] || { echo 'Only gep5 is supported.' >&2; exit 1; }
for number in "$runnum" "$firstevent" "$firstsegment" "$nsegments"; do
    [[ $number =~ ^[0-9]+$ ]] || exit 1
done
[[ $nevents == -1 || $nevents =~ ^[0-9]+$ ]] || exit 1
[[ $outdir == /* && $SBS_REPLAY == /* && $SBSOFFLINE == /* ]] || {
    echo 'Output and software paths must be absolute.' >&2; exit 1;
}
macro="$SBS_REPLAY/replay/replay_gep.C"
[[ -f $macro ]] || { echo "Missing replay macro: $macro" >&2; exit 1; }

MODULES=/etc/profile.d/modules.sh
if [[ $(type -t module) != function && -r $MODULES ]]; then source "$MODULES"; fi
if [[ ! -d /group/halla/modulefiles || $useJLABENV == 1 ]]; then
    source /site/12gev_phys/softenv.sh "$JLABENV"
    source "$ANALYZER/bin/setup.sh"
else
    module purge
    module use /group/halla/modulefiles
    module load "analyzer/$ANAVER"
fi
source "$SBSOFFLINE/bin/sbsenv.sh"
export ANALYZER_CONFIGPATH="$SBS_REPLAY/replay"
export DB_DIR="$SBS_REPLAY/DB"

# Isolate output, .rootrc and ACLiC, including concurrent local/ifarm jobs.
# A stale ROOT file can never be mistaken for this job's successful output.
workbase=${SWIF_JOB_WORK_DIR:-$PWD}
[[ $run_on_ifarm != 1 ]] || workbase=$PWD
[[ $workbase != *[[:space:]]* ]] || {
    echo 'Use a working directory without whitespace; ROOT ACLiC does not reliably quote its build paths.' >&2
    exit 1
}
jobdir=$(mktemp -d "$workbase/cdet_${runnum}_${firstsegment}_stream${stream}.XXXXXX")
export OUT_DIR=$jobdir LOG_DIR=$jobdir
logname="cdet_${runnum}_seg${firstsegment}_stream${stream}_first${firstevent}_nevent${nevents}.log"
mkdir -p "$outdir/rootfiles" "$outdir/logs" "$jobdir/aclic"
cleanup() {
    status=$?
    trap - EXIT
    if [[ -f $jobdir/$logname ]]; then
        cp "$jobdir/$logname" "$outdir/logs/" || status=1
    fi
    if (( status == 0 )); then
        rm -rf -- "$jobdir"
    else
        echo "Replay failed; job files retained in $jobdir" >&2
    fi
    exit "$status"
}
trap cleanup EXIT
cp "$SBS/run_replay_here/.rootrc" "$jobdir/.rootrc"
cd "$jobdir"

# Pass paths through the environment so quotes/spaces cannot break C++ code.
export CDET_REPLAY_MACRO=$macro
cat > "$jobdir/run_cdet_gep.C" <<EOF
#include "TFile.h"
#include "TTree.h"
#include "TSystem.h"
#include "TROOT.h"
#include "TString.h"
{
    TString work = gSystem->Getenv("OUT_DIR");
    gSystem->SetBuildDir(work + "/aclic", kTRUE);
    TString macro = gSystem->Getenv("CDET_REPLAY_MACRO");
    Int_t error = 0;
    if (gSystem->CompileMacro(macro, "k") == 0) {
        Error("cdet_replay", "Failed to compile/load %s", macro.Data());
        gSystem->Exit(1);
    }
    // firststream=maxstream selects this job's single stream.
    // pedestal=0, cmplots=0,
    // dogems=1, requiretrack=0 (full output), nontrackingmode=0.
    gROOT->ProcessLine("replay_gep(${runnum},${nevents},${firstevent},\"gep5\",${firstsegment},${nsegments},${stream},0,0,${stream},1,0,0);", &error);
    if (error != 0) gSystem->Exit(1);

    // Check actual output, not just header includes or macro arguments.
    void* directory = gSystem->OpenDirectory(work);
    if (!directory) gSystem->Exit(1);
    const char* entry;
    int files = 0;
    while ((entry = gSystem->GetDirEntry(directory))) {
        TString name(entry);
        if (!name.BeginsWith("gep5_") || !name.EndsWith(".root")) continue;
        TFile file(work + "/" + name, "READ");
        TTree* tree = nullptr;
        if (!file.IsZombie()) file.GetObject("T", tree);
        if (!tree) {
            Error("cdet_replay", "Missing readable T tree in %s", name.Data());
            gSystem->Exit(1);
        }
        const char* required[] = {"earm.cdet.", "sbs.gemFT.", "sbs.gemFPP.", "sbs.tr.", "heep."};
        for (const char* family : required) {
            bool found = false;
            for (int i = 0; i < tree->GetListOfBranches()->GetEntries(); ++i) {
                TString branch = tree->GetListOfBranches()->At(i)->GetName();
                if (branch.BeginsWith(family)) { found = true; break; }
            }
            if (!found) {
                Error("cdet_replay", "Missing branch family %s in %s", family, name.Data());
                gSystem->Exit(1);
            }
        }
        ++files;
    }
    gSystem->FreeDirectory(directory);
    if (!files) {
        Error("cdet_replay", "No replay ROOT files were produced");
        gSystem->Exit(1);
    }
}
EOF

analyzer -b -q "$jobdir/run_cdet_gep.C" 2>&1 | tee "$jobdir/$logname"
shopt -s nullglob
outputs=("$jobdir"/gep5_*"_${runnum}_"*.root)
(( ${#outputs[@]} > 0 )) || { echo 'No ROOT output was produced.' >&2; exit 1; }
for file in "${outputs[@]}"; do
    destination="$outdir/rootfiles/cdet_${file##*/}"
    [[ ! -e $destination ]] || { echo "Refusing to overwrite $destination" >&2; exit 1; }
done
for file in "${outputs[@]}"; do
    cp "$file" "$outdir/rootfiles/cdet_${file##*/}"
done
