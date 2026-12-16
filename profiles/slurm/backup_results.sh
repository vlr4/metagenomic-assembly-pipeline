#!/bin/bash
# Copy everything from run/ that the paper needs into a backup folder (default <work dir>/backup),
# to be archived and moved off scratch later. Submit from the work dir that holds the repo clone
# and run/:
#   cd <work dir> && sbatch metagenomic-assembly-pipeline/profiles/slurm/backup_results.sh [DEST]
# Options before DEST: --with-reads (cleaned Illumina + ONT reads), --with-images (*.sif from
# <work dir>/sif). Both are large and off by default.
#
# Copied (paths relative to run/, missing ones are skipped): result/, logs/, benchmarks/,
# controller logs + diag/; assemblies (SPAdes contigs/scaffolds/paths/graphs/logs, Flye assembly/
# graph/info/logs); refined bins; per-binner and refined stats + contig->bin maps; reassembled bins,
# CheckM2 reports and selected bins; dRep tables/figures/logs; per-sample coverage tables; fastp
# reports; MetaWrap2 provenance (commands, config, environment, logs) of every step.
# Not copied: BAMs, SPAdes K*/corrected/misc, reassembly reads and per-bin assemblies, dRep data/
# (MUMmer), binning/bin_refinement work_files, per-binner bin FASTA (rebuildable from assembly +
# *_bins.contigs.tsv), reads (unless --with-reads).
# The repo at its current commit (+ uncommitted diff, config/paths.yaml) goes to DEST/pipeline/.
# After copying: rsync --checksum check against run/ (must list nothing), DEST/MANIFEST.sha256,
# sizes in the job log.
#SBATCH --job-name=backup
#SBATCH --partition=medium
#SBATCH --time=24:00:00
#SBATCH --cpus-per-task=2
#SBATCH --mem=4G
#SBATCH --output=backup_%j.log

set -euo pipefail
shopt -s nullglob
WORK=$SLURM_SUBMIT_DIR
REPO=$WORK/metagenomic-assembly-pipeline
RUN=$WORK/run

reads=0; images=0
while [ $# -gt 0 ]; do
    case $1 in
        --with-reads) reads=1 ;;
        --with-images) images=1 ;;
        -*) echo "unknown option $1" >&2; exit 2 ;;
        *) break ;;
    esac
    shift
done
DEST=$(realpath -m "${1:-$WORK/backup}")
command -v rsync > /dev/null || { echo "rsync not found" >&2; exit 1; }
say() { echo "backup: $(date '+%F %T') $*"; }

cd "$RUN"
LIST=$(mktemp)
trap 'rm -f "$LIST"' EXIT
add() { local p; for p in "$@"; do [ -e "$p" ] && echo "$p"; done >> "$LIST"; return 0; }
MW2_META=(metawrap2.log provenance.txt run_commands.txt run_config.json run_environment.json
          run.stderr run.stdout)
mw2_meta() { local d f; for d in "$@"; do for f in "${MW2_META[@]}"; do add "${d%/}/$f"; done; done; }

add result logs benchmarks diag controller_*.log shared_temp/metawrap2.toml
for d in shared_temp/read_qc/*/; do add "$d"fastp.html "$d"fastp.json; mw2_meta "$d"; done
for d in *_temp/spades/*/; do
    add "$d"{contigs.fasta,scaffolds.fasta,contigs.paths,scaffolds.paths} \
        "$d"{assembly_graph_with_scaffolds.gfa,assembly_graph.fastg,assembly_graph_after_simplification.gfa,strain_graph.gfa} \
        "$d"{spades.log,warnings.log,params.txt,dataset.info,input_dataset.yaml,run_spades.yaml,run_spades.sh}
done
for d in *_temp/flye/*/; do
    add "$d"{final_assembly.fasta,assembly_graph.flye.gfa,long_read_report.tsv,assembly_report.html,QUAST_out} \
        "$d"flye/{assembly.fasta,assembly_graph.gfa,assembly_graph.gv,assembly_info.txt,flye.log,params.json}
    mw2_meta "$d"
done
mw2_meta *_temp/binning/*/
for d in *_temp/bin_refinement/*/; do
    for f in "$d"*; do
        case $(basename "$f") in work_files|metabat2_bins|maxbin2_bins|concoct_bins|semibin2_bins) ;; *) add "$f" ;; esac
    done
done
for d in *_temp/reassembly/*/; do add "$d"reassembled_bins; mw2_meta "$d"; done
for d in *_temp/reassembly_select/*/; do
    add "$d"bins "$d"bins.stats.tsv "$d"candidates.stats.tsv "$d"checkm2/{quality_report.tsv,checkm2.log}
done
for d in *_temp/drep/*/; do add "$d"{data_tables,figures,log}; done
add *_temp/mag_coverage/*.tsv *_temp/mag_coverage/ont/*.tsv
[ $reads = 1 ] && add shared_temp/read_qc/*/final_pure_reads_{1,2}.fastq shared_temp/dehost/*.ont.fastq.gz

mkdir -p "$DEST/run"
say "copying $(wc -l < "$LIST") paths from $RUN to $DEST/run"
rsync -a -r --files-from="$LIST" ./ "$DEST/run/"
say "verifying (checksum comparison, lines below = differences)"
rsync -a -r -n --checksum --itemize-changes --files-from="$LIST" ./ "$DEST/run/" | tee "$DEST/verify.txt"
[ -s "$DEST/verify.txt" ] && say "VERIFY FAILED: see $DEST/verify.txt" && exit 1

mkdir -p "$DEST/pipeline"
git -C "$REPO" archive HEAD | tar -x -C "$DEST/pipeline"
git -C "$REPO" log -1 --format='%H %cd %s' > "$DEST/pipeline/COMMIT.txt"
git -C "$REPO" status --short >> "$DEST/pipeline/COMMIT.txt"
git -C "$REPO" diff HEAD > "$DEST/pipeline/uncommitted.diff"
cp "$REPO/config/paths.yaml" "$DEST/pipeline/config/paths.yaml"
if [ $images = 1 ]; then
    mkdir -p "$DEST/sif"; rsync -a "$WORK"/sif/*.sif "$DEST/sif/"
fi
sifs=("$WORK"/sif/*.sif)
[ ${#sifs[@]} -gt 0 ] && ( cd "$WORK"/sif && sha256sum *.sif ) > "$DEST/sif.sha256"

say "writing MANIFEST.sha256"
( cd "$DEST" && find . -type f ! -name MANIFEST.sha256 -print0 | sort -z | xargs -0 sha256sum ) \
    > "$DEST/MANIFEST.sha256"
say "sizes:"
du -sh "$DEST"
du -sh "$DEST"/run/*_temp/*
du -sh "$DEST"/run/{result,logs,benchmarks,diag,shared_temp} "$DEST"/pipeline 2> /dev/null || true
say "done: $(wc -l < "$DEST/MANIFEST.sha256") files"
