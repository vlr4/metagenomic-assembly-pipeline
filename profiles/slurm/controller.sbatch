#!/bin/bash
# Snakemake controller as a SLURM job. Submit from the work dir that holds the repo clone and run/:
#   cd <work dir> && sbatch metagenomic-assembly-pipeline/profiles/slurm/controller.sbatch
# Extra Snakemake arguments go after the script, e.g. -n or --config 'assembly_types=["nanopore"]'.
# Diagnostics (profiles/slurm/diagnose_run.py) go to run/diag/: every DIAG_HOURS, 30 min before the
# time limit, and on exit; run/diag/latest.txt is always the newest. After the time limit, resubmit:
# Snakemake resumes (jobs still running then finish on their own).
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
SNAKEMAKE=$HOME/venvs/snakemake-9.27/bin/snakemake
DIAG_HOURS=6

diag() { python3 "$REPO/profiles/slurm/diagnose_run.py" --run-dir "$RUN" \
    --controller-log "$RUN/controller_$SLURM_JOB_ID.log" > /dev/null 2>&1; }

"$SNAKEMAKE" -s "$REPO/workflow/Snakefile" --configfile "$REPO/config/paths.yaml" \
    --profile "$REPO/profiles/slurm" --directory "$RUN" "$@" &
smk=$!

# Near the time limit: diagnostics only. Snakemake is not stopped: a clean stop would scancel the
# running jobs, while after the time limit they keep running and finish on their own.
trap 'echo "controller: time limit in 30 min; resubmit this script afterwards"; diag' USR1

( while sleep $((DIAG_HOURS * 3600)); do diag; done ) &
ticker=$!

# wait returns early when the trap fires; keep waiting until Snakemake has exited.
while true; do
    wait $smk; rc=$?
    kill -0 $smk 2> /dev/null || break
done
kill $ticker 2> /dev/null
diag
echo "controller: Snakemake exited with $rc; diagnostics in $RUN/diag/latest.txt"
exit $rc
