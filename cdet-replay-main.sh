#!/bin/bash
# GEp replay with CDet, GEM tracking and HEEP output. Based on the organization
# and staging used by sbs-replay-main.sh and submit-sbs-jobs.sh.
set -e

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
config="$script_dir/setenv.sh"
dry_run=0
assume_yes=0
usage() {
    cat <<'EOF'
Usage: cdet-replay-main.sh [--dry-run] [--yes] [--config FILE] RUN_OR_LIST PREFIX FIRSTEVENT NEVENTS MAX_SEGMENT SEGMENTS_PER_JOB RUN_ON_IFARM [OUTDIR [WORKFLOW]]

RUN_OR_LIST: a run number, or a text file with one run per line (comments OK).
PREFIX: gep5. GEMs and HEEP are enabled; each segment/stream gets its own job.
FIRSTEVENT: 1 for the first physics event (0 is accepted for SBS compatibility).
NEVENTS: -1 for all events, otherwise a positive event count per job.
MAX_SEGMENT: last segment number, inclusive; scanning starts at segment 0.
SEGMENTS_PER_JOB: must be 1 for the GEp per-segment, per-stream workflow.
RUN_ON_IFARM: 0 = SWIF2, 1 = serial local execution.
OUTDIR: optional; defaults to the last confirmed output directory.
WORKFLOW: optional; defaults to a new name based on the run and current time.
Confirm the displayed settings with y, or enter n to change them.
--yes accepts the displayed settings without prompting (for unattended use).
--dry-run validates and prints commands without submitting or creating output.
EOF
}
die() { echo "ERROR: $*" >&2; exit 1; }
while [[ $# -gt 0 ]]; do
    case $1 in
        --dry-run) dry_run=1; shift ;;
        --yes|-y) assume_yes=1; shift ;;
        --config) [[ $# -ge 2 ]] || die '--config needs a filename'; config=$2; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        --*) die "Unknown option: $1" ;;
        *) break ;;
    esac
done
[[ $# -ge 7 && $# -le 9 ]] || { usage >&2; exit 1; }
run_input=$1; prefix=$2; firstevent=$3; nevents=$4
maxsegment=$5; segments_per_job=$6; run_on_ifarm=$7; outdir=${8:-}
workflow=${9:-}
[[ $prefix == gep5 ]] || die 'This entry point uses the GEp replay; PREFIX must be gep5.'
uint() { [[ $1 =~ ^[0-9]{1,9}$ ]]; }
uint "$firstevent" || die 'FIRSTEVENT must be a nonnegative integer.'
uint "$maxsegment" || die 'MAX_SEGMENT must be a nonnegative integer.'
uint "$segments_per_job" || die 'SEGMENTS_PER_JOB must be a positive integer.'
firstevent=$((10#$firstevent)); maxsegment=$((10#$maxsegment))
segments_per_job=$((10#$segments_per_job))
(( segments_per_job == 1 )) || die 'SEGMENTS_PER_JOB must be 1: each GEp segment/stream gets its own job.'
if [[ $nevents != -1 ]]; then
    uint "$nevents" || die 'NEVENTS must be -1 or a positive integer.'
    nevents=$((10#$nevents))
    (( nevents > 0 )) || die 'NEVENTS must be -1 or positive.'
fi
[[ $run_on_ifarm == 0 || $run_on_ifarm == 1 ]] || die 'RUN_ON_IFARM must be 0 or 1.'

# Validate the entire list before creating a workflow. Never feed the run list
# to a child process's stdin, or it could consume the following run numbers.
runs=()
add_run() {
    local run=$1 previous
    uint "$run" || die "Invalid run number: $run"
    run=$((10#$run))
    (( run > 0 )) || die 'Run numbers must be positive.'
    for previous in "${runs[@]}"; do
        [[ $previous != "$run" ]] || die "Duplicate run number: $run"
    done
    runs+=("$run")
}
if [[ $run_input =~ ^[0-9]+$ ]]; then
    add_run "$run_input"
else
    [[ -r $run_input ]] || die "Cannot read run list: $run_input"
    while IFS= read -r line || [[ -n $line ]]; do
        line=${line%%#*}
        # Accept surrounding whitespace and CRLF, but reject two runs per line.
        read -r run extra <<< "$line"
        [[ -n $run ]] || continue
        [[ -z $extra ]] || die "Expected one run per line: $line"
        run=${run%$'\r'}
        [[ -n $run ]] && add_run "$run"
    done < "$run_input"
fi
(( ${#runs[@]} > 0 )) || die 'Run list is empty.'

[[ -r $config ]] || die "Cannot read environment file: $config"
source "$config"
[[ -d $SBSOFFLINE && -f $SBSOFFLINE/bin/sbsenv.sh ]] || die 'Set SBSOFFLINE to the install directory in the environment file.'
[[ -f $SBS_REPLAY/replay/replay_gep.C ]] || die 'SBS_REPLAY must contain replay/replay_gep.C.'
[[ -n $ANAVER && $useJLABENV =~ ^[01]$ ]] || die 'Set ANAVER and useJLABENV in the environment file.'
if [[ $useJLABENV == 1 ]]; then
    [[ -f $ANALYZER/bin/setup.sh && -n $JLABENV ]] || die 'Set ANALYZER and JLABENV in the environment file.'
fi

# Remember only the output directory, as plain text (never source saved data).
# Explicit arguments override the saved directory and environment defaults.
defaults_file=${CDET_DEFAULTS_FILE:-$script_dir/.cdet-replay-outdir}
if [[ -z $outdir && -f $defaults_file ]]; then
    IFS= read -r outdir < "$defaults_file" || true
fi
outdir=${outdir:-${CDET_OUT_DIR:-${OUT_DIR:-/volatile/halla/sbs/$USER/cdet}}}
[[ $outdir == /* ]] || outdir="$PWD/$outdir"
if [[ -z $workflow ]]; then
    workflow_run=batch
    if (( ${#runs[@]} == 1 )); then workflow_run=${runs[0]}; fi
    workflow="cdet_${workflow_run}_$(date +%Y%m%d_%H%M%S)"
fi
while true; do
    if [[ $run_on_ifarm == 0 ]]; then printf 'Workflow: %s\n' "$workflow"; fi
    printf 'Output directory: %s\n' "$outdir"
    if (( dry_run || assume_yes )); then break; fi
    printf 'Do they look good? [y/n] '
    IFS= read -r answer || die 'No confirmation received; nothing submitted. Use --yes for unattended execution.'
    case $answer in
        [Yy]|[Yy][Ee][Ss]) break ;;
        [Nn]|[Nn][Oo])
            if [[ $run_on_ifarm == 0 ]]; then
                printf 'Enter desired workflow name (Enter keeps current): '
                IFS= read -r replacement || die 'No workflow name received; nothing submitted.'
                workflow=${replacement:-$workflow}
            fi
            printf 'Enter desired output directory (Enter keeps current): '
            IFS= read -r replacement || die 'No output directory received; nothing submitted.'
            outdir=${replacement:-$outdir}
            [[ $outdir == /* ]] || outdir="$PWD/$outdir"
            ;;
        *) echo 'Please enter y or n.' ;;
    esac
done
[[ $outdir != *$'\n'* && $outdir != *$'\r'* ]] || die 'OUTDIR must be a single-line path.'
if [[ $run_on_ifarm == 0 ]]; then
    [[ $workflow =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || die 'Supply a workflow name using letters, numbers, dots, underscores or hyphens.'
fi
data_path=${GEP_DATA_PATH:-${GEP_DARA_PATH:-halla/sbs/GEp/raw}}
# Root overrides are useful for an alternate mounted raw-data store and tests.
mss_dir="${CDET_MSS_ROOT:-/mss}/${data_path#/}"
cache_dir="${CDET_CACHE_ROOT:-/cache}/${data_path#/}"
# The submit script owns raw-file discovery and individual jobs. Check every
# run before creating the shared workflow, then submit each run into it.
submit_script="$script_dir/submit-cdet-gep-jobs.sh"
submit_args=("$prefix" "$firstevent" "$nevents" "$maxsegment" "$run_on_ifarm"
    "$outdir" "$workflow" "${ANALYZER:-}" "$SBSOFFLINE" "$SBS_REPLAY"
    "$ANAVER" "$useJLABENV" "${JLABENV:-}" "$mss_dir" "$cache_dir")
for run in "${runs[@]}"; do
    "$submit_script" --check "$run" "${submit_args[@]}" < /dev/null
done

execute() {
    if (( dry_run )); then
        printf '%q ' "$@"; printf '\n'
    else
        "$@" < /dev/null
    fi
}
if (( ! dry_run )); then
    if [[ $run_on_ifarm == 0 ]]; then command -v swif2 >/dev/null || die 'swif2 is not available.'; fi
    mkdir -p "$outdir/rootfiles" "$outdir/logs"
    saved_tmp=$(mktemp "${defaults_file}.XXXXXX") || die "Cannot save output directory to $defaults_file"
    if ! printf '%s\n' "$outdir" > "$saved_tmp" || ! mv -- "$saved_tmp" "$defaults_file"; then
        rm -f -- "$saved_tmp"
        die "Cannot save output directory to $defaults_file"
    fi
fi
if [[ $run_on_ifarm == 0 ]]; then execute swif2 create "$workflow"; fi
submit_options=()
if (( dry_run )); then submit_options+=(--dry-run); fi
for run in "${runs[@]}"; do
    "$submit_script" "${submit_options[@]}" "$run" "${submit_args[@]}" < /dev/null
done
if [[ $run_on_ifarm == 0 ]]; then
    execute swif2 run "$workflow"
    if (( ! dry_run )); then
        printf 'Workflow started: %s\nCheck status: swif2 status %s\n' "$workflow" "$workflow"
    fi
fi
