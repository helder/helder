#!/bin/sh
# ird.sh ITERS fileA fileB cmd...: callgrind Ir(fileB) - Ir(fileA), per iteration
IT=$1; A=$2; B=$3; shift 3
ir() { valgrind --tool=callgrind --smc-check=all --callgrind-out-file=/dev/null "$@" 2>&1 >/dev/null | grep -oE "refs: +[0-9,]+" | tr -d ', refs:'; }
a=$(ir "$@" $A); b=$(ir "$@" $B)
python3 -c "print('%.1f' % (($b - $a) / $IT))"
