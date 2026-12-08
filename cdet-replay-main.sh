#!/bin/bash
# GEp replay with CDet, GEM tracking and HEEP output. Based on the organization
# and staging used by sbs-replay-main.sh and submit-sbs-jobs.sh.
set -e

script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
config="$script_dir/setenv.sh"
dry_run=0
usage() {
    cat <<'EOF'
Usage: cdet-replay-main.sh [--dry-run] [--config FILE] RUN_OR_LIST PREFIX FIRSTEVENT NEVENTS MAX_SEGMENT SEGMENTS_PER_JOB RUN_ON_IFARM OUTDIR [WORKFLOW]

RUN_OR_LIST: a run number, or a text file with one run per line (comments OK).
PREFIX: gep5. GEMs and HEEP are enabled; each segment/stream gets its own job.
FIRSTEVENT: 1 for the first physics event (0 is accepted for SBS compatibility).
NEVENTS: -1 for all events, otherwise a positive event count per job.
MAX_SEGMENT: last segment number, inclusive; scanning starts at segment 0.
SEGMENTS_PER_JOB: must be 1 for the GEp per-segment, per-stream workflow.
RUN_ON_IFARM: 0 = SWIF2 (WORKFLOW required), 1 = serial local execution.
OUTDIR: output directory containing rootfiles/ and logs/.
--dry-run validates and prints commands without submitting or creating output.
EOF
}
die() { echo "ERROR: $*" >&2; exit 1; }
while [[ $# -gt 0 ]]; do
    case $1 in
        --dry-run) dry_run=1; shift ;;
        --config) [[ $# -ge 2 ]] || die '--config needs a filename'; config=$2; shift 2 ;;
        --help|-h) usage; exit 0 ;;
        --*) die "Unknown option: $1" ;;
        *) break ;;
    esac
done
[[ $# -eq 8 || $# -eq 9 ]] || { usage >&2; exit 1; }
run_input=$1; prefix=$2; firstevent=$3; nevents=$4
maxsegment=$5; segments_per_job=$6; run_on_ifarm=$7; outdir=$8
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
[[ -n $outdir ]] || die 'OUTDIR cannot be empty.'
[[ $outdir == /* ]] || outdir="$PWD/$outdir"
if [[ $run_on_ifarm == 0 ]]; then
    [[ $workflow =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || die 'Supply a workflow name using letters, numbers, dots, underscores or hyphens.'
fi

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
data_path=${GEP_DATA_PATH:-${GEP_DARA_PATH:-halla/sbs/GEp/raw}}
# Root overrides are useful for an alternate mounted raw-data store and tests.
mss_dir="${CDET_MSS_ROOT:-/mss}/${data_path#/}"
cache_dir="${CDET_CACHE_ROOT:-/cache}/${data_path#/}"
scan_dir=$mss_dir
[[ $run_on_ifarm == 0 ]] || scan_dir=$cache_dir
[[ -d $scan_dir ]] || die "Raw-data directory does not exist: $scan_dir"

# Plan every run before any submission, matching upstream's GEp split:
# one job for every existing segment/stream file. Scan streams independently,
# so a missing stream 0 file does not hide files in streams 1 or 2.
job_runs=(); job_segments=(); job_streams=()
for run in "${runs[@]}"; do
    [[ -f $scan_dir/${prefix}_${run}.evio.0.0 ]] || die "Missing required first file: $scan_dir/${prefix}_${run}.evio.0.0"
    for ((segment=0; segment<=maxsegment; segment++)); do
        for ((stream=0; stream<=2; stream++)); do
            if [[ -f $scan_dir/${prefix}_${run}.evio.${stream}.${segment} ]]; then
                job_runs+=("$run"); job_segments+=("$segment"); job_streams+=("$stream")
            fi
        done
    done
done

execute() {
    printf '%q ' "$@"; printf '\n'
    if (( ! dry_run )); then "$@" < /dev/null; fi
}
echo "Planned ${#job_runs[@]} job(s) for ${#runs[@]} run(s), one job per segment/stream; GEMs and HEEP enabled."
if (( ! dry_run )); then
    if [[ $run_on_ifarm == 0 ]]; then command -v swif2 >/dev/null || die 'swif2 is not available.'; fi
    mkdir -p "$outdir/rootfiles" "$outdir/logs"
fi
if [[ $run_on_ifarm == 0 ]]; then execute swif2 create "$workflow"; fi
for ((job=0; job<${#job_runs[@]}; job++)); do
    run=${job_runs[job]}; segment=${job_segments[job]}; stream=${job_streams[job]}
    firstfile=${prefix}_${run}.evio.0.0
    inputs=(-input "$cache_dir/$firstfile" "mss:$mss_dir/$firstfile")
    file=${prefix}_${run}.evio.${stream}.${segment}
    if [[ $file != "$firstfile" ]]; then
        inputs+=(-input "$cache_dir/$file" "mss:$mss_dir/$file")
    fi
    runner=("$script_dir/run-cdet-gep-replay.sh" "$run" "$nevents" "$firstevent" "$prefix"
        "$segment" 1 "$cache_dir" "$outdir" "$run_on_ifarm"
        "${ANALYZER:-}" "$SBSOFFLINE" "$SBS_REPLAY" "$ANAVER" "$useJLABENV" "${JLABENV:-}" "$stream")
    if [[ $run_on_ifarm == 0 ]]; then
        execute swif2 add-job -workflow "$workflow" -partition production \
            -name "cdet_${run}_segment${segment}_stream${stream}" -cores 1 \
            -disk 25GB -ram 3000MB -time 12h "${inputs[@]}" "${runner[@]}"
    else
        execute "${runner[@]}"
    fi
done
if [[ $run_on_ifarm == 0 ]]; then
    execute swif2 run "$workflow"
    execute swif2 status "$workflow"
fi
