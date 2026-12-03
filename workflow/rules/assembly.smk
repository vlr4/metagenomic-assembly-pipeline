# Assembly: metaSPAdes with cleaned Illumina PE, plus cleaned ONT for the hybrid type;
# metaFlye (MetaWrap2 assembly -L) on cleaned ONT for the nanopore type.

rule spades:
    input:
        r1=rules.read_qc.output.r1,
        r2=rules.read_qc.output.r2,
        ont=ont_reads,
    output:
        contigs=TMP / "spades" / "{sample}" / "contigs.fasta",
    wildcard_constraints:
        assembly_type="hybrid|illumina",
    params:
        outdir=lambda wildcards, output: Path(output.contigs).parent,
        mem_gb=mem_gb,
        nanopore=nanopore_flag,
    container:
        sif("spades")
    threads: res("spades", "threads")
    resources:
        mem_mb=mem("spades"),
        runtime=res("spades", "runtime"),
    log:
        "logs/{assembly_type}/spades/{sample}.log",
    benchmark:
        "benchmarks/{assembly_type}/spades/{sample}.tsv"
    shell:
        """
        rm -rf {params.outdir}
        spades.py --meta -1 {input.r1} -2 {input.r2} {params.nanopore} \
            -t {threads} -m {params.mem_gb} -o {params.outdir} > {log} 2>&1
        """


# R10.4.1 Dorado sup -> ont-hq (Flye --nano-hq). Contigs >= 1000 bp (MetaWrap2 default -l, equal
# to binning's own minimum). No polishing. --keep-graph: named copy of Flye's GFA.
rule flye:
    input:
        ont=rules.nano_dehost.output.fq,
        toml=rules.metawrap2_config.output.toml,
    output:
        contigs=TMP / "flye" / "{sample}" / "final_assembly.fasta",
    wildcard_constraints:
        assembly_type="nanopore",
    params:
        outdir=lambda wildcards, output: Path(output.contigs).parent,
        mem_gb=mem_gb,
    container:
        sif("metawrap2")
    threads: res("flye", "threads")
    resources:
        mem_mb=mem("flye"),
        runtime=res("flye", "runtime"),
    log:
        "logs/{assembly_type}/flye/{sample}.log",
    benchmark:
        "benchmarks/{assembly_type}/flye/{sample}.tsv"
    shell:
        """
        metawrap2 --force assembly --config {input.toml} \
            -L {input.ont} --read-type ont-hq --keep-graph \
            -o {params.outdir} -t {threads} -m {params.mem_gb} > {log} 2>&1
        """
