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
# long_read") on the hybrid binning's assembly copy (work_files/assembly.fa; the other binners' contig
# names). The Illumina BAM is rebuilt here as MetaWrap2 2.1.3 builds it (minimap2 -x sr, samtools sort):
# run 1 binning kept no BAMs. SemiBin2 arguments as MetaWrap2 runs it (modules/binning.py SEMIBIN2)
# plus --sequencing-type; bins named by MetaWrap2's _adopt_bins. Reads hybrid_temp only.
rule semibin2_long_read:
    input:
        hybrid_bins=str(rules.binning.output.semibin2).replace("{assembly_type}", "hybrid"),
        r1=rules.read_qc.output.r1,
        r2=rules.read_qc.output.r2,
    output:
        semibin2=directory(TMP / "binning" / "{sample}" / "semibin2_bins"),
        bam=TMP / "binning" / "{sample}" / "work_files" / "final_pure_reads.bam",
    wildcard_constraints:
        assembly_type="hybrid_lr",
    params:
        assembly=str(TMP / "binning" / "{sample}" / "work_files" / "assembly.fa").replace(
            "{assembly_type}", "hybrid"
        ),
        work=str(TMP / "binning" / "{sample}" / "work_files"),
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
        rm -rf {params.out} {output.semibin2} {params.work} && mkdir -p {params.work}
        mamba run -n metawrap2-bins minimap2 -x sr -d {params.work}/assembly.fa.mmi {params.assembly} > {log} 2>&1
        mamba run -n metawrap2-bins bash -c 'set -o pipefail; minimap2 -ax sr -t {threads} \
            {params.work}/assembly.fa.mmi {input.r1} {input.r2} \
            | samtools sort -T {params.work}/tmp-samtools -@ {threads} -O BAM -o {output.bam} -' >> {log} 2>&1
        mamba run -n metawrap2-bins samtools index -@ {threads} -b {output.bam} >> {log} 2>&1
        tmp=$(mktemp -d)
        mamba run -n metawrap2-learned SemiBin2 single_easy_bin \
            --input-fasta {params.assembly} --input-bam {output.bam} \
            --output {params.out} --threads {threads} --min-len 1000 --compression none \
            --self-supervised --random-seed 1337 --tmpdir $tmp --engine cpu \
            --sequencing-type=long_read >> {log} 2>&1
        rm -rf $tmp
        python -c "import sys; from metawrap2.modules.binning import _adopt_bins; _adopt_bins(*sys.argv[1:])" \
            {params.out}/output_bins {output.semibin2} SemiBin2 >> {log} 2>&1
        """
