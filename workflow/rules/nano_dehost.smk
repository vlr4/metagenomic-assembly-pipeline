# ONT host removal: keep reads minimap2 leaves unmapped (SAM flag 4). No SAM on disk.

rule nano_dehost:
    input:
        fq=DATA / config["reads"]["ont"],
        mmi=rules.minimap2_index.output.mmi,
    output:
        fq=SHARED / "dehost" / "{sample}.ont.fastq.gz",
        host=SHARED / "dehost" / "{sample}.ont.host.fastq.gz",
    container:
        sif("dehost")
    threads: res("nano_dehost", "threads")
    resources:
        mem_mb=mem("nano_dehost"),
        runtime=res("nano_dehost", "runtime"),
    log:
        "logs/nano_dehost/{sample}.log",
    benchmark:
        "benchmarks/nano_dehost/{sample}.tsv"
    shell:
        """
        # Unmapped reads -> cleaned; primary mapped reads -> host (secondary/supplementary dropped).
        fifo={output.host}.fifo
        rm -f $fifo && mkfifo $fifo
        (samtools fastq -F 0x904 $fifo | pigz -p {threads} > {output.host}) 2> {log}.host &
        host_pid=$!
        (minimap2 -ax map-ont -t {threads} {input.mmi} {input.fq} \
            | tee $fifo \
            | samtools fastq -f 4 - \
            | pigz -p {threads} > {output.fq}) 2> {log}
        wait $host_pid
        cat {log}.host >> {log} && rm -f {log}.host $fifo
        # Read counts; -f passes uncompressed input through.
        n_in=$(( $(pigz -dcf {input.fq} | wc -l) / 4 ))
        n_kept=$(( $(pigz -dc {output.fq} | wc -l) / 4 ))
        echo "ont_reads_in: $n_in" >> {log}
        echo "ont_reads_kept: $n_kept" >> {log}
        echo "ont_host_reads: $(( n_in - n_kept ))" >> {log}
        """
