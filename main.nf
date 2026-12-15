// Port of toil_pindel v1.2.0. Like Toil, it runs `pindel.pl -process <stage>` as
// separate cluster jobs: one per BAM to collect candidate reads, one per contig to
// call, one to merge and flag. pindel holds every candidate read of a contig in
// memory, so one job per contig keeps a deep genome within reach of a normal node.
// Parameters mirror the pindel.pl flags one to one.

params.outdir = null
params.tumour = null
params.normal = null
params.genomefa = null
params.species = null
params.assembly = null
params.exclude = ''
params.genes = null
params.simrep = null
params.unmatched = null
// pindel.pl -filter: the genomic or the targeted rule set. A caller picks one
// with `targeted` and keeps both paths in its site config; `filter` overrides both.
params.filter = null
params.filter_genomic = null
params.filter_targeted = null
params.targeted = false
params.badloci = null
params.seqtype = 'WGS'

// Flags that every stage of pindel.pl needs. All stages must agree on them.
def commonArgs(tumour, normal, genomefa, badloci) {
    return [
        "-tumour ${tumour}",
        "-normal ${normal}",
        "-reference ${genomefa}",
        "-species ${params.species}",
        "-assembly ${params.assembly}",
        params.exclude ? "-exclude '${params.exclude}'" : '',
        badloci ? "-badloci ${badloci}" : '',
        "-seqtype ${params.seqtype}",
    ].findAll { arg -> arg }.join(' ')
}

// pindel.pl's own -exclude rule: each entry is a whole-name pattern, `%` a wildcard.
def isExcluded(contig) {
    return (params.exclude ?: '').tokenize(',').any { entry -> contig ==~ entry.replaceFirst('%', '.+') }
}

// Collect the candidate reads of one BAM, one file per contig.
process PINDEL_INPUT {
    tag "${role}"
    // Sanger's quay.io/wtsicgp/cgppindel:3.11.1, mirrored unchanged (same manifest digest)
    container 'ghcr.io/shahcompbio/cgppindel:3.11.1'

    input:
    tuple val(role), val(index)
    path tumour
    path normal
    path genomefa
    path badloci
    path sidecars

    output:
    tuple val(role), env('SAMPLE'), path('tmpPindel/*/*.txt.gz', arity: '1..*'), emit: reads

    script:
    """
    pindel_stage.sh -process input -index ${index} -noflag -cpus ${task.cpus} \\
        ${commonArgs(tumour, normal, genomefa, badloci)}

    # pindel.pl names the folder after the BAM's sample
    for f in tmpPindel/*/*.txt.gz; do SAMPLE=\$(basename "\$(dirname "\$f")"); done
    """

    stub:
    """
    SAMPLE=${role}
    mkdir -p tmpPindel/${role}
    cut -f 1 ${genomefa}.fai | while read -r contig; do echo | gzip > "tmpPindel/${role}/\$contig.txt.gz"; done
    """
}

// Call one contig and convert the calls to VCF.
process PINDEL_CALL {
    tag "${contig}"
    container 'ghcr.io/shahcompbio/cgppindel:3.11.1'

    input:
    // reads_gb sizes the memory request in nextflow.config
    tuple val(contig), val(reads_gb), val(tumour_sample), path(tumour_reads, stageAs: 'tumour/*'), val(normal_sample), path(normal_reads, stageAs: 'normal/*')
    path tumour
    path normal
    path genomefa
    path badloci
    path sidecars

    output:
    path 'tmpPindel/vcf/*', arity: '1..*', emit: parts

    script:
    // pindel.pl opens both sample folders, even when one has no reads here. With
    // a single contig in place, -index 1 always means that contig.
    """
    mkdir -p tmpPindel/${tumour_sample} tmpPindel/${normal_sample}
    for f in tumour/*.txt.gz; do [ ! -e "\$f" ] || ln -s "\$PWD/\$f" tmpPindel/${tumour_sample}/; done
    for f in normal/*.txt.gz; do [ ! -e "\$f" ] || ln -s "\$PWD/\$f" tmpPindel/${normal_sample}/; done

    for stage in pindel pin2vcf; do
        pindel_stage.sh -process \$stage -index 1 -noflag -cpus ${task.cpus} \\
            ${commonArgs(tumour, normal, genomefa, badloci)}
    done
    """

    stub:
    """
    mkdir -p tmpPindel/vcf
    touch "tmpPindel/vcf/${contig}_pindel.vcf"
    """
}

