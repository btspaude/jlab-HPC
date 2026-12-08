#!/bin/bash
# Plain run-number list wrapper; all runs share one workflow.
set -e
script_dir=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)
options=()
while [[ $# -gt 0 ]]; do
    case $1 in
        --dry-run|--yes|-y) options+=("$1"); shift ;;
        --config) [[ $# -ge 2 ]] || exit 1; options+=("$1" "$2"); shift 2 ;;
        *) break ;;
    esac
done
if [[ $# -lt 1 || $# -gt 7 || ${1:-} == --help || ${1:-} == -h ]]; then
    echo "Usage: $0 [--dry-run] [--yes] [--config FILE] RUNS.txt [WORKFLOW [OUTDIR [MAX_SEGMENT [SEGMENTS_PER_JOB [NEVENTS [RUN_ON_IFARM]]]]]]"
    echo 'Defaults: MAX_SEGMENT=100, SEGMENTS_PER_JOB=1, NEVENTS=-1, RUN_ON_IFARM=0.'
    echo 'Uses the saved output directory and a new workflow name unless provided; prompts to confirm or edit.'
    echo 'SEGMENTS_PER_JOB must be 1; each available segment/stream gets its own job in WORKFLOW.'
    [[ ${1:-} != --help && ${1:-} != -h ]] || exit 0
    exit 1
fi
[[ -f $1 ]] || { echo "Run list not found: $1" >&2; exit 1; }
exec "$script_dir/cdet-replay-main.sh" "${options[@]}" "$1" gep5 1 "${6:--1}" \
    "${4:-100}" "${5:-1}" "${7:-0}" "${3:-}" "${2:-}"
