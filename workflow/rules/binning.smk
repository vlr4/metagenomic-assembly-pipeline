# Initial binning: MetaWrap2 binning with metaBAT2, MaxBin2, CONCOCT, SemiBin2.
# Coverage from cleaned Illumina PE (hybrid, illumina) or cleaned ONT (nanopore, --long-read-type).

BINNERS = ["metabat2", "maxbin2", "concoct", "semibin2"]


rule binning:
    input:
        contigs=assembly_contigs,
        reads=binning_reads,
        toml=rules.metawrap2_config.output.toml,
    output:
        **{b: directory(TMP / "binning" / "{sample}" / f"{b}_bins") for b in BINNERS},
    params:
        outdir=str(TMP / "binning" / "{sample}"),
        mem_gb=mem_gb,
        binners=" ".join(f"--{b}" for b in BINNERS),
        long_read=long_read_flag,
    container:
        sif("metawrap2")
    threads: res("binning", "threads")
    resources:
        mem_mb=mem("binning"),
        runtime=res("binning", "runtime"),
    log:
        "logs/{assembly_type}/binning/{sample}.log",
    benchmark:
        "benchmarks/{assembly_type}/binning/{sample}.tsv"
    shell:
        """
        metawrap2 --force binning --config {input.toml} \
            -a {input.contigs} -o {params.outdir} -t {threads} -m {params.mem_gb} \
            --keep-bams {params.long_read} {params.binners} {input.reads} > {log} 2>&1
        """
