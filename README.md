# nf-pindel

cgpPindel tumour-normal indel calling, with one Nextflow task per contig:

| Process | Tasks | Does |
| --- | --- | --- |
| `PINDEL_INPUT` | one per BAM | collects the candidate reads |
| `PINDEL_CALL` | one per contig | runs pindel and converts the calls to VCF |
| `PINDEL_MERGE_FLAG` | one | merges the contigs and flags the calls |

Flagging writes `<T>_vs_<N>.germline.bed`, which the Isabl Caveman app reads. Contigs
that match `--exclude` get no task, so use it to leave out decoys and unplaced contigs.

The image is `ghcr.io/shahcompbio/cgppindel:3.11.1`, an unchanged copy of Sanger's
`quay.io/wtsicgp/cgppindel:3.11.1` with the same manifest digest.

The parameters mirror the `pindel.pl` flags one to one. Index files (`.bai`, `.fai`,
`.tbi`) and `.bas` files are staged from beside their parent files.

```bash
nextflow run shahcompbio/nf-pindel \
    --outdir out \
    --tumour tumour.bam --normal normal.bam \
    --genomefa genome.fa \
    --species HUMAN --assembly GRCh37 \
    --exclude 'NC_007605,hs37d5,GL%' \
    --genes genes.bed.gz --simrep simpleRepeats.bed.gz \
    --unmatched normal_panel.gff3.gz --badloci bad_regions.bed.gz \
    --filter_genomic genomicRules.lst --filter_targeted targetedRules.lst \
    --seqtype WGS
```

`--targeted true` picks the targeted rule set instead of the genomic one, and
`--filter <file>` overrides both. Pass booleans through `-params-file`: on the
command line `--targeted false` arrives as a string, which counts as true.

pindel holds every candidate read of a contig in memory, so each `PINDEL_CALL` task asks
for `params.call_base_gb` (8) plus `params.call_gb_per_reads_gb` (35) for each GB of that
contig's compressed reads. A task killed for memory is retried up to twice, with double
the memory each time. Override these, `params.input_cpus`, `params.input_memory_gb` or
`params.merge_memory_gb` from a `-config` file. Reports go to `<outdir>/pipeline_info/`.

Outputs land in `--outdir`: the flagged VCF with index, `_mt` and `_wt` BAMs with
indexes, and the germline BED.

Versions 1.0.0 to 1.1.1 ran every contig in one task, sized by `params.cpus` and
`params.memory_gb`. Those two parameters no longer exist.