// Merge the contigs and flag the calls. Flagging writes <T>_vs_<N>.germline.bed.
process PINDEL_MERGE_FLAG {
    container 'ghcr.io/shahcompbio/cgppindel:3.11.1'
    publishDir params.outdir, mode: 'copy'

    input:
    path parts, stageAs: 'tmpPindel/vcf/*'
    path tumour
    path normal
    path genomefa
    path badloci
    path sidecars
    path genes
    path simrep
    path unmatched
    path filter

    output:
    path '*.flagged.vcf.gz', emit: vcf
    path '*.flagged.vcf.gz.tbi', emit: tbi
    path '*_mt.bam', emit: mt_bam
    path '*_mt.bam.bai', emit: mt_bai
    path '*_wt.bam', emit: wt_bam
    path '*_wt.bam.bai', emit: wt_bai
    path '*.germline.bed', emit: germline_bed

    script:
    """
    pindel_stage.sh -process merge -index 1 -noflag -cpus ${task.cpus} \\
        ${commonArgs(tumour, normal, genomefa, badloci)}

    pindel_stage.sh -process flag -index 1 -cpus ${task.cpus} \\
        ${commonArgs(tumour, normal, genomefa, badloci)} \\
        -genes ${genes} -simrep ${simrep} -unmatched ${unmatched} -filter ${filter}
    """

    stub:
    """
    touch T_vs_N.flagged.vcf.gz T_vs_N.flagged.vcf.gz.tbi T_vs_N.germline.bed
    touch T_vs_N_mt.bam T_vs_N_mt.bam.bai T_vs_N_wt.bam T_vs_N_wt.bam.bai
    """
}

workflow {
    main:
    def tumour = file(params.tumour, checkIfExists: true)
    def normal = file(params.normal, checkIfExists: true)
    def genomefa = file(params.genomefa, checkIfExists: true)
    def fai = file("${params.genomefa}.fai", checkIfExists: true)
    def badloci = params.badloci ? file(params.badloci, checkIfExists: true) : []
    def filter = file(params.filter ?: (params.targeted ? params.filter_targeted : params.filter_genomic), checkIfExists: true)
    def flag_files = [params.genes, params.simrep, params.unmatched].collect { f -> file(f, checkIfExists: true) }

    // A .bas beside the BAM gives cgpPindel each read group's insert size.
    // Toil read it in place, so stage it whenever it exists.
    def sidecars = [tumour, normal].collect { b -> file("${b}.bai", checkIfExists: true) } +
        [tumour, normal].collect { b -> file("${b}.bas") }.findAll { f -> f.exists() } +
        (params.badloci ? [file("${params.badloci}.tbi", checkIfExists: true)] : []) +
        [fai]
    def flag_sidecars = sidecars + [params.genes, params.simrep, params.unmatched].collect { f -> file("${f}.tbi", checkIfExists: true) }

    def contigs = fai.readLines().collect { line -> line.tokenize('\t')[0] }.findAll { contig -> !isExcluded(contig) }

    PINDEL_INPUT(channel.of(['tumour', 1], ['normal', 2]), tumour, normal, genomefa, badloci, sidecars)

    // One task per contig that has candidate reads in either sample.
    def per_contig = PINDEL_INPUT.out.reads
        .collect(flat: false)
        .flatMap { rows ->
            def samples = [:]
            def reads = [:]
            rows.each { row ->
                samples[row[0]] = row[1]
                reads[row[0]] = row[2].collectEntries { f -> [f.name - '.txt.gz', f] }
            }
            contigs.collect { contig ->
                def found = ['tumour', 'normal'].collect { role -> reads[role][contig] ? [reads[role][contig]] : [] }
                def reads_gb = found.flatten().collect { f -> f.size() }.sum(0) / 1e9
                [contig, reads_gb, samples.tumour, found[0], samples.normal, found[1]]
            }.findAll { task -> task[3] || task[5] }
        }

    PINDEL_CALL(per_contig, tumour, normal, genomefa, badloci, sidecars)

    PINDEL_MERGE_FLAG(
        PINDEL_CALL.out.parts.flatten().toSortedList { a, b -> a.name <=> b.name },
        tumour,
        normal,
        genomefa,
        badloci,
        flag_sidecars,
        flag_files[0],
        flag_files[1],
        flag_files[2],
        filter,
    )
}
