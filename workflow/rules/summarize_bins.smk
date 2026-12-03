# Summary (all samples): final bins as {sample}_{bin}.fa + dRep genomeInfo.
# Final bins: reassembly selection (hybrid, illumina) or refined bins (nanopore: no reassembly).


def final_bins(wildcards):
    if wildcards.assembly_type == "nanopore":
        out = rules.bin_refinement.output
    else:
        out = rules.reassembly_select.output
    return {
        k: expand(out[k], sample=SAMPLES, assembly_type=wildcards.assembly_type)
        for k in ("bins", "stats")
    }


rule summarize_bins:
    input:
        unpack(final_bins),
    output:
        bins=directory(RES / "metawrap_bins" / "{assembly_type}" / "bins"),
        info=RES / "metawrap_bins" / "{assembly_type}" / "{assembly_type}_genomeInfo.csv",
        table=RES / "metawrap_bins" / "{assembly_type}" / "{assembly_type}_bins.tsv",
    params:
        script=SCRIPTS / "summarize_bins.py",
        samples=" ".join(SAMPLES),
    container:
        sif("metawrap2")
    threads: res("summarize_bins", "threads")
    resources:
        mem_mb=mem("summarize_bins"),
        runtime=res("summarize_bins", "runtime"),
    log:
        "logs/{assembly_type}/summarize_bins.log",
    benchmark:
        "benchmarks/{assembly_type}/summarize_bins.tsv"
    shell:
        """
        python {params.script} --samples {params.samples} --bins {input.bins} \
            --stats {input.stats} --out-bins {output.bins} --out-info {output.info} \
            --out-table {output.table} > {log} 2>&1
        """
