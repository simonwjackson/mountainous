# A line of an install check: PROGRAM names each of LIBRARIES, which it opens
# with dlopen, and finds each on its own RUNPATH. A program that no longer
# names one fails too, so that the list stays true.
{ program, libraries }:
''
  for library in ${toString libraries}; do
    grep -qaF "$library" ${program} || { echo "${program} no longer opens $library" >&2; exit 1; }
    found=
    for dir in $(patchelf --print-rpath ${program} | tr : ' '); do
      if [ -e "$dir/$library" ]; then found=1; break; fi
    done
    [ -n "$found" ] || { echo "${program} opens $library, not on its RUNPATH" >&2; exit 1; }
  done
''
