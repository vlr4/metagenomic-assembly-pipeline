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
    wildcard_constraints:
        assembly_type="hybrid|illumina|nanopore",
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


# hybrid_lr: SemiBin2 in long-read mode (SemiBin2 2.5.0: "--sequencing-type hybrid is treated as
# long_read") on the hybrid binning's kept assembly copy + Illumina BAM. Arguments as MetaWrap2 2.1.3
# runs it (modules/binning.py SEMIBIN2) plus --sequencing-type; bins named by MetaWrap2's _adopt_bins.
rule semibin2_long_read:
    input:
        hybrid_bins=str(rules.binning.output.semibin2).replace("{assembly_type}", "hybrid"),
    output:
        semibin2=directory(TMP / "binning" / "{sample}" / "semibin2_bins"),
    wildcard_constraints:
        assembly_type="hybrid_lr",
    params:
        work=str(TMP / "binning" / "{sample}" / "work_files").replace("{assembly_type}", "hybrid"),
        out=str(TMP / "binning" / "{sample}" / "semibin2_out"),
    container:
        sif("metawrap2")
    threads: res("semibin2_long_read", "threads")
    resources:
        mem_mb=mem("semibin2_long_read"),
        runtime=res("semibin2_long_read", "runtime"),
    log:
        "logs/{assembly_type}/semibin2_long_read/{sample}.log",
    benchmark:
        "benchmarks/{assembly_type}/semibin2_long_read/{sample}.tsv"
    shell:
        """
        rm -rf {params.out} {output.semibin2}
        tmp=$(mktemp -d)
        mamba run -n metawrap2-learned SemiBin2 single_easy_bin \
            --input-fasta {params.work}/assembly.fa --input-bam {params.work}/final_pure_reads.bam \
            --output {params.out} --threads {threads} --min-len 1000 --compression none \
            --self-supervised --random-seed 1337 --tmpdir $tmp --engine cpu \
            --sequencing-type=long_read > {log} 2>&1
        rm -rf $tmp
        python -c "import sys; from metawrap2.modules.binning import _adopt_bins; _adopt_bins(*sys.argv[1:])" \
            {params.out}/output_bins {output.semibin2} SemiBin2 >> {log} 2>&1
        """
