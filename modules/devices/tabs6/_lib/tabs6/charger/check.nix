# The charger policy and the program that runs it, on the build host.
{ pkgs }:
pkgs.runCommand "tabs6-charger" { nativeBuildInputs = [ pkgs.stdenv.cc pkgs.python3 ]; } ''
  cc -std=c11 -Wall -Wextra -Werror -pedantic -O2 -fsanitize=undefined -I${./.} \
    ${./policy.test.c} -o policy-test
  ./policy-test
  cc -std=gnu11 -Wall -Wextra -Werror -O2 -I${./.} ${./tabs6-charged.c} -o real
  ! ./real 2> said
  grep -q 'no SM5705 charger' said
  cc -std=gnu11 -Wall -Wextra -Wno-unused-variable -Werror -O2 -DFAKE_CHIP -I${./.} \
    ${./tabs6-charged.c} -o fake
  python3 ${./charged.test.py} ./fake
  touch $out
''
