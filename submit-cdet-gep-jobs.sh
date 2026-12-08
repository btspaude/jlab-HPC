#!/bin/bash
# Add one run's GEp/CDet segment-stream jobs to the workflow created by main,
# or execute them serially on ifarm. Does not create or start workflows.
set -e
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
mode=submit
usage() {
    cat <<'EOF'
Usage: submit-cdet-gep-jobs.sh [--check|--dry-run] RUN PREFIX FIRSTEVENT NEVENTS MAX_SEGMENT RUN_ON_IFARM OUTDIR WORKFLOW ANALYZER SBSOFFLINE SBS_REPLAY ANAVER USEJLABENV JLABENV MSS_DIR CACHE_DIR

Called by cdet-replay-main.sh with the resolved environment and data paths.
Adds one job per existing segment/stream file to an already-created workflow.
RUN_ON_IFARM=1 executes the replay runner locally instead of adding farm jobs.
--check validates inputs and reports the job count without executing commands.
--dry-run prints the job commands without executing them.
EOF
}
die() { echo "ERROR: $*" >&2; exit 1; }
case ${1:-} in
    --check) mode=check; shift ;;
    --dry-run) mode=dry-run; shift ;;
    --help|-h) usage; exit 0 ;;
esac
[[ $# -eq 16 ]] || { usage >&2; exit 1; }
run=$1; prefix=$2; firstevent=$3; nevents=$4; maxsegment=$5
run_on_ifarm=$6; outdir=$7; workflow=$8
analyzer=$9; sbsoffline=${10}; sbs_replay=${11}
anaver=${12}; use_jlab_env=${13}; jlab_env=${14}
mss_dir=${15}; cache_dir=${16}
[[ $prefix == gep5 ]] || die 'PREFIX must be gep5.'
# Main supplies canonical decimal values; reject unsafe or ambiguous arguments
# when the internal submit interface is invoked directly.
for number in "$run" "$firstevent" "$maxsegment"; do
    [[ $number =~ ^(0|[1-9][0-9]{0,8})$ ]] || die 'Expected canonical nonnegative integer arguments.'
done
(( run > 0 )) || die 'RUN must be positive.'
[[ $nevents == -1 || $nevents =~ ^[1-9][0-9]{0,8}$ ]] || die 'NEVENTS must be -1 or positive.'
[[ $run_on_ifarm == 0 || $run_on_ifarm == 1 ]] || die 'RUN_ON_IFARM must be 0 or 1.'
if [[ $run_on_ifarm == 0 ]]; then
    [[ $workflow =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || die 'Supply a valid workflow name.'
fi
scan_dir=$mss_dir
[[ $run_on_ifarm == 0 ]] || scan_dir=$cache_dir
[[ -d $scan_dir ]] || die "Raw-data directory does not exist: $scan_dir"
firstfile=${prefix}_${run}.evio.0.0
[[ -f $scan_dir/$firstfile ]] || die "Missing required first file: $scan_dir/$firstfile"

# Match upstream's GEp split: one job per existing segment/stream file.
# Missing stream 0 files must not hide files in streams 1 or 2.
job_segments=(); job_streams=()
for ((segment=0; segment<=maxsegment; segment++)); do
    for ((stream=0; stream<=2; stream++)); do
        if [[ -f $scan_dir/${prefix}_${run}.evio.${stream}.${segment} ]]; then
            job_segments+=("$segment"); job_streams+=("$stream")
        fi
    done
done
if [[ $mode == check ]]; then
    echo "Run $run: planned ${#job_segments[@]} job(s), one per segment/stream; GEMs and HEEP enabled."
    exit 0
fi
execute() {
    if [[ $mode == dry-run ]]; then
        printf '%q ' "$@"; printf '\n'
    else
        "$@" < /dev/null
    fi
}
for ((job=0; job<${#job_segments[@]}; job++)); do
    segment=${job_segments[job]}; stream=${job_streams[job]}
    inputs=(-input "$cache_dir/$firstfile" "mss:$mss_dir/$firstfile")
    file=${prefix}_${run}.evio.${stream}.${segment}
    if [[ $file != "$firstfile" ]]; then
        inputs+=(-input "$cache_dir/$file" "mss:$mss_dir/$file")
    fi
    runner=("$script_dir/run-cdet-gep-replay.sh" "$run" "$nevents" "$firstevent" "$prefix"
        "$segment" 1 "$cache_dir" "$outdir" "$run_on_ifarm"
        "$analyzer" "$sbsoffline" "$sbs_replay" "$anaver" "$use_jlab_env" "$jlab_env" "$stream")
    if [[ $run_on_ifarm == 0 ]]; then
        if [[ $mode != dry-run ]]; then
            printf 'Adding job: run %s, segment %s, stream %s\n' "$run" "$segment" "$stream"
        fi
        execute swif2 add-job -workflow "$workflow" -partition production \
            -name "cdet_${run}_segment${segment}_stream${stream}" -cores 1 \
            -disk 25GB -ram 3000MB -time 12h "${inputs[@]}" "${runner[@]}"
    else
        execute "${runner[@]}"
    fi
done
