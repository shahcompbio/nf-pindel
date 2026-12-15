#!/usr/bin/env bash
# Run one stage of pindel.pl in the current directory. When a child runs out of
# memory, pindel.pl exits with an arbitrary code (25, 4 and 255 all seen) that looks
# like any other error. Its logs do record the kill, so report it as 137, which the
# retry rule in nextflow.config acts on.
set -uo pipefail

pindel.pl -outdir . "$@"
code=$?

if [ "$code" -ne 0 ] && grep -qsE 'non-zero status 137|exit value 137|terminated by signal 9' tmpPindel/logs/*.err; then
    echo "pindel.pl exited with $code after a child was killed, most likely out of memory" >&2
    code=137
fi
exit "$code"
