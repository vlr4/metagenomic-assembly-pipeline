#!/bin/bash
# Snakemake controller as a SLURM job. Submit from the work dir that holds the repo clone and run/:
#   cd <work dir> && sbatch metagenomic-assembly-pipeline/profiles/slurm/controller.sh
# Extra Snakemake arguments go after the script, e.g. -n or --config 'assembly_types=["nanopore"]'.
# Diagnostics (profiles/slurm/diagnose_run.py) go to run/diag/: every DIAG_HOURS, 30 min before the
# time limit, and on exit; run/diag/latest.txt is always the newest. After the time limit, resubmit:
# Snakemake resumes (jobs still running then finish on their own).
#
# Self-recovery: Snakemake sometimes stops seeing job completions (idle, no child processes). Every
# CHECK_MIN minutes the controller checks for a job end that was not logged within an hour; then it
# kills Snakemake hard (kill -9: its SLURM jobs are not cancelled), waits until none of the run's
# jobs is queued or running, clears the incomplete mark of outputs whose SLURM job COMPLETED, and
# restarts Snakemake with the same arguments (at most MAX_RESTARTS times). Lines starting with
# "controller:" in the controller log record each step.
#SBATCH --job-name=smk-controller
#SBATCH --partition=long
#SBATCH --time=14-00:00:00
#SBATCH --cpus-per-task=2
#SBATCH --mem=4G
#SBATCH --output=run/controller_%j.log
#SBATCH --signal=B:USR1@1800

set -u
WORK=$SLURM_SUBMIT_DIR
REPO=$WORK/metagenomic-assembly-pipeline
RUN=$WORK/run
SNAKEMAKE=${SNAKEMAKE:-$HOME/venvs/snakemake-9.27/bin/snakemake}
DIAG_HOURS=${DIAG_HOURS:-6}
CHECK_MIN=${CHECK_MIN:-30}
WAIT_MIN=${WAIT_MIN:-10}
MAX_RESTARTS=${MAX_RESTARTS:-5}

ARGS=("$@")
SMK=("$SNAKEMAKE" -s "$REPO/workflow/Snakefile" --configfile "$REPO/config/paths.yaml"
     --profile "$REPO/profiles/slurm" --directory "$RUN")
DIAG=(python3 "$REPO/profiles/slurm/diagnose_run.py" --run-dir "$RUN"
      --controller-log "$RUN/controller_$SLURM_JOB_ID.log")

say() { echo "controller: $(date '+%F %T') $*"; }
diag() { "${DIAG[@]}" > /dev/null 2>&1; }
start() { "${SMK[@]}" "${ARGS[@]}" & smk=$!; }

recover() {
    restarts=$((restarts + 1))
    say "hang detected (Snakemake missed a job completion); recovery $restarts of $MAX_RESTARTS"
    diag
    kill -9 $smk 2> /dev/null
    wait $smk 2> /dev/null
    if [ $restarts -gt $MAX_RESTARTS ]; then
        say "too many recoveries; stopping. Running jobs finish on their own; resubmit to resume."
        exit 1
    fi
    # Restarting while jobs still run would submit them twice: wait until none is left.
    until n=$("${DIAG[@]}" --active-jobs 2> /dev/null) && [ "$n" = 0 ]; do
        say "waiting for ${n:-?} running/queued job(s)"
        sleep $((WAIT_MIN * 60))
    done
    "${SMK[@]}" --unlock > /dev/null 2>&1
    # Outputs still marked incomplete although their SLURM job COMPLETED: clear the mark, or
    # rerun-incomplete would redo the job. Failed jobs keep their mark and are rerun.
    local inc ok
    inc=$("${SMK[@]}" "${ARGS[@]}" -n 2>&1 | grep -o "Incomplete output files: [^;]*" \
          | sed 's/^Incomplete output files: //' | tr ',' '\n' | sed 's/^ *//; s/ *$//' | grep -v '^$')
    if [ -n "$inc" ]; then
        ok=$(printf '%s\n' "$inc" | "${DIAG[@]}" --completed-outputs 2> /dev/null)
        if [ -n "$ok" ]; then
            say "clearing incomplete mark of $(printf "%s\n" "$ok" | wc -l) output(s) of COMPLETED jobs:" $ok
            "${SMK[@]}" --cleanup-metadata $ok > /dev/null 2>&1
        fi
    fi
    say "restarting Snakemake"
    start
}

restarts=0
start

# Near the time limit: diagnostics only. Snakemake is not stopped: a clean stop would scancel the
# running jobs, while after the time limit they keep running and finish on their own.
trap 'say "time limit in 30 min; resubmit this script afterwards"; diag' USR1

( while sleep $((DIAG_HOURS * 3600)); do diag; done ) &
ticker=$!

# Poll every minute for Snakemake's exit; check for a hang every CHECK_MIN minutes.
while true; do
    for ((i = 0; i < CHECK_MIN; i++)); do
        kill -0 $smk 2> /dev/null || break 2
        sleep 60
    done
    "${DIAG[@]}" --check-hang > /dev/null 2>&1
    [ $? -eq 3 ] && recover
done
wait $smk
rc=$?
kill $ticker 2> /dev/null
diag
say "Snakemake exited with $rc; diagnostics in $RUN/diag/latest.txt"
exit $rc
