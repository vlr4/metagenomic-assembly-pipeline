# Per-MAG coverage (CoverM genome) joined onto dRep's Widb.csv: cleaned Illumina PE and cleaned ONT
# reads of every sample, for the dRep winners of every assembly type.
# One CoverM call per sample and platform: cleaned read files share a name, which CoverM uses as label.

rule mag_coverage:
    input:
        genomes=rules.drep.output.final,
        work=rules.drep.output.work,
        r1=expand(rules.read_qc.output.r1, sample=SAMPLES),
        r2=expand(rules.read_qc.output.r2, sample=SAMPLES),
        ont=expand(rules.nano_dehost.output.fq, sample=SAMPLES),
    output:
        table=RES / "drep_bins" / "{assembly_type}" / "{assembly_type}_drep_coverage.tsv",
    params:
        workdir=str(TMP / "mag_coverage"),
        samples=" ".join(SAMPLES),
        methods=config["mag_coverage"]["methods"],
        mapper=config["mag_coverage"]["mapper"],
        mapper_ont=config["mag_coverage"]["mapper_ont"],
        script=SCRIPTS / "join_coverage.py",
    container:
        sif("metawrap2")
    threads: res("mag_coverage", "threads")
    resources:
        mem_mb=mem("mag_coverage"),
        runtime=res("mag_coverage", "runtime"),
    log:
        "logs/{assembly_type}/mag_coverage.log",
    benchmark:
        "benchmarks/{assembly_type}/mag_coverage.tsv"
    shell:
        """
        # CoverM needs the parent of --bam-file-cache-directory to exist.
        rm -rf {params.workdir} && mkdir -p {params.workdir}/bam {params.workdir}/ont/bam && : > {log}
        samples=({params.samples}); r1=({input.r1}); r2=({input.r2}); ont=({input.ont})
        if ls {input.genomes}/*.fa > /dev/null 2>&1; then
            for i in "${{!samples[@]}}"; do
                mamba run -n metawrap2-bins coverm genome -d {input.genomes} -x fa \
                    -1 ${{r1[$i]}} -2 ${{r2[$i]}} -p {params.mapper} -m {params.methods} --min-covered-fraction 0 \
                    --bam-file-cache-directory {params.workdir}/bam/${{samples[$i]}} \
                    -t {threads} -o {params.workdir}/${{samples[$i]}}.tsv >> {log} 2>&1
                mamba run -n metawrap2-bins coverm genome -d {input.genomes} -x fa \
                    --single ${{ont[$i]}} -p {params.mapper_ont} -m {params.methods} --min-covered-fraction 0 \
                    --bam-file-cache-directory {params.workdir}/ont/bam/${{samples[$i]}} \
                    -t {threads} -o {params.workdir}/ont/${{samples[$i]}}.tsv >> {log} 2>&1
            done
        fi
        python {params.script} --widb {input.work}/data_tables/Widb.csv --samples {params.samples} \
            --coverm-dir {params.workdir} --coverm-ont-dir {params.workdir}/ont \
            --out {output.table} >> {log} 2>&1
        """
